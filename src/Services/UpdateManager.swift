import AppKit

/// Checks GitHub releases and offers a compatible package without installing it.
final class UpdateManager {
    private static let skippedVersionKey = "DieCloudeSkippedVersion"
    private var checking = false
    private var requestedDetails = false

    func checkForUpdates(presenting window: NSWindow?, silentWhenCurrent: Bool) {
        if checking {
            requestedDetails = requestedDetails || !silentWhenCurrent
            return
        }
        guard let owner = Bundle.main.object(forInfoDictionaryKey: "DieCloudeGitHubOwner") as? String,
              let name = Bundle.main.object(forInfoDictionaryKey: "DieCloudeGitHubRepository") as? String,
              let repository = UpdateRepository(owner: owner, name: name), let url = repository.releasesURL else {
            if !silentWhenCurrent {
                showMessage("Обновления не настроены", "В сборке не указан репозиторий GitHub.", window)
            }
            return
        }
        guard let bundleVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let current = UpdateVersion(bundleVersion) else {
            if !silentWhenCurrent {
                showMessage("Не удалось проверить обновления", "Не удалось определить версию приложения.", window)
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
        URLSession.shared.dataTask(with: request) { [weak self, weak window] data, response, error in
            let lookup = Self.lookup(data, response: response, error: error, repository: repository, current: current)
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self else { return }
                let manual = self.requestedDetails
                self.checking = false
                self.requestedDetails = false
                guard !hadWindow || window?.isVisible == true else { return }
                self.present(lookup, current: current, manual: manual, window: window)
            }
        }.resume()
    }

    private enum Lookup {
        case success(UpdateReleasePolicy.Selection)
        case failure(String)
    }

    private static func lookup(_ data: Data?, response: URLResponse?, error: Error?,
                               repository: UpdateRepository, current: UpdateVersion) -> Lookup {
        if let error { return .failure(error.localizedDescription) }
        guard let http = response as? HTTPURLResponse else { return .failure("GitHub не вернул ответ.") }
        switch http.statusCode {
        case 200: break
        case 403, 429: return .failure("GitHub ограничил количество запросов. Попробуй позже.")
        case 404: return .failure("Релизы в репозитории не найдены.")
        default: return .failure("GitHub ответил ошибкой HTTP \(http.statusCode).")
        }
        guard let data, let result = try? UpdateReleasePolicy.select(from: data, for: repository, current: current) else {
            return .failure("GitHub вернул неподдерживаемый список релизов.")
        }
        return .success(result)
    }

    private func present(_ lookup: Lookup, current: UpdateVersion, manual: Bool, window: NSWindow?) {
        switch lookup {
        case .success(.available(let update)):
            let skipped = UserDefaults.standard.string(forKey: Self.skippedVersionKey).flatMap(UpdateVersion.init)
            if manual || skipped != update.version { offer(update, window: window) }
        case .success(.current):
            if manual { showMessage("Обновлений нет", "Установлена актуальная версия \(current.displayVersion).", window) }
        case .success(.unavailable):
            if manual { showMessage("Обновлений нет", "Нет нового стабильного пакета для macOS.", window) }
        case .failure(let message):
            if manual { showMessage("Не удалось проверить обновления", message, window) }
        }
    }

    private func offer(_ package: UpdateReleasePolicy.Package, window: NSWindow?) {
        let alert = NSAlert()
        alert.icon = NSApp.applicationIconImage
        alert.messageText = "Доступна DieCloud \(package.version.displayVersion)"
        let notes = package.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        let file = "Пакет для macOS: \(package.assetName)."
        alert.informativeText = notes.isEmpty ? file : file + "\n\n" + String(notes.prefix(1200))
        alert.addButton(withTitle: "Скачать в браузере")
        alert.addButton(withTitle: "Пропустить эту версию")
        alert.addButton(withTitle: "Позже")
        let completion: (NSApplication.ModalResponse) -> Void = { [weak self, weak window] response in
            switch response {
            case .alertFirstButtonReturn:
                if !NSWorkspace.shared.open(package.url) {
                    self?.showMessage("Не удалось открыть браузер", "Открой страницу релизов DieCloud и скачай указанный пакет.", window)
                }
            case .alertSecondButtonReturn:
                UserDefaults.standard.set(package.version.description, forKey: Self.skippedVersionKey)
            default:
                break
            }
        }
        if let window { alert.beginSheetModal(for: window, completionHandler: completion) } else { completion(alert.runModal()) }
    }

    private func showMessage(_ title: String, _ text: String, _ window: NSWindow?) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: "OK")
        if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }
}
