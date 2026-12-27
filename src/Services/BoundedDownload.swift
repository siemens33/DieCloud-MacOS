import Foundation

/// A one-shot transfer. The session's serial delegate queue owns the buffer;
/// keep both announced and streamed bytes bounded, including compressed responses.
final class BoundedDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum Failure: Error {
        case status(Int), tooLarge, invalidDestination
    }

    private let limit: Int
    private let allowed: (URL) -> Bool
    private let completion: (Result<Data, Error>) -> Void
    private var data = Data()
    private var failure: Failure?

    private init(limit: Int, allowed: @escaping (URL) -> Bool,
                 completion: @escaping (Result<Data, Error>) -> Void) {
        self.limit = limit
        self.allowed = allowed
        self.completion = completion
    }

    @discardableResult
    static func start(_ request: URLRequest, configuration: URLSessionConfiguration = .ephemeral,
                      limit: Int, allowed: @escaping (URL) -> Bool,
                      completion: @escaping (Result<Data, Error>) -> Void) -> URLSessionDataTask? {
        guard let url = request.url, allowed(url) else {
            completion(.failure(Failure.invalidDestination))
            return nil
        }
        let delegate = BoundedDownload(limit: limit, allowed: allowed, completion: completion)
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForResource = max(15, request.timeoutInterval * 2)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        let task = session.dataTask(with: request)
        task.resume()
        session.finishTasksAndInvalidate()
        return task
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard let destination = request.url, allowed(destination),
              response.url?.scheme?.lowercased() != "https" || destination.scheme?.lowercased() == "https"
        else {
            failure = .invalidDestination
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            failure = failure ?? .status((response as? HTTPURLResponse)?.statusCode ?? 0)
            completionHandler(.cancel)
            return
        }
        guard response.expectedContentLength <= limit else {
            failure = .tooLarge
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        guard chunk.count <= limit - data.count else {
            failure = .tooLarge
            dataTask.cancel()
            return
        }
        data.append(chunk)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let failure { completion(.failure(failure)) }
        else if let error { completion(.failure(error)) }
        else { completion(.success(data)) }
    }
}
