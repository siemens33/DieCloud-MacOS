import AppKit

/// Панель настроек — отдельная колонка рядом с веб-интерфейсом.
enum SettingsSidePanelBuilder {
    struct Output {
        let panel: NSView
        let closeButton: NSButton
        let engineStatusLabel: NSTextField
        let panelWidthConstraint: NSLayoutConstraint
    }

    static func build(
        in root: NSView,
        below toolbar: NSView,
        settings: SettingsState,
        target: AnyObject,
        toggleAction: Selector,
        accentAction: Selector,
        appearanceAction: Selector,
        equalizerAction: Selector,
        discordIdAction: Selector,
        openVPNAction: Selector,
        resetAction: Selector,
        checkUpdatesAction: Selector,
        closeAction: Selector
    ) -> Output {
        let sidePanel = NativeSurfaceView(fill: NativeTheme.canvas)
        sidePanel.isHidden = true
        sidePanel.translatesAutoresizingMaskIntoConstraints = false

        let title = NSTextField(labelWithString: "Настройки")
        title.font = .systemFont(ofSize: 21, weight: .semibold)
        title.textColor = NativeTheme.label
        let version = NSTextField(labelWithString: "\(AppConfig.name) · v\(AppConfig.displayVersion)")
        version.font = .systemFont(ofSize: 12)
        version.textColor = NativeTheme.muted
        let headerText = NSStackView(views: [title, version])
        headerText.orientation = .vertical
        headerText.alignment = .leading
        headerText.spacing = 3
        headerText.translatesAutoresizingMaskIntoConstraints = false

        let close = symbolButton("xmark", action: closeAction, target: target, tooltip: "Закрыть настройки (Esc)")
        close.setAccessibilityLabel("Закрыть настройки")

        let header = NativeGlassSurface(material: .popover, cornerRadius: 14, inset: 4)
        header.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(headerText)
        header.addSubview(close)

        let engineStatusLabel = NSTextField(wrappingLabelWithString: "Изменения оформления применяются сразу")
        engineStatusLabel.textColor = NativeTheme.muted
        engineStatusLabel.font = .systemFont(ofSize: 12)
        engineStatusLabel.maximumNumberOfLines = 0

        let appearance = settings.makeAppearancePopup(action: appearanceAction, target: target)
        let appearanceRow = modernSettingsRow(icon: iconBadge(symbol: "circle.lefthalf.filled"),
                                               title: "Тема", subtitle: "Оформление приложения и плеера", control: appearance)

        let designSpecs: [(key: String, symbol: String)] = [
            ("modernDesign", "sparkles"),
            ("theme", "checkmark.seal"),
            ("roundedCards", "square.inset.filled"),
            ("artworkHover", "cursorarrow.rays")
        ]
        let designRows: [NSView] = designSpecs.compactMap { spec in
            guard let sw = settings.makeSwitch(for: spec.key, action: toggleAction, target: target) else { return nil }
            let badge = iconBadge(symbol: spec.symbol)
            return modernSettingsRow(
                icon: badge,
                title: settings.title(for: spec.key),
                subtitle: settings.subtitle(for: spec.key),
                control: sw
            )
        }
        let designCard = makeCard(rows: [appearanceRow] + designRows)

        // Секция «Акцент»
        let accentCtrl = settings.makeAccentControl(action: accentAction, target: target)
        let accentBadge = iconBadge(symbol: "paintpalette")
        let accentRow = modernSettingsRow(
            icon: accentBadge,
            title: "Цветовой акцент",
            subtitle: "Кнопки, шкала времени и громкость",
            control: accentCtrl
        )
        let accentCard = makeCard(rows: [accentRow])

        // Секция «Прослушивание»
        let listeningSpecs: [(key: String, symbol: String)] = [
            ("focus", "eye.slash"),
            ("adBlock", "shield.lefthalf.filled"),
            ("discordRPC", "bubble.left.and.bubble.right")
        ]
        var listeningRows: [NSView] = listeningSpecs.compactMap { spec in
            guard let sw = settings.makeSwitch(for: spec.key, action: toggleAction, target: target) else { return nil }
            let badge = iconBadge(symbol: spec.symbol)
            return modernSettingsRow(
                icon: badge,
                title: settings.title(for: spec.key),
                subtitle: settings.subtitle(for: spec.key),
                control: sw
            )
        }

        let discordIdField = NSTextField()
        discordIdField.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        discordIdField.placeholderString = SettingsState.defaultDiscordClientID
        discordIdField.stringValue = settings.customDiscordClientID
        discordIdField.target = target
        discordIdField.action = discordIdAction
        (discordIdField.cell as? NSTextFieldCell)?.sendsActionOnEndEditing = true
        discordIdField.translatesAutoresizingMaskIntoConstraints = false
        discordIdField.controlSize = .regular
        
        let discordIdRow = modernSettingsRow(
            icon: iconBadge(symbol: "number"),
            title: "Discord Client ID",
            subtitle: "Оставьте пустым для ID по умолчанию",
            control: discordIdField
        )
        listeningRows.append(discordIdRow)
        let listeningCard = makeCard(rows: listeningRows)

        let eqSwitch = NSSwitch()
        eqSwitch.controlSize = .small
        eqSwitch.state = settings.equalizerEnabled ? .on : .off
        eqSwitch.target = target
        eqSwitch.action = equalizerAction
        eqSwitch.tag = -1
        let eqRow = modernSettingsRow(icon: iconBadge(symbol: "slider.vertical.3"),
                                     title: "Эквалайзер", subtitle: "10 полос от 32 Гц до 16 кГц", control: eqSwitch)
        let normalization = NSSwitch()
        normalization.controlSize = .small
        normalization.state = settings.equalizerNormalization ? .on : .off
        normalization.target = target
        normalization.action = equalizerAction
        normalization.tag = -2
        let normalizationRow = modernSettingsRow(icon: iconBadge(symbol: "waveform"),
                                                title: "Нормализация", subtitle: "Динамическое сжатие, не LUFS", control: normalization)
        let presets = NSPopUpButton(frame: .zero, pullsDown: false)
        presets.addItems(withTitles: SettingsState.equalizerPresetTitles + ["Вручную"])
        presets.target = target
        presets.action = equalizerAction
        settings.equalizerPresetControl = presets
        let presetRow = modernSettingsRow(icon: iconBadge(symbol: "slider.horizontal.3"),
                                          title: "Пресет", subtitle: "Настройка частот", control: presets)
        settings.equalizerSliders = []
        let bandRows: [NSView] = SettingsState.equalizerFrequencies.enumerated().map { index, frequency in
            let slider = NSSlider(value: settings.equalizerBands[index], minValue: -12, maxValue: 12,
                                  target: target, action: equalizerAction)
            slider.tag = index
            settings.equalizerSliders.append(slider)
            slider.isContinuous = true
            slider.numberOfTickMarks = 7
            slider.allowsTickMarkValuesOnly = false
            slider.controlSize = .small
            slider.toolTip = "\(frequency) Гц · \(String(format: "%.1f", slider.doubleValue)) дБ · −12…+12"
            let label = frequency >= 1000 ? "\(frequency / 1000) кГц" : "\(frequency) Гц"
            return modernSettingsRow(icon: iconBadge(symbol: "waveform"),
                                     title: label, subtitle: "±12 дБ", control: slider)
        }
        settings.syncEqualizerControls()
        let equalizerCard = makeCard(rows: [eqRow, normalizationRow, presetRow] + bandRows)

        // Секция «Система»
        let vpnBtn = NSButton(title: "Открыть…", target: target, action: openVPNAction)
        vpnBtn.bezelStyle = .rounded
        vpnBtn.controlSize = .small
        let vpnRow = modernSettingsRow(
            icon: iconBadge(symbol: "lock.shield"),
            title: "Встроенный VPN",
            subtitle: "Действует только на \(AppConfig.name)",
            control: vpnBtn
        )

        let resetBtn = NSButton(title: "Сбросить", target: target, action: resetAction)
        resetBtn.bezelStyle = .rounded
        resetBtn.controlSize = .small
        let resetRow = modernSettingsRow(
            icon: iconBadge(symbol: "arrow.counterclockwise"),
            title: "Сбросить оформление",
            subtitle: "Вернуть параметры по умолчанию",
            control: resetBtn
        )

        let updateBtn = NSButton(title: "Проверить…", target: target, action: checkUpdatesAction)
        updateBtn.bezelStyle = .rounded
        updateBtn.controlSize = .small
        let updateRow = modernSettingsRow(
            icon: iconBadge(symbol: "arrow.triangle.2.circlepath"),
            title: "Обновления",
            subtitle: "Проверить новую версию на GitHub",
            control: updateBtn
        )
        let actionsCard = makeCard(rows: [vpnRow, resetRow, updateRow])

        let footer = NSTextField(wrappingLabelWithString: "Версия \(AppConfig.displayVersion) (\(AppConfig.build)) · \(AppConfig.author)")
        footer.font = .systemFont(ofSize: 12)
        footer.textColor = NativeTheme.muted
        footer.alignment = .center

        let stack = NSStackView(views: [
            engineStatusLabel,
            sectionTitle("Оформление"),
            designCard,
            sectionTitle("Цветовой акцент"),
            accentCard,
            sectionTitle("Прослушивание"),
            listeningCard,
            sectionTitle("Эквалайзер"),
            equalizerCard,
            sectionTitle("Система"),
            actionsCard,
            footer
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.setCustomSpacing(16, after: engineStatusLabel)
        stack.setCustomSpacing(16, after: designCard)
        stack.setCustomSpacing(16, after: accentCard)
        stack.setCustomSpacing(16, after: listeningCard)
        stack.setCustomSpacing(16, after: equalizerCard)
        stack.setCustomSpacing(16, after: actionsCard)
        stack.translatesAutoresizingMaskIntoConstraints = false

        for view in [engineStatusLabel, designCard, accentCard, listeningCard, equalizerCard, actionsCard, footer] as [NSView] {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        let document = SettingsScrollContent()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.documentView = document
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let divider = NativeSurfaceView(fill: NativeTheme.divider)
        divider.translatesAutoresizingMaskIntoConstraints = false
        let headerDivider = NativeSurfaceView(fill: NativeTheme.divider)
        headerDivider.translatesAutoresizingMaskIntoConstraints = false
        sidePanel.addSubview(header)
        sidePanel.addSubview(scroll)
        sidePanel.addSubview(divider)
        sidePanel.addSubview(headerDivider)
        root.addSubview(sidePanel)

        // Дочерние настройки подстраиваются под ширину окна, а не задают ему fittingSize.
        let panelWidth = sidePanel.widthAnchor.constraint(equalToConstant: MainWindowGeometry.settingsPanelWidth(for: root.bounds.width))
        panelWidth.identifier = "DieCloudSettingsViewportWidth"
        NSLayoutConstraint.activate([
            sidePanel.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
            sidePanel.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            sidePanel.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            panelWidth,
            header.topAnchor.constraint(equalTo: sidePanel.topAnchor),
            header.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            header.trailingAnchor.constraint(equalTo: sidePanel.trailingAnchor),
            headerText.topAnchor.constraint(equalTo: header.topAnchor, constant: 12),
            headerText.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -12),
            headerText.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 16),
            headerText.trailingAnchor.constraint(lessThanOrEqualTo: close.leadingAnchor, constant: -8),
            close.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            close.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -12),
            divider.topAnchor.constraint(equalTo: sidePanel.topAnchor),
            divider.bottomAnchor.constraint(equalTo: sidePanel.bottomAnchor),
            divider.leadingAnchor.constraint(equalTo: sidePanel.leadingAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),
            headerDivider.topAnchor.constraint(equalTo: header.bottomAnchor),
            headerDivider.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            headerDivider.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            headerDivider.heightAnchor.constraint(equalToConstant: 1),
            scroll.topAnchor.constraint(equalTo: headerDivider.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            scroll.trailingAnchor.constraint(equalTo: sidePanel.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: sidePanel.bottomAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            stack.topAnchor.constraint(equalTo: document.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -16)
        ])

        return Output(panel: sidePanel, closeButton: close, engineStatusLabel: engineStatusLabel,
                      panelWidthConstraint: panelWidth)
    }

    private final class SettingsScrollContent: NSView {
        override var isFlipped: Bool { true }
    }

    static func symbolButton(_ symbol: String, action: Selector, target: AnyObject, tooltip: String) -> ToolbarButton {
        let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        let image = (NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip) ?? NSImage()).withSymbolConfiguration(config) ?? NSImage()
        let button = ToolbarButton(image: image, target: target, action: action)
        button.isBordered = false
        button.focusRingType = .exterior
        button.imagePosition = .imageOnly
        button.toolTip = tooltip
        button.setAccessibilityLabel(tooltip)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: 36).isActive = true
        button.heightAnchor.constraint(equalToConstant: 36).isActive = true
        return button
    }

