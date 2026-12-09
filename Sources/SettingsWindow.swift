import AppKit

/// A button that records a shortcut when clicked. It only watches key presses inside
/// Blossom's own window, so it needs no Input Monitoring permission. (The global hotkeys
/// themselves still go through Carbon RegisterEventHotKey.)
final class ShortcutField: NSButton {
    var shortcut: Shortcut? { didSet { updateTitle() } }
    var onRecordingChanged: ((Bool) -> Void)?
    var onRecorded: ((Shortcut) -> Void)?
    var onRejected: ((String) -> Void)?

    private var recording = false { didSet { updateTitle(); onRecordingChanged?(recording) } }

    init() {
        super.init(frame: .zero)
        bezelStyle = .rounded
        target = self
        action = #selector(startRecording)
        widthAnchor.constraint(equalToConstant: 170).isActive = true
        updateTitle()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var acceptsFirstResponder: Bool { recording }

    @objc private func startRecording() {
        recording = true
        window?.makeFirstResponder(self)
    }

    private func stopRecording() {
        guard recording else { return }
        recording = false
        if window?.firstResponder === self { window?.makeFirstResponder(nil) }
    }

    private func updateTitle() {
        title = recording ? "Type shortcut…" : (shortcut?.display ?? "None")
    }

    // ⌘ combinations arrive as key equivalents, not keyDown, so both paths handle them.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard recording, event.type == .keyDown else { return super.performKeyEquivalent(with: event) }
        handle(event)
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard recording else { return super.keyDown(with: event) }
        handle(event)
    }

    private func handle(_ event: NSEvent) {
        if event.keyCode == 53, Shortcut.carbonModifiers(event.modifierFlags) == 0 {  // plain Escape cancels
            stopRecording()
            return
        }
        guard let recorded = Shortcut.from(event: event) else {
            onRejected?("Use ⌘, ⌃ or ⌥ with the key (or an F-key on its own).")
            return
        }
        stopRecording()
        onRecorded?(recorded)
    }

    override func resignFirstResponder() -> Bool {
        if recording { recording = false }  // clicking elsewhere cancels
        return super.resignFirstResponder()
    }
}

/// Settings window with four tabs: Hotkeys, Tiling, Floating Apps, General.
final class SettingsWindowController: NSWindowController {
    private let hotkeys: HotkeyManager
    private let tiler: Tiler
    private let onChange: () -> Void

    private let tabView = NSTabView()
    private var fields: [HotkeyAction: ShortcutField] = [:]
    private let hotkeyStatus = SettingsWindowController.helpLabel("")
    private let snapStatus = SettingsWindowController.helpLabel("")
    private let autoTileOthersBox = NSButton(checkboxWithTitle: "After snapping a window, tile the other windows into the space left",
                                             target: nil, action: nil)
    private let stylePopup = NSPopUpButton()
    private let floatPopup = NSPopUpButton()
    private let modifierPopup = NSPopUpButton()
    private let gapSlider = NSSlider()
    private let gapValue = NSTextField(labelWithString: "")
    private let tilingStatus = SettingsWindowController.helpLabel("")
    private let sharedEdgePopup = NSPopUpButton()
    private let groupIconsBox = NSButton(checkboxWithTitle: "Group menu bar icons: Blossom and floating apps in one item", target: nil, action: nil)
    private let linkedResize: LinkedResize
    private let floatingAppsTab = NSTabViewItem(identifier: "floating")
    private let accessibilityLabel = NSTextField(labelWithString: "")
    private let loginBox = NSButton(checkboxWithTitle: "Open Blossom at login", target: nil, action: nil)
    private let terminalPopup = NSPopUpButton()
    private let loginNote = SettingsWindowController.helpLabel("")
    private let loginApproveButton = NSButton(title: "Open Login Items Settings…", target: nil, action: nil)
    private let accessibilityButton = NSButton(title: "Open Accessibility Settings…", target: nil, action: nil)

