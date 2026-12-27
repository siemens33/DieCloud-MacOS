import Foundation
import CryptoKit

/// One ephemeral, cancellable transfer of a selected official release package.
/// All URLSession callbacks, storage and hashing use a private serial utility queue.
final class VerifiedUpdateDownload: NSObject, URLSessionDataDelegate, URLSessionDownloadDelegate, @unchecked Sendable {
    enum Progress {
        case manifest
        case downloading(Int64, Int64)
        case verifying
    }
    enum Failure: LocalizedError {
        case invalidManifest, invalidResponse, sizeMismatch, digestMismatch, destination, transport, cancelled
        var errorDescription: String? {
            switch self {
            case .invalidManifest: return "Контрольная сумма пакета отсутствует или некорректна."
            case .invalidResponse: return "GitHub вернул неподдерживаемый ответ."
            case .sizeMismatch: return "Размер скачанного пакета не совпадает с заявленным."
            case .digestMismatch: return "Контрольная сумма пакета не совпадает. Файл удалён."
            case .destination: return "Загрузка с неподтверждённого адреса заблокирована."
            case .transport: return "Не удалось скачать обновление. Попробуйте позже."
            case .cancelled: return "Загрузка отменена."
            }
        }
    }

    struct VerifiedFile: Sendable {
        let url: URL
        let bytes: Int64
        let checksum: String
        func remove() { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    }

    private let package: UpdateReleasePolicy.Package
    private let repository: UpdateRepository
    private let progress: (Progress) -> Void
    private let completion: (Result<VerifiedFile, Error>) -> Void
    private let queue = OperationQueue()
    private let cancellationLock = NSLock()
    private var cancelled = false
    // State below is accessed only on queue.
    private var session: URLSession?
    private var manifestTask: URLSessionDataTask?
    private var assetTask: URLSessionDownloadTask?
    private var manifest = Data()
    private var checksum: String?
    private var folder: URL?
    private var finished = false
    private var lastProgress = TimeInterval.zero
    private var redirectCounts: [Int: Int] = [:]

    init(package: UpdateReleasePolicy.Package, repository: UpdateRepository, progress: @escaping (Progress) -> Void,
         completion: @escaping (Result<VerifiedFile, Error>) -> Void) {
        self.package = package
        self.repository = repository
        self.progress = progress
        self.completion = completion
        super.init()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
    }

    func start() {
        queue.addOperation { [self] in begin() }
    }

    func cancel() {
        cancellationLock.lock()
        cancelled = true
        cancellationLock.unlock()
        queue.addOperation { [self] in finish(.failure(Failure.cancelled)) }
    }

    private var isCancelled: Bool {
        cancellationLock.lock()
        defer { cancellationLock.unlock() }
        return cancelled
    }

    private static func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpShouldHandleCookies = false
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue("DieCloud", forHTTPHeaderField: "User-Agent")
        return request
    }

    static func canDownload(_ package: UpdateReleasePolicy.Package, repository: UpdateRepository) -> Bool {
        guard let manifest = package.manifestURL, UpdateDownloadPolicy.allowedURL(manifest),
              UpdateDownloadPolicy.allowedURL(package.url), UpdateDownloadPolicy.assetSizeIsValid(package.assetBytes) else { return false }
        let components = package.url.pathComponents
        guard components.count >= 2 else { return false }
        let tag = components[components.count - 2]
        guard UpdateVersion(tag) == package.version else { return false }
        let names = ["DieCloud-\(package.version)-macos-universal.dmg", "DieCloud-macos-universal.dmg"]
            + (package.version.major == 5 && package.version.minor == 0 ? ["DieCloude.dmg"] : [])
        return names.contains(package.assetName) &&
            package.url.absoluteString == repository.downloadAddress(tag: tag, asset: package.assetName) &&
            manifest.absoluteString == repository.downloadAddress(tag: tag, asset: "SHA256SUMS.txt")
    }

    private func begin() {
        guard !finished, session == nil else { return }
        guard !isCancelled else { finish(.failure(Failure.cancelled)); return }
        guard Self.canDownload(package, repository: repository), let manifestURL = package.manifestURL else {
            finish(.failure(Failure.invalidManifest)); return
        }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForResource = 60 * 15
        let session = URLSession(configuration: config, delegate: self, delegateQueue: queue)
        self.session = session
        progress(.manifest)
        let task = session.dataTask(with: Self.request(manifestURL))
        manifestTask = task
        task.resume()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        let count = redirectCounts[task.taskIdentifier, default: 0] + 1
        redirectCounts[task.taskIdentifier] = count
        guard count <= 5, !finished, !isCancelled, let destination = request.url, UpdateDownloadPolicy.allowedURL(destination),
              let source = response.url, UpdateDownloadPolicy.allowedURL(source) else {
            completionHandler(nil)
            finish(.failure(Failure.destination))
            return
        }
        // Never forward cookies, credentials, referrers or caller headers.
        completionHandler(Self.request(destination))
    }

    private func authenticate(_ challenge: URLAuthenticationChallenge,
                              completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            completionHandler(.performDefaultHandling, nil)
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        authenticate(challenge, completionHandler: completionHandler)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        authenticate(challenge, completionHandler: completionHandler)
    }