    private static func iconBadge(symbol: String) -> NSView {
        let badge = NativeSurfaceView(fill: NativeTheme.raised, radius: 7)
        badge.translatesAutoresizingMaskIntoConstraints = false
        badge.widthAnchor.constraint(equalToConstant: 28).isActive = true
        badge.heightAnchor.constraint(equalToConstant: 28).isActive = true

        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        let img = (NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage()).withSymbolConfiguration(config)
        let imageView = NSImageView(image: img ?? NSImage())
        imageView.contentTintColor = NativeTheme.muted
        imageView.translatesAutoresizingMaskIntoConstraints = false
        badge.addSubview(imageView)
        NSLayoutConstraint.activate([
            imageView.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
            imageView.centerYAnchor.constraint(equalTo: badge.centerYAnchor)
        ])
        return badge
    }

    private static func makeCard(rows: [NSView]) -> NSView {
        let card = NativeSurfaceView(fill: NativeTheme.surface, stroke: NativeTheme.divider, radius: 12)
        card.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 1),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -1),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 1),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -1)
        ])

        for (i, row) in rows.enumerated() {
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            if i < rows.count - 1 {
                let div = NativeSurfaceView(fill: NativeTheme.divider)
                div.translatesAutoresizingMaskIntoConstraints = false
                stack.addArrangedSubview(div)
                div.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
                div.heightAnchor.constraint(equalToConstant: 1).isActive = true
            }
        }
        return card
    }

    private static func sectionTitle(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text.uppercased())
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = NativeTheme.muted
        if let attributed = label.attributedStringValue.mutableCopy() as? NSMutableAttributedString {
            attributed.addAttribute(.kern, value: 1.1, range: NSRange(location: 0, length: attributed.length))
            label.attributedStringValue = attributed
        }
        return label
    }

    private static func modernSettingsRow(icon: NSView, title: String, subtitle: String, control: NSControl) -> NSView {
        let titleLabel = NSTextField(wrappingLabelWithString: title)
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = NativeTheme.label
        titleLabel.maximumNumberOfLines = 0
        titleLabel.lineBreakMode = .byWordWrapping
        let subtitleLabel = NSTextField(wrappingLabelWithString: subtitle)
        subtitleLabel.font = .systemFont(ofSize: 12)
        subtitleLabel.textColor = NativeTheme.muted
        subtitleLabel.lineBreakMode = .byWordWrapping
        subtitleLabel.maximumNumberOfLines = 0
        let text = NSStackView(views: [titleLabel, subtitleLabel])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 3
        text.translatesAutoresizingMaskIntoConstraints = false

        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        for view in [icon, text, control] {
            view.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(view)
        }
        for label in [titleLabel, subtitleLabel] {
            label.widthAnchor.constraint(equalTo: text.widthAnchor).isActive = true
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.setContentCompressionResistancePriority(.required, for: .vertical)
        }
        control.setAccessibilityLabel(title)
        control.setAccessibilityHelp(subtitle)
        let stacked = control is NSSegmentedControl || control is NSTextField
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 12),
            icon.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor, constant: 8),
            icon.bottomAnchor.constraint(lessThanOrEqualTo: row.bottomAnchor, constant: -8),
            icon.centerYAnchor.constraint(equalTo: text.centerYAnchor),
            text.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
            text.topAnchor.constraint(equalTo: row.topAnchor, constant: 12),
            control.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -12)
        ])
        if stacked {
            NSLayoutConstraint.activate([
                text.trailingAnchor.constraint(equalTo: control.trailingAnchor),
                control.leadingAnchor.constraint(equalTo: text.leadingAnchor),
                control.topAnchor.constraint(equalTo: text.bottomAnchor, constant: 8),
                control.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -12)
            ])
        } else {
            if control is NSSlider {
                control.setContentHuggingPriority(.defaultLow, for: .horizontal)
                let sliderWidth = control.widthAnchor.constraint(equalTo: row.widthAnchor, multiplier: 0.48)
                sliderWidth.priority = .init(900)
                sliderWidth.isActive = true
            } else {
                control.setContentHuggingPriority(.required, for: .horizontal)
                control.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
            }
            NSLayoutConstraint.activate([
                text.trailingAnchor.constraint(equalTo: control.leadingAnchor, constant: -12),
                control.centerYAnchor.constraint(equalTo: text.centerYAnchor),
                control.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor, constant: 6),
                control.bottomAnchor.constraint(lessThanOrEqualTo: row.bottomAnchor, constant: -6),
                text.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -12)
            ])
        }
        return row
    }
}
