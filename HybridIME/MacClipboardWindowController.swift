import AppKit
import Carbon
import CoreGraphics
import InputMethodKit
import SwiftUI

private final class MacClipboardPanel: NSPanel {
    var onCancel: (() -> Void)?
    var onKeyDown: ((NSEvent) -> Bool)?
    var isEditingItem: (() -> Bool)?
    let tooltips = MacClipboardTooltips()

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if handleItemEditingShortcut(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, handleItemEditingShortcut(event) { return }
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .keyDown:
            tooltips.dismissForInteraction()
        default:
            break
        }
        if event.type == .keyDown, attachedSheet == nil, !(firstResponder is NSTextView),
           onKeyDown?(event) == true { return }
        super.sendEvent(event)
    }

    private func handleItemEditingShortcut(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift, .function])
        guard event.type == .keyDown, modifiers == .command,
              isKeyWindow, attachedSheet == nil, isEditingItem?() == true,
              let editor = firstResponder as? NSTextView, editor.isEditable, !editor.isFieldEditor else {
            return false
        }

        // The nonactivating panel can receive these events without an Edit menu.
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "a":
            editor.selectAll(nil)
        case "c":
            editor.copy(nil)
        case "v":
            editor.paste(nil)
        default:
            return false
        }
        tooltips.dismissForInteraction()
        return true
    }
}

final class MacClipboardTooltips {
    private let anchors = NSHashTable<MacClipboardTooltipAnchor>.weakObjects()
    private weak var window: NSWindow?
    private weak var hovered: MacClipboardTooltipAnchor?
    private weak var suppressed: MacClipboardTooltipAnchor?
    private var hoveredText: String?
    private var hoveredSince = TimeInterval.zero
    private var displayedText: String?
    private var timer: Timer?

    private lazy var bubbleLabel: NSTextField = {
        let label = NSTextField(labelWithString: "")
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setAccessibilityElement(false)
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    private lazy var bubble: NSPanel = {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        let background = NSVisualEffectView()
        background.material = .popover
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 6
        background.layer?.masksToBounds = true
        background.addSubview(bubbleLabel)
        NSLayoutConstraint.activate([
            bubbleLabel.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 8),
            bubbleLabel.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -8),
            bubbleLabel.topAnchor.constraint(equalTo: background.topAnchor, constant: 5),
            bubbleLabel.bottomAnchor.constraint(equalTo: background.bottomAnchor, constant: -5),
        ])
        panel.contentView = background
        return panel
    }()

    func register(_ anchor: MacClipboardTooltipAnchor) {
        anchors.add(anchor)
    }

    func start(in window: NSWindow) {
        stop()
        self.window = window
        // Query the pointer while the panel is visible, including when another app owns keyboard focus.
        let timer = Timer(timeInterval: 0.08, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateHover() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        hovered = nil
        hoveredText = nil
        suppressed = nil
        hideBubble()
        window = nil
    }

    func dismissForInteraction() {
        suppressed = hovered
        hideBubble()
    }

    private func updateHover() {
        guard let window, window.isVisible, window.attachedSheet == nil else {
            hovered = nil
            hoveredText = nil
            hideBubble()
            return
        }
        let pointer = NSEvent.mouseLocation
        let target = window.frame.contains(pointer)
            && NSWindow.windowNumber(at: pointer, belowWindowWithWindowNumber: 0) == window.windowNumber
            ? anchor(at: pointer, in: window) : nil
        if target !== hovered || target?.text != hoveredText {
            hovered = target
            hoveredText = target?.text
            hoveredSince = ProcessInfo.processInfo.systemUptime
            hideBubble()
        }
        if target !== suppressed { suppressed = nil }
        guard let target, target !== suppressed, NSEvent.pressedMouseButtons == 0,
              ProcessInfo.processInfo.systemUptime - hoveredSince >= 0.5,
              displayedText != target.text else { return }
        showBubble(target.text, near: pointer, in: window)
    }

    private func anchor(at pointer: NSPoint, in window: NSWindow) -> MacClipboardTooltipAnchor? {
        let windowPoint = window.convertPoint(fromScreen: pointer)
        // In an overlap, prefer the more specific control over a larger surrounding region.
        let matches = anchors.allObjects.compactMap { anchor -> (anchor: MacClipboardTooltipAnchor, area: CGFloat)? in
            guard let bounds = anchor.hitBounds(in: window), bounds.contains(windowPoint) else { return nil }
            return (anchor, bounds.width * bounds.height)
        }
        return matches.min { $0.area < $1.area }?.anchor
    }

    private func showBubble(_ text: String, near pointer: NSPoint, in window: NSWindow) {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) else { return }
        bubbleLabel.stringValue = text
        let labelSize = bubbleLabel.intrinsicContentSize
        let bounds = screen.visibleFrame
        let size = NSSize(width: min(labelSize.width + 16, bounds.width), height: labelSize.height + 10)
        let x = min(max(pointer.x + 12, bounds.minX), max(bounds.minX, bounds.maxX - size.width))
        let below = pointer.y - size.height - 16
        let y = below >= bounds.minY ? below : min(pointer.y + 16, bounds.maxY - size.height)
        bubble.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: size), display: true)
        if bubble.parent !== window { window.addChildWindow(bubble, ordered: .above) }
        bubble.orderFrontRegardless()
        displayedText = text
    }

    private func hideBubble() {
        guard displayedText != nil else { return }
        bubble.parent?.removeChildWindow(bubble)
        bubble.orderOut(nil)
        displayedText = nil
    }
}