    init(hotkeys: HotkeyManager, tiler: Tiler, linkedResize: LinkedResize, onChange: @escaping () -> Void) {
        self.hotkeys = hotkeys
        self.linkedResize = linkedResize
        self.tiler = tiler
        self.onChange = onChange
        // Resizable: the Hotkeys tab outgrows any fixed height as actions are added. Every
        // tab scrolls, so a short window still reaches everything.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 560),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.contentMinSize = NSSize(width: 760, height: 320)
        window.title = "Blossom Settings"
        window.isReleasedWhenClosed = false
        super.init(window: window)

        tabView.addTabViewItem(tab("Hotkeys", buildHotkeysPage()))
        tabView.addTabViewItem(tab("Snapping", buildSnappingPage()))
        tabView.addTabViewItem(tab("Tiling", buildTilingPage()))
        floatingAppsTab.label = "Floating Apps"
        tabView.addTabViewItem(floatingAppsTab)
        tabView.addTabViewItem(tab("General", buildGeneralPage()))

        let container = NSView()
        tabView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(tabView)
        NSLayoutConstraint.activate([
            tabView.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            tabView.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
            tabView.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
            tabView.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -16),
        ])
        window.contentView = container
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show() {
        refresh()
        // An accessory app has no Dock icon; it must activate itself for its window to take
        // keyboard focus, which the recorder needs.
        if #available(macOS 14.0, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        if window?.isVisible == false { window?.center() }
        window?.makeKeyAndOrderFront(nil)
    }

    private func refresh() {
        for (action, field) in fields { field.shortcut = hotkeys.shortcut(for: action) }
        for (actions, status) in [(HotkeyAction.general, hotkeyStatus), (HotkeyAction.snapping, snapStatus)] {
            let taken = actions.filter { hotkeys.unavailable.contains($0) }.map(\.title)
            setStatus(status, taken.isEmpty ? "" : "Taken by another app: \(taken.joined(separator: ", ")). Pick another shortcut.", isError: true)
        }

        modifierPopup.selectItem(at: HotkeyManager.modifierChoices.firstIndex(of: HotkeyManager.baseModifiers) ?? 0)
        autoTileOthersBox.state = tiler.autoTileOthers ? .on : .off
        sharedEdgePopup.selectItem(at: SharedEdgeMode.allCases.firstIndex(of: LinkedResize.mode) ?? 0)
        gapSlider.doubleValue = Double(Tiler.gap)
        gapValue.stringValue = "\(Int(Tiler.gap)) pt"
        stylePopup.selectItem(at: LayoutStyle.allCases.firstIndex(of: tiler.style) ?? 0)
        floatPopup.selectItem(at: FloatMode.allCases.firstIndex(of: tiler.floatMode) ?? 0)
        floatingAppsTab.view = buildFloatingAppsPage()  // the app list changes; rebuild each time

        let trusted = Permissions.isTrusted()
        accessibilityLabel.stringValue = trusted ? "✓ Granted" : "Not granted. Tiling won't work without it."
        accessibilityLabel.textColor = trusted ? .systemGreen : .systemRed
        accessibilityButton.isHidden = trusted
        refreshLoginItem()
        refreshTerminalPopup()
    }

    /// Reads the login item state fresh every time: the user can change it in System
    /// Settings while this window is closed.
    private func refreshLoginItem(error: String? = nil) {
        let state = LoginItem.state
        loginBox.state = (state == .on || state == .needsApproval) ? .on : .off
        loginBox.isEnabled = state != .unavailable
        loginApproveButton.isHidden = state != .needsApproval
        let note: String
        switch state {
        case .on:            note = "Blossom starts when you log in. Also listed in System Settings → General → Login Items."
        case .off:           note = "Blossom starts only when you open it."
        case .needsApproval: note = "macOS is waiting for you to allow Blossom in Login Items."
        case .unavailable:   note = "Available once Blossom is installed in /Applications (./build.sh install)."
        }
        loginNote.stringValue = error ?? note
        loginNote.textColor = error != nil || state == .needsApproval ? .systemOrange : .secondaryLabelColor
    }