    private func validResponse(_ response: URLResponse?) -> Bool {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.value(forHTTPHeaderField: "Content-Encoding").map({ $0.lowercased() == "identity" }) ?? true,
              let url = http.url else { return false }
        return UpdateDownloadPolicy.allowedURL(url)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard !finished, !isCancelled, dataTask === manifestTask, validResponse(response),
              response.expectedContentLength <= Int64(UpdateDownloadPolicy.manifestLimit) else {
            completionHandler(.cancel); finish(.failure(Failure.invalidManifest)); return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !finished, !isCancelled, dataTask === manifestTask,
              data.count <= Int(UpdateDownloadPolicy.manifestLimit) - manifest.count else {
            finish(.failure(Failure.invalidManifest)); return
        }
        manifest.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !finished else { return }
        if isCancelled { finish(.failure(Failure.cancelled)); return }
        if error != nil { finish(.failure(Failure.transport)); return }
        if task === manifestTask {
            guard validResponse(task.response),
                  let digest = UpdateDownloadPolicy.checksum(from: manifest, assetName: package.assetName) else {
                finish(.failure(Failure.invalidManifest)); return
            }
            checksum = digest
            manifest.removeAll(keepingCapacity: false)
            manifestTask = nil
            let asset = session.downloadTask(with: Self.request(package.url))
            assetTask = asset
            progress(.downloading(0, package.assetBytes))
            asset.resume()
        } else {
            // A successful asset is moved and verified in didFinishDownloadingTo.
            finish(.failure(Failure.transport))
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard !finished else { return }
        guard !isCancelled else { finish(.failure(Failure.cancelled)); return }
        guard downloadTask === assetTask, validResponse(downloadTask.response) else {
            finish(.failure(Failure.invalidResponse)); return
        }
        guard totalBytesWritten >= 0, totalBytesWritten <= package.assetBytes,
              totalBytesExpectedToWrite < 0 || totalBytesExpectedToWrite == package.assetBytes else {
            finish(.failure(Failure.sizeMismatch)); return
        }
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastProgress >= 0.1 || totalBytesWritten == package.assetBytes {
            lastProgress = now
            progress(.downloading(totalBytesWritten, package.assetBytes))
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard !finished else { return }
        guard !isCancelled else { finish(.failure(Failure.cancelled)); return }
        guard downloadTask === assetTask, validResponse(downloadTask.response), let checksum else {
            finish(.failure(Failure.invalidResponse)); return
        }
        do {
            // The selected policy guarantees a canonical basename. Recheck before
            // writing, and never write outside a private randomly named folder.
            guard (package.assetName as NSString).lastPathComponent == package.assetName,
                  package.assetName.hasSuffix(".dmg") else { throw Failure.destination }
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("diecloud-update-" + UUID().uuidString,
                                                                                           isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            folder = directory
            var destination = directory.appendingPathComponent(package.assetName, isDirectory: false)
            try FileManager.default.moveItem(at: location, to: destination)
            progress(.verifying)
            try Self.verify(file: destination, bytes: package.assetBytes, checksum: checksum,
                            cancelled: { [self] in isCancelled })
            guard !isCancelled else { throw Failure.cancelled }
            // Preserve the ordinary internet-download quarantine/Gatekeeper path.
            // If quarantine cannot be set and read back, never open the package.
            var values = URLResourceValues()
            values.quarantineProperties = ["LSQuarantineType": "LSQuarantineTypeWebDownload",
                                           "LSQuarantineAgentName": "DieCloud",
                                           "LSQuarantineDataURL": package.url]
            try destination.setResourceValues(values)
            try Self.requireQuarantine(destination)
            try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: destination.path)
            guard !isCancelled else { throw Failure.cancelled }
            finish(.success(VerifiedFile(url: destination, bytes: package.assetBytes, checksum: checksum)))
        } catch { finish(.failure(error)) }
    }

    static func requireQuarantine(_ file: URL) throws {
        guard let quarantine = try file.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties,
              !quarantine.isEmpty else { throw Failure.destination }
    }

    // Stream from disk; never allocate the advertised package size in memory.
    static func verify(file: URL, bytes: Int64, checksum: String, cancelled: () -> Bool = { false }) throws {
        guard UpdateDownloadPolicy.assetSizeIsValid(bytes),
              let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              Int64(size) == bytes else { throw Failure.sizeMismatch }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        var received: Int64 = 0
        while !cancelled() {
            guard let block = try handle.read(upToCount: 1024 * 1024), !block.isEmpty else { break }
            received += Int64(block.count)
            guard received <= bytes else { throw Failure.sizeMismatch }
            hash.update(data: block)
        }
        guard !cancelled() else { throw Failure.cancelled }
        guard received == bytes else { throw Failure.sizeMismatch }
        let actual = hash.finalize().map { String(format: "%02x", $0) }.joined()
        guard actual == checksum.lowercased() else { throw Failure.digestMismatch }
    }

    private func finish(_ result: Result<VerifiedFile, Error>) {
        guard !finished else { return }
        finished = true
        if case .failure = result {
            manifestTask?.cancel()
            assetTask?.cancel()
            session?.invalidateAndCancel()
            if let folder { try? FileManager.default.removeItem(at: folder) }
        } else {
            // The OS owns opening the verified DMG; retain it until system temp
            // cleanup rather than deleting it while DiskImageMounter is reading.
            session?.finishTasksAndInvalidate()
        }
        manifest.removeAll()
        manifestTask = nil
        assetTask = nil
        session = nil
        completion(result)
    }
}
