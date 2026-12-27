import AppKit

/// Checks GitHub releases, offers the verified compatible package and hands
/// its verified DMG to normal macOS installation UI, never replacing the app.
@MainActor final class UpdateManager: NSObject {
    private static let skippedVersionKey = "DieCloudeSkippedVersion"
    private var checking = false
    private var requestedDetails = false
    private var presenting = false
    private var pending: Presentation?
    private var activeOffer: UpdateOfferDialog?
    private var activeDownload: VerifiedUpdateDownload?
    private var verifiedFile: VerifiedUpdateDownload.VerifiedFile?
    private var openingCancellation: CancellationFlag?
    private final class CancellationFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func cancel() { lock.lock(); value = true; lock.unlock() }
        var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return value }
    }
    private var downloadGeneration = UUID()
    var presentationAllowed: () -> Bool = { true }

    private enum Lookup {
        case success(UpdateReleasePolicy.Selection)
        case failure(String)
    }

    private final class Presentation {
        enum Content {
            case offer(UpdateReleasePolicy.Package, UpdateVersion, UpdateRepository)
            case message(String, String)
        }
        let content: Content
        weak var window: NSWindow?
        let hadWindow: Bool
        init(_ content: Content, window: NSWindow?) {
            self.content = content
            self.window = window
            hadWindow = window != nil
        }
    }

    override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(windowAvailable),
                                               name: NSWindow.didEndSheetNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(windowAvailable),
                                               name: NSWindow.didBecomeKeyNotification, object: nil)
    }

    @objc private func windowAvailable() {
        DispatchQueue.main.async { [weak self] in self?.flushPendingPresentation() }
    }

    func checkForUpdates(presenting window: NSWindow?, silentWhenCurrent: Bool) {
        // A selected update remains one offer; don't refetch while queued or displayed.
        if presenting { return }
        if pending != nil { flushPendingPresentation(); return }
        if checking {
            requestedDetails = requestedDetails || !silentWhenCurrent
            return
        }
        guard let owner = Bundle.main.object(forInfoDictionaryKey: "DieCloudeGitHubOwner") as? String,
              let name = Bundle.main.object(forInfoDictionaryKey: "DieCloudeGitHubRepository") as? String,
              let repository = UpdateRepository(owner: owner, name: name), let url = repository.releasesURL else {
            if !silentWhenCurrent {
                enqueue(.message("Обновления не настроены", "В сборке не указан репозиторий GitHub."), window: window)
            }
            return
        }
        guard let bundleVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let current = UpdateVersion(bundleVersion) else {
            if !silentWhenCurrent {
                enqueue(.message("Не удалось проверить обновления", "Не удалось определить версию приложения."), window: window)
            }
            return
        }

        checking = true
        requestedDetails = !silentWhenCurrent
        let hadWindow = window != nil
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("DieCloud/\(current)", forHTTPHeaderField: "User-Agent")
        BoundedDownload.start(request, limit: 6 * 1024 * 1024,
                              allowed: { $0 == url }) { [weak self, weak window] result in
            let lookup = Self.lookup(result, repository: repository, current: current)
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self else { return }
                let manual = self.requestedDetails
                self.checking = false
                self.requestedDetails = false
                guard !hadWindow || window?.isVisible == true else { return }
                self.accept(lookup, current: current, repository: repository, manual: manual, window: window)
            }
        }
    }

    nonisolated private static func lookup(_ result: Result<Data, Error>,
                                           repository: UpdateRepository, current: UpdateVersion) -> Lookup {
        switch result {
        case .failure(BoundedDownload.Failure.status(403)), .failure(BoundedDownload.Failure.status(429)):
            return .failure("GitHub ограничил количество запросов. Попробуйте позже.")
        case .failure(BoundedDownload.Failure.status(404)):
            return .failure("Релизы в репозитории не найдены.")
        case .failure:
            return .failure("Не удалось получить список релизов GitHub.")
        case .success(let data):
            guard let selection = try? UpdateReleasePolicy.select(from: data, for: repository, current: current) else {
                return .failure("GitHub вернул неподдерживаемый список релизов.")
            }
            return .success(selection)
        }
    }

    private func accept(_ lookup: Lookup, current: UpdateVersion, repository: UpdateRepository, manual: Bool, window: NSWindow?) {
        switch lookup {
        case .success(.available(let update)):
            let skipped = Profile.defaults.string(forKey: Self.skippedVersionKey).flatMap(UpdateVersion.init)
            if manual || skipped != update.version { enqueue(.offer(update, current, repository), window: window) }
        case .success(.current):
            if manual { enqueue(.message("Обновлений нет", "Установлена актуальная версия \(current.displayVersion)."), window: window) }
        case .success(.unavailable):
            if manual { enqueue(.message("Обновлений нет", "Нет нового стабильного пакета для macOS."), window: window) }
        case .failure(let message):
            if manual { enqueue(.message("Не удалось проверить обновления", message), window: window) }
        }
    }

    private func enqueue(_ content: Presentation.Content, window: NSWindow?) {
        guard !presenting, pending == nil else { return }
        pending = Presentation(content, window: window)
        flushPendingPresentation()
    }

    func flushPendingPresentation() {
        guard let selected = pending, !presenting, presentationAllowed() else { return }
        if selected.hadWindow && selected.window?.isVisible != true { pending = nil; return }
        guard selected.window?.attachedSheet == nil, NSApp.modalWindow == nil else { return }
        pending = nil
        presenting = true
        switch selected.content {
        case .offer(let package, let current, let repository):
            offer(package, current: current, repository: repository, window: selected.window)
        case .message(let title, let text):
            showMessage(title, text, selected.window)
        }
    }

    private func offer(_ package: UpdateReleasePolicy.Package, current: UpdateVersion, repository: UpdateRepository, window: NSWindow?) {
        let dialog = UpdateOfferDialog(current: current, package: package, repository: repository)
        activeOffer = dialog
        dialog.onChoice = { [weak self, weak dialog] choice in
            guard let self, let dialog, self.activeOffer === dialog else { return }
            switch choice {
            case .download:
                guard self.activeDownload == nil, self.openingCancellation == nil,
                      VerifiedUpdateDownload.canDownload(package, repository: repository) else { return }
                if let file = self.verifiedFile { self.openVerified(file, dialog: dialog) }
                else { self.download(package, repository: repository, dialog: dialog) }
            case .skip:
                guard self.activeDownload == nil, self.openingCancellation == nil else { return }
                Profile.defaults.set(package.version.description, forKey: Self.skippedVersionKey)
                self.dismissOffer()
            case .later:
                self.dismissOffer()
            }
        }
        dialog.show(attachedTo: window)
    }

    private func download(_ package: UpdateReleasePolicy.Package, repository: UpdateRepository, dialog: UpdateOfferDialog) {
        let generation = UUID()
        downloadGeneration = generation
        dialog.setDownloading()
        let transfer = VerifiedUpdateDownload(package: package, repository: repository, progress: { [weak self, weak dialog] progress in
            DispatchQueue.main.async { [weak self, weak dialog] in
                guard let self, let dialog, self.activeOffer === dialog, self.downloadGeneration == generation else { return }
                dialog.show(progress)
            }
        }, completion: { [weak self, weak dialog] result in
            DispatchQueue.main.async { [weak self, weak dialog] in
                guard let self, let dialog, self.activeOffer === dialog, self.downloadGeneration == generation else {
                    if case .success(let file) = result { file.remove() }
                    return
                }
                self.activeDownload = nil
                switch result {
                case .success(let file):
                    self.verifiedFile = file
                    dialog.readyToOpen()
                case .failure(let error):
                    dialog.failed((error as? VerifiedUpdateDownload.Failure)?.errorDescription ?? "Не удалось проверить или сохранить пакет.")
                }
            }
        })
        activeDownload = transfer
        transfer.start()
    }

    private func openVerified(_ file: VerifiedUpdateDownload.VerifiedFile, dialog: UpdateOfferDialog) {
        let generation = UUID()
        downloadGeneration = generation
        let cancellation = CancellationFlag()
        openingCancellation = cancellation
        dialog.setDownloading()
        dialog.show(.verifying)
        DispatchQueue.global(qos: .utility).async { [weak self, weak dialog] in
            let result = Result {
                try VerifiedUpdateDownload.verify(file: file.url, bytes: file.bytes, checksum: file.checksum,
                                                  cancelled: { cancellation.cancelled })
                try VerifiedUpdateDownload.requireQuarantine(file.url)
            }
            DispatchQueue.main.async { [weak self, weak dialog] in
                guard let self, let dialog, self.activeOffer === dialog, self.downloadGeneration == generation,
                      !cancellation.cancelled else { return }
                self.openingCancellation = nil
                self.verifiedFile = nil
                // The explicit second click opens only a re-verified, quarantined
                // local DMG; normal macOS installation UI remains in control.
                switch result {
                case .success:
                    if NSWorkspace.shared.open(file.url) { self.dismissOffer(); return }
                    file.remove()
                    dialog.failed("Не удалось открыть проверенный пакет macOS.")
                case .failure:
                    file.remove()
                    dialog.failed("Не удалось повторно подтвердить содержимое пакета. Скачайте его снова.")
                }
            }
        }
    }

    private func dismissOffer() {
        downloadGeneration = UUID()
        activeDownload?.cancel()
        activeDownload = nil
        openingCancellation?.cancel()
        openingCancellation = nil
        verifiedFile?.remove()
        verifiedFile = nil
        activeOffer?.dismiss()
        activeOffer = nil
        presenting = false
        flushPendingPresentation()
    }

    private func showMessage(_ title: String, _ text: String, _ window: NSWindow?) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: "OK")
        if let window {
            alert.beginSheetModal(for: window) { [weak self] _ in
                self?.presenting = false
                self?.flushPendingPresentation()
            }
        } else {
            alert.runModal()
            presenting = false
            flushPendingPresentation()
        }
    }
}