    /// Installed terminals, plus the current choice even if it's missing, so the setting
    /// never silently changes.
    private func refreshTerminalPopup() {
        terminalPopup.removeAllItems()
        var choices = TerminalLauncher.installed
        let current = TerminalLauncher.chosen
        if !choices.contains(where: { $0.bundleID == current.bundleID }) { choices.insert(current, at: 0) }
        for terminal in choices {
            let installed = TerminalLauncher.url(of: terminal) != nil
            terminalPopup.addItem(withTitle: installed ? terminal.name : "\(terminal.name) (not installed)")
            terminalPopup.lastItem?.representedObject = terminal.bundleID
        }
        terminalPopup.selectItem(at: choices.firstIndex { $0.bundleID == current.bundleID } ?? 0)
        terminalPopup.target = self
        terminalPopup.action = #selector(terminalChanged)
    }

    @objc private func terminalChanged() {
        guard let id = terminalPopup.selectedItem?.representedObject as? String,
              let terminal = TerminalLauncher.known.first(where: { $0.bundleID == id }) else { return }
        TerminalLauncher.chosen = terminal
    }

    @objc private func loginToggled() {
        refreshLoginItem(error: LoginItem.set(loginBox.state == .on))
    }

    @objc private func openLoginItems() {
        LoginItem.openSystemSettings()
    }

    // MARK: Pages