@MainActor
final class MacClipboardWindowController: NSObject {
    static let shared = MacClipboardWindowController()

    private let history = MacClipboardHistory.shared
    private lazy var cloudSync = MacClipboardCloudSync(history: history)
    private lazy var selection = MacClipboardPanelSelection(history: history)
    private let floatingPreference = "showsFloatingClipboardButton"
    private var showsFloatingButton = false
    private var statusItem: NSStatusItem?
    private var floatingUpdate: Task<Void, Never>?
    private var inputTargetUpdate: Task<Void, Never>?

    private weak var inputController: InputMethodController?
    private weak var inputClient: AnyObject?
    private var inputPID: pid_t?
    private var inputSession = UUID()
    private var panelSession: UUID?
    private var panelPasteTargetPID: pid_t?
    private var panelIsOpen = false

    private lazy var historyPanel: MacClipboardPanel = {
        let panel = MacClipboardPanel(
            contentRect: NSRect(x: 0, y: 0, width: 350, height: 330),
            styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.onCancel = { [weak self] in self?.closePanel() }
        panel.onKeyDown = { [weak self] in self?.handlePanelNavigation($0) == true }
        panel.isEditingItem = { [weak self] in self?.selection.isEditingItem == true }
        configure(panel)
        return panel
    }()

    private lazy var floatingPanel: NSPanel = {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 30, height: 30),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        let button = NSButton(
            image: NSImage(systemSymbolName: "clipboard", accessibilityDescription: "開啟剪貼簿")
                ?? NSImage(),
            target: self,
            action: #selector(openFromFloatingButton)
        )
        button.bezelStyle = .regularSquare
        button.toolTip = "剪貼簿（⌃⇧V）"
        button.setAccessibilityLabel("開啟剪貼簿")
        panel.contentView = button
        configure(panel)
        return panel
    }()

