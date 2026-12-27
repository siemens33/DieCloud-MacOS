import AppKit

/// Treat release text as inert, bounded, selectable text rather than HTML/Markdown.
enum UpdateOfferText {
    static func notes(_ source: String) -> String {
        var text = ""
        var units = 0
        var previousCR = false
        var truncated = false
        for scalar in source.unicodeScalars {
            if scalar.value == 10 && previousCR { previousCR = false; continue }
            previousCR = scalar.value == 13
            let part: String
            switch scalar.value {
            case 13, 10: part = "\n"
            case 9: part = "    "
            default:
                if scalar.properties.generalCategory == .control || scalar.properties.generalCategory == .format { continue }
                part = String(scalar)
            }
            guard units + part.utf16.count <= 8000 else { truncated = true; break }
            units += part.utf16.count
            text += part
        }
        let result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.isEmpty { return "Описание изменений не предоставлено." }
        return truncated ? result + "\n\n… Заметки сокращены." : result
    }
}

@MainActor private final class UpdateDialogSurface: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NativeTheme.canvas.setFill()
        dirtyRect.fill()
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

@MainActor private final class UpdateOfferPanel: NSPanel {
    var cancelAction: (() -> Void)?
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53 {
            if !event.isARepeat { cancelAction?() }
            return
        }
        super.sendEvent(event)
    }
}
@MainActor final class UpdateOfferDialog: NSObject, NSWindowDelegate {
    enum Choice { case download, later, skip }
    let panel: NSPanel
    let notesView = NSTextView()
    let downloadButton = NSButton(title: "Скачать обновление", target: nil, action: nil)
    let laterButton = NSButton(title: "Позже", target: nil, action: nil)
    let skipButton = NSButton(title: "Пропустить эту версию", target: nil, action: nil)
    private let status = NSTextField(wrappingLabelWithString: "")
    private let bar = NSProgressIndicator()
    private let canDownload: Bool
    var onChoice: ((Choice) -> Void)?
    private var presented = false
    private var dismissing = false

    init(current: UpdateVersion, package: UpdateReleasePolicy.Package, repository: UpdateRepository) {
        canDownload = VerifiedUpdateDownload.canDownload(package, repository: repository)
        panel = UpdateOfferPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 580),
                        styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        panel.isReleasedWhenClosed = false
        panel.title = "Обновление DieCloud"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.delegate = self
        (panel as? UpdateOfferPanel)?.cancelAction = { [weak self] in self?.onChoice?(.later) }
        let root = UpdateDialogSurface(frame: NSRect(origin: .zero, size: NSSize(width: 560, height: 580)))
        panel.contentView = root

        let icon = NSImageView()
        icon.image = NSApp.applicationIconImage
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.setAccessibilityLabel("DieCloud")
        NSLayoutConstraint.activate([icon.widthAnchor.constraint(equalToConstant: 56),
                                     icon.heightAnchor.constraint(equalToConstant: 56)])
        let title = Self.label("Обновление DieCloud", size: 23, weight: .semibold)
        let badge = Self.label("СТАБИЛЬНЫЙ РЕЛИЗ", size: 10, weight: .semibold, color: NativeTheme.brand)
        let headings = Self.vertical([title, badge], spacing: 5, alignment: .leading)
        let header = NSStackView(views: [icon, headings])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 14

        let oldVersion = Self.vertical([
            Self.label("Установлено", size: 12, color: .secondaryLabelColor),
            Self.label(current.displayVersion, size: 26, weight: .semibold)
        ], spacing: 2, alignment: .leading)
        let newVersion = Self.vertical([
            Self.label("Доступно", size: 12, color: .secondaryLabelColor),
            Self.label(package.version.displayVersion, size: 26, weight: .bold, color: NativeTheme.brand)
        ], spacing: 2, alignment: .leading)
        let arrow = Self.label("→", size: 24, color: .secondaryLabelColor)
        arrow.setAccessibilityLabel("Обновление до")
        let versions = NSStackView(views: [oldVersion, arrow, newVersion])
        versions.alignment = .centerY
        versions.orientation = .horizontal
        versions.spacing = 18
        oldVersion.widthAnchor.constraint(equalTo: newVersion.widthAnchor).isActive = true
        let versionCard = Self.card(versions, padding: 14)