    private func buildHotkeysPage() -> NSView {
        for mods in HotkeyManager.modifierChoices {
            modifierPopup.addItem(withTitle: Shortcut(keyCode: 0, modifiers: mods, key: "").display)
        }
        modifierPopup.target = self
        modifierPopup.action = #selector(modifiersChanged)
        var rows: [[NSView]] = [
            [label("Modifier keys:"), modifierPopup, NSGridCell.emptyContentView],
            [NSGridCell.emptyContentView, Self.helpLabel("Used with every default shortcut, here and on the Snapping tab. Shortcuts you've recorded yourself don't change."), NSGridCell.emptyContentView],
        ]
        rows += hotkeyRows(HotkeyAction.general, status: hotkeyStatus)
        let defaults = NSButton(title: "Restore Defaults", target: self, action: #selector(restoreDefaults))
        defaults.bezelStyle = .rounded
        let footer = NSStackView(views: [defaults, hotkeyStatus])
        footer.orientation = .vertical
        footer.alignment = .leading
        footer.spacing = 6

        return page(intro: "Click a shortcut, then press the new keys. A hotkey needs ⌘, ⌃ or ⌥ (F-keys work alone).",
                    grid: grid(rows), footer: footer)
    }

    private func buildSnappingPage() -> NSView {
        // Same groups and order as the Snap Window menu, with a little space between groups.
        let table = grid(hotkeyRows(HotkeyAction.snapping, status: snapStatus))
        var row = 0
        for group in HotkeyAction.snapGroups {
            if row > 0 { table.row(at: row).topPadding = 10 }
            row += group.count
        }
        table.column(at: 0).xPlacement = .center   // icons
        table.column(at: 1).xPlacement = .leading  // names
        table.rowAlignment = .none                 // image views have no baseline; center rows instead
        for index in 0..<table.numberOfRows { table.row(at: index).yPlacement = .center }
        table.rowSpacing = 8
        autoTileOthersBox.target = self
        autoTileOthersBox.action = #selector(autoTileOthersToggled)
        let footer = NSStackView(views: [autoTileOthersBox, snapStatus])
        footer.orientation = .vertical
        footer.alignment = .leading
        footer.spacing = 6
        return page(intro: "Move the window you're working in to part of its screen. The Snap Window menu has the same items. Thirds and Two Thirds move to the next position when pressed again; Top and Bottom Half stretch to full height; Maximize or Center again puts the window back where it was. Restore Defaults on the Hotkeys tab resets these too.",
                    grid: table, footer: footer)
    }

    @objc private func sharedEdgeModeChanged() {
        let index = sharedEdgePopup.indexOfSelectedItem
        guard SharedEdgeMode.allCases.indices.contains(index) else { return }
        linkedResize.setMode(SharedEdgeMode.allCases[index])
    }

    @objc private func autoTileOthersToggled() {
        tiler.autoTileOthers = autoTileOthersBox.state == .on
    }

    /// One row per action: name, recorder, Clear. Messages go to `status`.
    private func hotkeyRows(_ actions: [HotkeyAction], status: NSTextField) -> [[NSView]] {
        var rows: [[NSView]] = []
        for action in actions {
            let field = ShortcutField()
            field.onRecordingChanged = { [weak self] recording in
                guard let self else { return }
                if recording {
                    self.hotkeys.pauseAll()
                    self.setStatus(status, "Press the new shortcut. Esc cancels.", isError: false)
                } else {
                    self.hotkeys.registerAll()
                }
            }
            field.onRecorded = { [weak self] shortcut in self?.apply(shortcut, to: action, status: status) }
            field.onRejected = { [weak self] message in self?.setStatus(status, message, isError: true) }
            fields[action] = field

            let clear = NSButton(title: "Clear", target: self, action: #selector(clearShortcut(_:)))
            clear.bezelStyle = .rounded
            clear.identifier = NSUserInterfaceItemIdentifier(action.rawValue)
            if HotkeyAction.snapping.contains(action), let image = action.snapIcon(size: NSSize(width: 26, height: 18)) {
                // Snap rows lead with the same picture as the menu: [icon, name, shortcut, Clear].
                let icon = NSImageView(image: image)
                icon.contentTintColor = .labelColor
                rows.append([icon, label(action.title), field, clear])
            } else {
                rows.append([label(action.title + ":"), field, clear])
            }
        }
        return rows
    }

    private func buildTilingPage() -> NSView {
        stylePopup.addItems(withTitles: LayoutStyle.allCases.map(\.title))
        stylePopup.target = self
        stylePopup.action = #selector(styleChanged)
        floatPopup.addItems(withTitles: FloatMode.allCases.map(\.title))
        floatPopup.target = self
        floatPopup.action = #selector(floatModeChanged)
        let reset = NSButton(title: "Reset", target: self, action: #selector(resetLearnedSizes))
        sharedEdgePopup.addItems(withTitles: SharedEdgeMode.allCases.map(\.title))
        sharedEdgePopup.target = self
        sharedEdgePopup.action = #selector(sharedEdgeModeChanged)
        reset.bezelStyle = .rounded

        gapSlider.minValue = Double(Tiler.gapRange.lowerBound)
        gapSlider.maxValue = Double(Tiler.gapRange.upperBound)
        gapSlider.numberOfTickMarks = Int(Tiler.gapRange.upperBound - Tiler.gapRange.lowerBound) + 1  // one per point
        gapSlider.allowsTickMarkValuesOnly = true
        gapSlider.isContinuous = true            // the label follows the drag…
        gapSlider.target = self
        gapSlider.action = #selector(gapChanged)
        gapSlider.widthAnchor.constraint(equalToConstant: 200).isActive = true
        gapValue.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        let gapRow = NSStackView(views: [gapSlider, gapValue])
        gapRow.spacing = 10

        let rows: [[NSView]] = [
            [label("Layout:"), stylePopup],
            [NSGridCell.emptyContentView, Self.helpLabel("Grid fits windows to a near-square grid. Master + Stack gives the frontmost window 60%. Columns puts everything in one row. Smart Columns makes 2 columns (3 on an ultrawide screen), then splits them into top and bottom. Settle keeps each window close to where it is and tidies up; press again after a change to settle again.")],
            [label("Floating windows:"), floatPopup],
            [NSGridCell.emptyContentView, Self.helpLabel("“Tile Around Them” keeps other windows out of floating apps' way. Each app can have its own choice: see Floating Apps, or its menu bar icon's menu.")],
            [label("Gap between windows:"), gapRow],
            [NSGridCell.emptyContentView, Self.helpLabel("Also used for snapping. Changing it while tiled re-tiles straight away.")],
            [label("Shared edges:"), sharedEdgePopup],
            [NSGridCell.emptyContentView, Self.helpLabel("Hover over the border between two windows and drag it to resize both, like iPad Split View.")],
            [label("Learned window sizes:"), reset],
            [NSGridCell.emptyContentView, Self.helpLabel("Blossom remembers each app's minimum window size. Reset if an app's cells look too large.")],
        ]
        return page(intro: nil, grid: grid(rows), footer: tilingStatus)
    }

    /// Every floating app, running or not, with its own auto-tuck setting. These used to
    /// live only in each app's menu bar icon menu, which only exists while the app runs.
    private func buildFloatingAppsPage() -> NSView {
        groupIconsBox.target = self
        groupIconsBox.action = #selector(groupIconsToggled)
        groupIconsBox.state = TuckSettings.groupMenuBarIcons ? .on : .off
        let apps = Self.floatingApps()
        let intro = "Apps assigned to All Desktops in the Dock, or ticked under Floating Apps in Blossom's menu."
        guard !apps.isEmpty else {
            return page(intro: intro, grid: grid([[Self.helpLabel("No floating apps yet.")]]), footer: groupIconsBox)
        }

        var rows: [[NSView]] = [[NSGridCell.emptyContentView, boldLabel("Auto-tuck"), boldLabel("When tiling"), boldLabel("If it has no window")]]
        for app in apps {
            let icon = NSImageView(image: app.icon ?? NSImage())
            icon.imageScaling = .scaleProportionallyUpOrDown
            icon.widthAnchor.constraint(equalToConstant: 20).isActive = true
            icon.heightAnchor.constraint(equalToConstant: 20).isActive = true
            let name = NSStackView(views: [icon, NSTextField(labelWithString: app.name)])
            name.spacing = 6

            let popup = NSPopUpButton()
            popup.addItems(withTitles: TuckSettings.AutoTuckMode.allCases.map(\.title))
            popup.selectItem(at: TuckSettings.AutoTuckMode.allCases.firstIndex(of: TuckSettings.autoTuckMode(for: app.id)) ?? 0)
            popup.identifier = NSUserInterfaceItemIdentifier(app.id)
            popup.target = self
            popup.action = #selector(autoTuckChanged(_:))

            let tiling = NSPopUpButton()
            tiling.addItems(withTitles: ["Default"] + FloatMode.allCases.map(\.title))
            tiling.selectItem(at: TuckSettings.floatMode(for: app.id).flatMap { FloatMode.allCases.firstIndex(of: $0) }.map { $0 + 1 } ?? 0)
            tiling.identifier = NSUserInterfaceItemIdentifier(app.id)
            tiling.target = self
            tiling.action = #selector(appFloatModeChanged(_:))

            let newWindow = NSButton(checkboxWithTitle: "Open a new one", target: self, action: #selector(newWindowToggled(_:)))
            newWindow.state = TuckSettings.isAutoRequestNewWindowEnabled(for: app.id) ? .on : .off
            newWindow.identifier = NSUserInterfaceItemIdentifier(app.id)
            rows.append([name, popup, tiling, newWindow])
        }
        let table = grid(rows)
        table.column(at: 0).xPlacement = .leading
        table.rowAlignment = .none
        for index in 0..<table.numberOfRows { table.row(at: index).yPlacement = .center }

        let footer = NSStackView(views: [groupIconsBox, Self.helpLabel("“When switching Spaces” hides the app when you change desktops, unless it's the app you're using. “Default” follows Floating windows on the Tiling tab.")])
        footer.orientation = .vertical
        footer.alignment = .leading
        footer.spacing = 6
        return page(intro: intro + " Each app's menu bar icon menu has the same options.", grid: table, footer: footer)
    }

    private func buildGeneralPage() -> NSView {
        accessibilityButton.target = self
        accessibilityButton.action = #selector(openAccessibility)
        accessibilityButton.bezelStyle = .rounded
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        loginBox.target = self
        loginBox.action = #selector(loginToggled)
        loginApproveButton.target = self
        loginApproveButton.action = #selector(openLoginItems)
        loginApproveButton.bezelStyle = .rounded
        let rows: [[NSView]] = [
            [label("Startup:"), loginBox],
            [label("Terminal:"), terminalPopup],
            [NSGridCell.emptyContentView, Self.helpLabel("Open Terminal (⌃⌥T by default, see Hotkeys) opens a new window of this app on the current desktop.")],
            [NSGridCell.emptyContentView, loginNote],
            [NSGridCell.emptyContentView, loginApproveButton],
            [label("Accessibility:"), accessibilityLabel],
            [NSGridCell.emptyContentView, accessibilityButton],
            [NSGridCell.emptyContentView, Self.helpLabel("Blossom needs Accessibility to move and resize windows. Tuck's hide/show works without it.")],
            [label("Version:"), NSTextField(labelWithString: version)],
        ]
        return page(intro: nil, grid: grid(rows), footer: nil)
    }

    // MARK: Building blocks

    private final class FlippedView: NSView { override var isFlipped: Bool { true } }

    private func tab(_ title: String, _ view: NSView) -> NSTabViewItem {
        let item = NSTabViewItem(identifier: title)
        item.label = title
        item.view = view
        return item
    }

    /// The layout every tab shares (the Snapping tab's): an intro line at the top, the
    /// content in a scroll view that takes all the remaining height (scroll bar on the
    /// right), and a footer pinned to the bottom. Buttons and status lines go in the footer
    /// so they stay in view however long the content gets.
    private func page(intro: String?, grid content: NSView, footer: NSView?) -> NSView {
        let container = NSView()
        var constraints: [NSLayoutConstraint] = []

        // Scrolling content. Flipped, so it starts at the top when shorter than the view.
        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        content.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(content)
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.documentView = document
        container.addSubview(scroll)
        constraints += [
            content.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 16),
            content.trailingAnchor.constraint(lessThanOrEqualTo: document.trailingAnchor, constant: -16),
            content.topAnchor.constraint(equalTo: document.topAnchor, constant: 4),
            document.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: 8),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            scroll.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 8),
            scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -8),
        ]

        if let intro {
            let label = Self.helpLabel(intro)
            label.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(label)
            constraints += [
                label.topAnchor.constraint(equalTo: container.topAnchor, constant: 20),
                label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 24),
                label.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -24),
                scroll.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 12),
            ]
        } else {
            constraints.append(scroll.topAnchor.constraint(equalTo: container.topAnchor, constant: 16))
        }

        if let footer {
            footer.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(footer)
            constraints += [
                footer.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 12),
                footer.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 24),
                footer.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -24),
                footer.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -16),
            ]
        } else {
            constraints.append(scroll.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -12))
        }
        NSLayoutConstraint.activate(constraints)
        return container
    }

    private func grid(_ rows: [[NSView]]) -> NSGridView {
        let grid = NSGridView(views: rows)
        grid.rowSpacing = 12
        grid.columnSpacing = 12
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        return grid
    }

    private func label(_ text: String) -> NSTextField {
        NSTextField(labelWithString: text)
    }

    private func boldLabel(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = .boldSystemFont(ofSize: NSFont.smallSystemFontSize)
        field.textColor = .secondaryLabelColor
        return field
    }

    private static func helpLabel(_ text: String) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        field.textColor = .secondaryLabelColor
        field.preferredMaxLayoutWidth = 380
        return field
    }

    private func setStatus(_ field: NSTextField, _ text: String, isError: Bool) {
        field.stringValue = text
        field.textColor = isError ? .systemRed : .secondaryLabelColor
    }

    /// Floating apps for the list: running ones use the running app's bundle ID (the key
    /// Tuck's settings use), others resolve through Launch Services. Dock entries for apps
    /// no longer installed are skipped.
    private static func floatingApps() -> [(id: String, name: String, icon: NSImage?)] {
        var canonical: [String: String] = [:]  // lowercased → best-cased bundle ID
        for id in SpacesPrefs.dockAllDesktopsBundleIDs() { canonical[id] = id }
        for id in SpacesPrefs.manualBundleIDs() { canonical[id.lowercased()] = id }
        var running: [String: NSRunningApplication] = [:]
        for app in NSWorkspace.shared.runningApplications {
            guard let id = app.bundleIdentifier, canonical[id.lowercased()] != nil else { continue }
            canonical[id.lowercased()] = id
            running[id] = app
        }
        return canonical.values.compactMap { id -> (id: String, name: String, icon: NSImage?)? in
            if let app = running[id] { return (id, app.localizedName ?? id, app.icon) }
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
            return (id, FileManager.default.displayName(atPath: url.path), NSWorkspace.shared.icon(forFile: url.path))
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: Actions

    private func apply(_ shortcut: Shortcut?, to action: HotkeyAction, status: NSTextField) {
        switch hotkeys.set(shortcut, for: action) {
        case .ok:
            setStatus(status, "", isError: false)
        case .takenByOtherApp:
            setStatus(status, "\(shortcut?.display ?? "That shortcut") is taken by another app. Kept the previous one.", isError: true)
        case .usedBy(let other):
            setStatus(status, "\(shortcut?.display ?? "") is already used for \(other.title).", isError: true)
        }
        fields[action]?.shortcut = hotkeys.shortcut(for: action)
        onChange()
    }

    @objc private func clearShortcut(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, let action = HotkeyAction(rawValue: raw) else { return }
        apply(nil, to: action, status: HotkeyAction.snapping.contains(action) ? snapStatus : hotkeyStatus)
    }

    @objc private func modifiersChanged() {
        let choices = HotkeyManager.modifierChoices
        guard choices.indices.contains(modifierPopup.indexOfSelectedItem) else { return }
        hotkeys.setBaseModifiers(choices[modifierPopup.indexOfSelectedItem])
        refresh()   // shows the new shortcuts, and any now taken by other apps
        onChange()  // menu titles
    }

    @objc private func restoreDefaults() {
        HotkeyManager.baseModifiers = HotkeyManager.modifierChoices[0]  // ⌃⌥
        hotkeys.resetToDefaults()
        refresh()
        onChange()
    }

    @objc private func styleChanged() {
        let index = stylePopup.indexOfSelectedItem
        guard LayoutStyle.allCases.indices.contains(index) else { return }
        tiler.setStyle(LayoutStyle.allCases[index])
        onChange()
    }

    /// Updates the label on every step of the drag, but re-tiles only when the mouse is
    /// released, so dragging doesn't shuffle windows dozens of times.
    @objc private func gapChanged() {
        let gap = CGFloat(gapSlider.doubleValue.rounded())
        gapValue.stringValue = "\(Int(gap)) pt"
        if NSApp.currentEvent?.type != .leftMouseDragged { tiler.setGap(gap) }  // click, release, or keyboard
    }

    @objc private func floatModeChanged() {
        let index = floatPopup.indexOfSelectedItem
        guard FloatMode.allCases.indices.contains(index) else { return }
        tiler.setFloatMode(FloatMode.allCases[index])
    }

    @objc private func resetLearnedSizes() {
        MinSizeCache.reset()
        setStatus(tilingStatus, "Learned window sizes cleared.", isError: false)
    }

    @objc private func autoTuckChanged(_ sender: NSPopUpButton) {
        let modes = TuckSettings.AutoTuckMode.allCases
        guard let id = sender.identifier?.rawValue, modes.indices.contains(sender.indexOfSelectedItem) else { return }
        TuckSettings.setAutoTuckMode(modes[sender.indexOfSelectedItem], for: id)
    }

    @objc private func groupIconsToggled() {
        TuckSettings.groupMenuBarIcons = groupIconsBox.state == .on
        onChange()
    }

    @objc private func appFloatModeChanged(_ sender: NSPopUpButton) {
        guard let id = sender.identifier?.rawValue, sender.indexOfSelectedItem >= 0 else { return }
        tiler.setFloatMode(sender.indexOfSelectedItem == 0 ? nil : FloatMode.allCases[sender.indexOfSelectedItem - 1], for: id)
    }

    @objc private func newWindowToggled(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        if (sender.state == .on) != TuckSettings.isAutoRequestNewWindowEnabled(for: id) {
            TuckSettings.toggleAutoRequestNewWindow(for: id)
        }
    }

    @objc private func openAccessibility() {
        _ = Permissions.isTrusted(prompt: true)
        Permissions.openAccessibilitySettings()
    }
}