    private func configure(_ panel: NSPanel) {
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient]
    }

    func start() {
        guard statusItem == nil else { return }
        showsFloatingButton = UserDefaults.standard.bool(forKey: floatingPreference)
        history.onCapture = { [weak self] in self?.cloudSync.requestSync(afterLocalChange: true) }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "clipboard", accessibilityDescription: "剪貼簿")
            button.image?.isTemplate = true
            button.toolTip = "剪貼簿：點按開啟，按右鍵設定"
            button.target = self
            button.action = #selector(statusItemPressed(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item
    }

    func track(controller: InputMethodController, sender: Any?) {
        guard let sender else { return }
        if panelIsOpen, historyPanel.isKeyWindow || historyPanel.attachedSheet != nil { return }
        let object = sender as AnyObject
        if inputController === controller, inputClient === object {
            if inputPID == nil {
                scheduleInputTargetUpdate()
            } else {
                scheduleFloatingUpdate()
            }
            return
        }

        inputTargetUpdate?.cancel()
        inputTargetUpdate = nil
        inputController = controller
        inputClient = object
        inputPID = nil
        inputSession = UUID()
        scheduleInputTargetUpdate()
    }

    private func scheduleInputTargetUpdate() {
        guard inputTargetUpdate == nil else { return }
        let session = inputSession
        // Resolve the host after InputMethodKit has returned from its current event.
        inputTargetUpdate = Task { @MainActor [weak self] in
            guard !Task.isCancelled, let self, self.inputSession == session else { return }
            self.inputTargetUpdate = nil
            self.resolveInputHost()
            if let panelSession = self.panelSession, panelSession != session {
                self.closePanel(restoreFloatingButton: false)
            }
            self.scheduleFloatingUpdate()
        }
    }

    func stopTracking(controller: InputMethodController) {
        if inputController === controller { clearInputTarget() }
    }

    func applicationDidDeactivate(pid: pid_t) {
        if panelPasteTargetPID == pid { panelPasteTargetPID = nil }
        if inputPID == pid { clearInputTarget() }
    }

    func textClientDidClick(controller: InputMethodController) {
        if inputController === controller, panelIsOpen {
            closePanel()
        }
    }

    func handleKey(_ event: NSEvent, controller: InputMethodController) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift, .function])
        if modifiers == [.control, .shift], event.charactersIgnoringModifiers?.lowercased() == "v" {
            if !event.isARepeat {
                Task { @MainActor [weak self] in self?.togglePanel(anchor: nil) }
            }
            return true
        }

        guard panelIsOpen, !historyPanel.isKeyWindow, inputController === controller else {
            return false
        }
        if handlePanelNavigation(event) { return true }
        closePanel()
        return false
    }

    private func handlePanelNavigation(_ event: NSEvent) -> Bool {
        guard !selection.isEditingItem else { return false }
        guard event.modifierFlags.intersection([.command, .control, .option, .shift, .function]).isEmpty else {
            return false
        }
        switch event.keyCode {
        case 53:
            closePanel()
        case 125, 126:
            selection.move(by: event.keyCode == 125 ? 1 : -1)
        case 36, 76:
            if let clip = selection.selectedClip { choose(clip) }
        default:
            return false
        }
        return true
    }

    @objc private func openFromFloatingButton() {
        togglePanel(anchor: floatingPanel.frame)
    }

    @objc private func statusItemPressed(_ sender: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            let menu = NSMenu()
            menu.autoenablesItems = false
            addMenuItem("開啟剪貼簿", action: #selector(openFromStatusMenu), to: menu)
            menu.addItem(.separator())
            let floating = addMenuItem("顯示浮動剪貼簿按鈕", action: #selector(toggleFloatingButton), to: menu)
            floating.state = showsFloatingButton ? .on : .off
            let capture = addMenuItem("自動儲存剪貼簿", action: #selector(toggleAutomaticCapture), to: menu)
            capture.state = history.automaticallySaves ? .on : .off
            menu.addItem(.separator())
            let sync = addMenuItem("剪貼簿 iCloud 同步", action: #selector(toggleCloudSync), to: menu)
            sync.state = cloudSync.enabled ? .on : .off
            let syncNow = addMenuItem("立即同步", action: #selector(syncClipboardNow), to: menu)
            syncNow.isEnabled = cloudSync.enabled
            if cloudSync.enabled, let lastSync = cloudSync.lastSync {
                let date = lastSync.formatted(date: .abbreviated, time: .shortened)
                let timestamp = NSMenuItem(title: "上次同步：\(date)", action: nil, keyEquivalent: "")
                timestamp.isEnabled = false
                menu.addItem(timestamp)
            }
            menu.popUp(positioning: nil, at: .zero, in: sender)
        } else {
            togglePanel(anchor: statusAnchor())
        }
    }

    @discardableResult
    private func addMenuItem(_ title: String, action: Selector, to menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return item
    }

    @objc private func openFromStatusMenu() {
        if !panelIsOpen { togglePanel(anchor: statusAnchor()) }
    }

    @objc private func toggleFloatingButton() {
        showsFloatingButton.toggle()
        UserDefaults.standard.set(showsFloatingButton, forKey: floatingPreference)
        if showsFloatingButton {
            scheduleFloatingUpdate()
        } else {
            floatingUpdate?.cancel()
            floatingUpdate = nil
            floatingPanel.orderOut(nil)
        }
    }

    @objc private func toggleAutomaticCapture() {
        history.setAutomaticallySaves(!history.automaticallySaves)
    }

    @objc private func toggleCloudSync() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if self.cloudSync.enabled {
                await self.cloudSync.setEnabled(false)
                return
            }

            let alert = NSAlert()
            alert.messageText = "啟用剪貼簿 iCloud 同步？"
            alert.informativeText = "現有和之後儲存的文字、網址、圖片及分類會上傳到你的 iCloud 私人資料庫，並與登入同一 Apple 帳戶的裝置合併。"
            alert.addButton(withTitle: "啟用")
            alert.addButton(withTitle: "取消")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            if !self.panelIsOpen { self.togglePanel(anchor: self.statusAnchor()) }
            await self.cloudSync.setEnabled(true)
        }
    }

    @objc private func syncClipboardNow() {
        if !panelIsOpen { togglePanel(anchor: statusAnchor()) }
        cloudSync.requestSync(showResult: true, restoringMissingCategorizedText: true)
    }

    private func statusAnchor() -> NSRect? {
        guard let button = statusItem?.button, let window = button.window else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    private func togglePanel(anchor: NSRect?) {
        if panelIsOpen {
            closePanel()
            return
        }
        if inputPID == nil { resolveInputHost() }
        if let client = currentInputClient, client.selectedRange().location != NSNotFound {
            panelSession = inputSession
        } else {
            panelSession = nil
        }
        if let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
           pid != ProcessInfo.processInfo.processIdentifier {
            panelPasteTargetPID = pid
        }
        selection.selectedID = nil
        let content = MacClipboardPanelView(
            history: history, selection: selection,
            tooltips: historyPanel.tooltips,
            onChoose: { [weak self] in self?.choose($0) },
            onClose: { [weak self] in self?.closePanel() },
            onEditFocus: { [weak self] in self?.historyPanel.makeKey() },
            onHistoryChanged: { [weak self] in self?.cloudSync.requestSync(afterLocalChange: true) }
        )
        historyPanel.contentViewController = NSHostingController(rootView: content)
        historyPanel.setContentSize(NSSize(width: 350, height: 330))
        let mouse = NSEvent.mouseLocation
        position(historyPanel, by: anchor ?? caretRect() ?? NSRect(origin: mouse, size: .zero))
        CandidateWindowController.shared.hide()
        if showsFloatingButton { floatingPanel.orderOut(nil) }
        history.setCaptureAvailabilityMonitoring(true)
        panelIsOpen = true
        historyPanel.orderFrontRegardless()
        historyPanel.tooltips.start(in: historyPanel)
        cloudSync.panelDidOpen()
    }

    private func closePanel(restoreFloatingButton: Bool = true) {
        historyPanel.tooltips.stop()
        historyPanel.orderOut(nil)
        selection.pendingClear = nil
        selection.isAddingCategory = false
        selection.renamingCategoryID = nil
        selection.orderTarget = nil
        selection.isEditingItem = false
        selection.pasteIssue = nil
        panelIsOpen = false
        panelSession = nil
        panelPasteTargetPID = nil
        history.setCaptureAvailabilityMonitoring(false)
        cloudSync.panelDidClose()
        if restoreFloatingButton { scheduleFloatingUpdate() }
    }

    private func choose(_ clip: MacClipboardHistory.Clip) {
        guard panelIsOpen else { return }
        selection.pasteIssue = nil
        if clip.kind != .image, let text = clip.text, panelSession == inputSession,
           let inputController, let client = currentInputClient,
           client.selectedRange().location != NSNotFound {
            closePanel()
            inputController.insertClipboardHistoryText(text, into: client)
            return
        }

        let pasteboardChangeCount: Int
        do {
            pasteboardChangeCount = try history.copyToPasteboard(clip)
        } catch {
            // The store reports a copy error in the panel.
            return
        }
        // Return from the selection event before closing the panel and posting the shortcut.
        DispatchQueue.main.async { [weak self, weak panelContent = historyPanel.contentViewController] in
            guard let self, let panelContent, self.historyPanel.contentViewController === panelContent else { return }
            self.pasteCopiedItem(pasteboardChangeCount: pasteboardChangeCount, kind: clip.kind)
        }
    }

    private func pasteCopiedItem(pasteboardChangeCount: Int, kind: MacClipboardHistory.Clip.Kind) {
        guard panelIsOpen else { return }
        guard NSPasteboard.general.changeCount == pasteboardChangeCount else {
            selection.pasteIssue = .clipboardChanged
            return
        }
        guard let pid = panelPasteTargetPID,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
            selection.pasteIssue = .targetUnavailable
            return
        }
        guard CGPreflightPostEventAccess() else {
            selection.pasteIssue = .permissionRequired
            if #unavailable(macOS 27.3), kind == .image {
                _ = CGRequestPostEventAccess()
            }
            return
        }

        let key = CGKeyCode(kVK_ANSI_V)
        guard let keyDown = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: false) else {
            selection.pasteIssue = .shortcutUnavailable
            return
        }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        closePanel()
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              NSPasteboard.general.changeCount == pasteboardChangeCount else { return }
        keyDown.postToPid(pid)
        keyUp.postToPid(pid)
    }

    private var currentInputClient: IMKTextInput? {
        guard let inputPID, NSWorkspace.shared.frontmostApplication?.processIdentifier == inputPID
        else { return nil }
        return inputClient as? IMKTextInput
    }

    private func resolveInputHost() {
        guard inputClient != nil, let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        inputPID = app.processIdentifier
    }

    private func clearInputTarget() {
        inputTargetUpdate?.cancel()
        inputTargetUpdate = nil
        floatingUpdate?.cancel()
        floatingUpdate = nil
        if showsFloatingButton { floatingPanel.orderOut(nil) }
        if panelSession != nil {
            if historyPanel.isKeyWindow || historyPanel.attachedSheet?.isKeyWindow == true {
                panelSession = nil
            } else {
                closePanel(restoreFloatingButton: false)
            }
        }
        inputController = nil
        inputClient = nil
        inputPID = nil
        inputSession = UUID()
    }

    private func scheduleFloatingUpdate() {
        guard showsFloatingButton, floatingUpdate == nil, !panelIsOpen else { return }
        floatingUpdate = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(85)) }
            catch { return }
            guard let self else { return }
            self.floatingUpdate = nil
            guard self.showsFloatingButton, !self.panelIsOpen,
                  let caret = self.caretRect() else {
                self.floatingPanel.orderOut(nil)
                return
            }
            self.position(self.floatingPanel, by: caret, toRight: true)
            self.floatingPanel.orderFrontRegardless()
        }
    }

    private func caretRect() -> NSRect? {
        guard let client = currentInputClient else { return nil }
        var rect = NSRect.zero
        _ = client.attributes(forCharacterIndex: 0, lineHeightRectangle: &rect)
        guard rect.origin != .zero, rect.height > 0, NSScreen.screens.contains(where: { $0.frame.contains(rect.origin) })
        else { return nil }
        return rect
    }

    private func position(_ panel: NSPanel, by anchor: NSRect, toRight: Bool = false) {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(anchor.origin) }) ?? NSScreen.main
        else { return }
        let visible = screen.visibleFrame
        let size = panel.frame.size
        let padding: CGFloat = 5
        let x = toRight ? anchor.maxX + padding : anchor.minX
        let below = anchor.minY - size.height - padding
        let y = toRight ? anchor.midY - size.height / 2 : below >= visible.minY ? below : anchor.maxY + padding
        panel.setFrameOrigin(NSPoint(
            x: max(visible.minX, min(x, visible.maxX - size.width)),
            y: max(visible.minY, min(y, visible.maxY - size.height))
        ))
    }
}