        let notesTitle = Self.label("Что нового", size: 15, weight: .semibold)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.hasHorizontalScroller = false
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        let preferredNotesHeight = scroll.heightAnchor.constraint(equalToConstant: 154)
        preferredNotesHeight.priority = .defaultHigh
        preferredNotesHeight.isActive = true
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 58).isActive = true
        notesView.frame = NSRect(origin: .zero, size: NSSize(width: 450, height: 154))
        notesView.minSize = NSSize(width: 0, height: 154)
        notesView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        notesView.isEditable = false
        notesView.isSelectable = true
        notesView.isRichText = false
        notesView.importsGraphics = false
        notesView.isAutomaticLinkDetectionEnabled = false
        notesView.drawsBackground = false
        notesView.textColor = .labelColor
        notesView.font = .systemFont(ofSize: 13)
        notesView.textContainerInset = NSSize(width: 2, height: 3)
        notesView.isVerticallyResizable = true
        notesView.isHorizontallyResizable = false
        notesView.autoresizingMask = [.width]
        notesView.textContainer?.widthTracksTextView = true
        notesView.textContainer?.containerSize = NSSize(width: 450, height: CGFloat.greatestFiniteMagnitude)
        notesView.string = UpdateOfferText.notes(package.notes)
        notesView.setAccessibilityLabel("Список изменений")
        scroll.documentView = notesView

        let fileName = Self.label(package.assetName, size: 12, weight: .medium)
        fileName.lineBreakMode = .byTruncatingMiddle
        fileName.toolTip = package.assetName
        let size = ByteCountFormatter.string(fromByteCount: package.assetBytes, countStyle: .file)
        let packageLabel = Self.label("Пакет macOS · \(size)", size: 11, color: .secondaryLabelColor)
        let fileCard = Self.card(Self.vertical([packageLabel, fileName], spacing: 4, alignment: .leading), padding: 12)

        status.font = .systemFont(ofSize: 12)
        status.textColor = .secondaryLabelColor
        status.stringValue = package.manifestURL == nil
            ? "Автоматическая загрузка недоступна: нет контрольной суммы."
            : !canDownload ? "Автоматическая загрузка недоступна: не удалось подтвердить пакет."
            : "Проверим SHA-256 перед открытием пакета. Установка — через macOS."
        status.setAccessibilityLabel("Статус обновления")
        bar.style = .bar
        bar.minValue = 0
        bar.maxValue = 100
        bar.isIndeterminate = false
        bar.isDisplayedWhenStopped = true
        bar.controlSize = .small
        bar.heightAnchor.constraint(equalToConstant: 10).isActive = true
        bar.isHidden = true
        bar.setAccessibilityLabel("Ход загрузки")

        for button in [downloadButton, laterButton, skipButton] {
            button.target = self
            button.bezelStyle = .rounded
            button.setButtonType(.momentaryPushIn)
            button.controlSize = .large
        }
        downloadButton.action = #selector(download)
        downloadButton.keyEquivalent = ""
        downloadButton.isEnabled = canDownload
        laterButton.action = #selector(later)
        laterButton.keyEquivalent = "\r"
        skipButton.action = #selector(skip)
        skipButton.bezelStyle = .inline
        skipButton.controlSize = .regular
        let empty = NSView()
        empty.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = NSStackView(views: [skipButton, empty, laterButton, downloadButton])
        buttons.orientation = .horizontal
        buttons.alignment = .centerY
        buttons.spacing = 8

        let content = Self.vertical([header, versionCard, notesTitle, scroll, fileCard, status, bar, buttons], spacing: 12)
        content.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
            content.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
            content.bottomAnchor.constraint(lessThanOrEqualTo: root.bottomAnchor, constant: -18)
        ])
        panel.defaultButtonCell = laterButton.cell as? NSButtonCell
        panel.initialFirstResponder = laterButton
    }

    private static func label(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular,
                              color: NSColor = .labelColor) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = color
        return field
    }

    private static func vertical(_ views: [NSView], spacing: CGFloat,
                                 alignment: NSLayoutConstraint.Attribute = .width) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = alignment
        stack.spacing = spacing
        stack.detachesHiddenViews = true
        return stack
    }

    private static func card(_ content: NSView, padding: CGFloat) -> NSBox {
        let box = NSBox()
        box.boxType = .custom
        box.isTransparent = false
        box.borderWidth = 1
        box.borderColor = NativeTheme.divider
        box.fillColor = NativeTheme.card
        box.cornerRadius = 12
        box.contentViewMargins = .zero
        guard let inner = box.contentView else { return box }
        content.translatesAutoresizingMaskIntoConstraints = false
        inner.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: inner.leadingAnchor, constant: padding),
            content.trailingAnchor.constraint(equalTo: inner.trailingAnchor, constant: -padding),
            content.topAnchor.constraint(equalTo: inner.topAnchor, constant: padding),
            content.bottomAnchor.constraint(equalTo: inner.bottomAnchor, constant: -padding)
        ])
        return box
    }

    func show(attachedTo parent: NSWindow?) {
        guard !presented else { return }
        presented = true
        panel.appearance = parent?.appearance
        if let screen = parent?.screen ?? NSScreen.main {
            let available = screen.visibleFrame.height - 44
            panel.setContentSize(NSSize(width: 560, height: min(580, max(495, available))))
        }
        if let parent {
            parent.beginSheet(panel) { [weak self] _ in
                guard let self, !self.dismissing else { return }
                self.onChoice?(.later)
            }
        } else {
            panel.center()
            panel.makeKeyAndOrderFront(nil)
        }
    }

    func dismiss() {
        guard !dismissing else { return }
        dismissing = true
        if let parent = panel.sheetParent { parent.endSheet(panel) }
        panel.orderOut(nil)
    }

    func setDownloading() {
        downloadButton.isEnabled = false
        panel.defaultButtonCell = laterButton.cell as? NSButtonCell
        skipButton.isEnabled = false
        laterButton.title = "Отмена"
        status.textColor = .secondaryLabelColor
        show(.manifest)
    }

    func show(_ progress: VerifiedUpdateDownload.Progress) {
        bar.isHidden = false
        switch progress {
        case .manifest:
            status.stringValue = "Получение контрольной суммы…"
            bar.isIndeterminate = true
            bar.startAnimation(nil)
        case .downloading(let received, let total):
            bar.stopAnimation(nil)
            bar.isIndeterminate = false
            bar.doubleValue = total > 0 ? 100 * Double(received) / Double(total) : 0
            status.stringValue = "\(ByteCountFormatter.string(fromByteCount: received, countStyle: .file)) из \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))"
        case .verifying:
            status.stringValue = "Проверка размера и SHA-256…"
            bar.isIndeterminate = true
            bar.startAnimation(nil)
        }
    }

    func readyToOpen() {
        bar.stopAnimation(nil)
        bar.isHidden = true
        status.stringValue = "Пакет проверен. Откройте DMG, чтобы установить обновление через macOS."
        status.textColor = .secondaryLabelColor
        downloadButton.title = "Открыть проверенный DMG"
        downloadButton.isEnabled = true
        laterButton.title = "Закрыть"
        skipButton.isEnabled = true
        panel.defaultButtonCell = laterButton.cell as? NSButtonCell
    }

    func failed(_ message: String) {
        bar.stopAnimation(nil)
        bar.isHidden = true
        status.stringValue = message
        status.textColor = .systemRed
        downloadButton.title = "Повторить"
        downloadButton.isEnabled = canDownload
        panel.defaultButtonCell = laterButton.cell as? NSButtonCell
        laterButton.title = "Позже"
        skipButton.isEnabled = true
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        onChoice?(.later)
        return false
    }

    @objc private func download() { onChoice?(.download) }
    @objc private func later() { onChoice?(.later) }
    @objc private func skip() { onChoice?(.skip) }
}
