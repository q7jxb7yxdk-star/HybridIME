import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@Observable
final class MacClipboardPanelSelection {
    struct ClearTarget {
        let categoryID: UUID?
        let name: String
    }

    enum PasteIssue {
        case permissionRequired
        case targetUnavailable
        case clipboardChanged
        case shortcutUnavailable
    }

    let history: MacClipboardHistory
    var categoryID: UUID?
    var selectedID: UUID?
    var pendingClear: ClearTarget?
    var isAddingCategory = false
    var renamingCategoryID: UUID?
    var orderTarget: ClipboardHistory.OrderTarget?
    var isEditingItem = false
    var pasteIssue: PasteIssue?

    init(history: MacClipboardHistory) {
        self.history = history
    }

    var visibleClips: [MacClipboardHistory.Clip] {
        history.clips(in: categoryID)
    }

    var isEditingCategory: Bool { isAddingCategory || renamingCategoryID != nil }

    var selectedClip: MacClipboardHistory.Clip? {
        guard pendingClear == nil, !isEditingCategory, orderTarget == nil, !isEditingItem else { return nil }
        return visibleClips.first { $0.id == selectedID }
    }

    func move(by offset: Int) {
        guard pendingClear == nil, !isEditingCategory, orderTarget == nil, !isEditingItem else { return }
        let clips = visibleClips
        guard !clips.isEmpty else {
            selectedID = nil
            return
        }
        guard let index = clips.firstIndex(where: { $0.id == selectedID }) else {
            selectedID = offset < 0 ? clips.last?.id : clips.first?.id
            return
        }
        selectedID = clips[min(max(index + offset, 0), clips.count - 1)].id
    }
}

struct MacClipboardPanelView: View {
    let history: MacClipboardHistory
    let selection: MacClipboardPanelSelection
    let tooltips: MacClipboardTooltips
    let onChoose: (MacClipboardHistory.Clip) -> Void
    let onClose: () -> Void
    let onEditFocus: () -> Void
    let onHistoryChanged: () -> Void

    @State private var categoryName = ""
    @State private var errorMessage: String?
    @State private var editingItem: MacClipboardHistory.Clip?
    @State private var itemDraft = MacClipboardItemDraft()
    @State private var usesImage = false
    @State private var itemImage: Data?
    @State private var imageName: String?
    @State private var showsImagePicker = false
    @FocusState private var renameFieldFocused: Bool

    private var hasCategoryName: Bool {
        !categoryName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var categoryNameForSelection: String {
        history.categories.first { $0.id == selection.categoryID }?.name ?? "最近"
    }

    private var title: String {
        if selection.isEditingItem { return editingItem == nil ? "新增項目" : "編輯項目" }
        return switch selection.orderTarget {
        case .categories: "調整分類次序"
        case .clips: "調整項目次序"
        case nil: "剪貼簿"
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                if selection.orderTarget != nil {
                    Button("完成") {
                        selection.orderTarget = nil
                        errorMessage = nil
                    }
                    .clipboardTooltip("完成調整次序", using: tooltips)
                } else if selection.pendingClear == nil, !selection.isEditingCategory, !selection.isEditingItem {
                    Button { beginItemEditing() } label: {
                        Image(systemName: "plus")
                            .foregroundStyle(Color.primary)
                    }
                    .buttonStyle(.borderless)
                    .clipboardTooltip("新增項目", using: tooltips)
                    .accessibilityLabel("新增項目")
                    Button {
                        errorMessage = nil
                        if history.captureCurrent() {
                            selection.categoryID = nil
                            selection.selectedID = nil
                        }
                    } label: {
                        Image(systemName: "plus.square.on.square")
                            .foregroundStyle(history.canCaptureCurrent ? Color.primary : Color.secondary)
                    }
                    .buttonStyle(.borderless)
                    .disabled(!history.canCaptureCurrent)
                    .clipboardTooltip(
                        history.canCaptureCurrent ? "儲存目前剪貼簿" : "目前剪貼簿沒有可儲存的內容",
                        using: tooltips
                    )
                    .accessibilityLabel("儲存目前剪貼簿")
                    Menu {
                        Button("新增分類") { addCategory() }
                            .help("新增分類")
                        if let id = selection.categoryID {
                            Button("重新命名分類") { renameCategory(id) }
                                .help("重新命名目前分類")
                        }
                        Button("調整項目次序") {
                            beginReordering(.clips(categoryID: selection.categoryID))
                        }
                        .disabled(selection.visibleClips.count < 2)
                        .help("調整目前分頁的項目次序")
                        Button("調整分類次序") {
                            beginReordering(.categories)
                        }
                        .disabled(history.categories.count < 2)
                        .help("調整分類次序")
                        Divider()
                        Button("清除目前分頁", role: .destructive) {
                            errorMessage = nil
                            selection.pendingClear = .init(categoryID: selection.categoryID, name: categoryNameForSelection)
                        }
                        .disabled(selection.visibleClips.isEmpty)
                        .help("清除目前分頁的所有項目")
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .clipboardTooltip("管理剪貼簿", using: tooltips)
                    .accessibilityLabel("管理剪貼簿")
                }
                Button(action: onClose) { Image(systemName: "xmark") }
                    .clipboardTooltip("關閉", using: tooltips)
                    .accessibilityLabel("關閉剪貼簿")
            }

            if selection.isEditingItem {
                itemEditor
            } else if selection.isEditingCategory {
                categoryForm(for: selection.renamingCategoryID)
            } else if let target = selection.pendingClear {
                clearConfirmation(for: target)
            } else if let target = selection.orderTarget {
                reorderList(target)
            } else {
                historyList
            }
            if let issue = selection.pasteIssue {
                pasteFeedback(issue)
            } else if let message = errorMessage ?? history.status ?? history.cloudStatus {
                Text(message).font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding([.horizontal, .bottom], 12)
        .padding(.top, 8)
        .frame(minWidth: 320, idealWidth: 350, minHeight: 280, idealHeight: 330)
        .background(.background)
        .ignoresSafeArea(.container, edges: .top)
        .fileImporter(isPresented: $showsImagePicker, allowedContentTypes: [.image], onCompletion: loadItemImage)
    }

    private var pastePermissionMessage: String {
        if #available(macOS 27.3, *) {
            return "已複製，可返回原本的 App 按 ⌘V 貼上。如要直接貼上，請在「系統與 App 保護覆寫」中為 HybridIME 選擇「略過系統保護」。"
        }
        return "已複製，可返回原本的 App 按 ⌘V 貼上。如要直接貼上，請在「私隱與保安」→「輔助使用」加入並允許 HybridIME。"
    }

    private func pasteFeedback(_ issue: MacClipboardPanelSelection.PasteIssue) -> some View {
        let message: String
        switch issue {
        case .permissionRequired:
            message = pastePermissionMessage
        case .targetUnavailable:
            message = "已複製，請在要貼上的 App 按 ⌘V。"
        case .clipboardChanged:
            message = "剪貼簿已更新，請重新選擇項目。"
        case .shortcutUnavailable:
            message = "無法傳送貼上指令。已複製，可按 ⌘V 貼上。"
        }

        return VStack(alignment: .leading, spacing: 4) {
            Text(message)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if case .permissionRequired = issue {
                Button("開啟系統設定", action: openPasteSettings)
                    .clipboardTooltip("開啟系統設定，管理直接貼上所需的權限", using: tooltips)
            }
        }
        .font(.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func openPasteSettings() {
        let settingsPage: String
        if #available(macOS 27.3, *) {
            settingsPage = "x-apple.systempreferences:com.apple.preference.security"
        } else {
            settingsPage = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        }
        if let url = URL(string: settingsPage), NSWorkspace.shared.open(url) { return }
        if let settings = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.systempreferences") {
            NSWorkspace.shared.open(settings)
        }
    }

    private func beginReordering(_ target: ClipboardHistory.OrderTarget) {
        errorMessage = nil
        selection.orderTarget = target
        onEditFocus()
    }

    private func reorderList(_ target: ClipboardHistory.OrderTarget) -> some View {
        List {
            switch target {
            case .categories:
                let categories = history.categories
                ForEach(categories) { category in
                    reorderRow { Text(category.name) }
                }
                .onMove { offsets, destination in
                    reorder(categories.map(\.id), from: offsets, to: destination, in: target)
                }
            case .clips(let categoryID):
                let clips = history.clips(in: categoryID)
                ForEach(clips) { clip in
                    reorderRow { clipLabel(clip) }
                }
                .onMove { offsets, destination in
                    reorder(clips.map(\.id), from: offsets, to: destination, in: target)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    private func reorderRow<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack {
            content()
            Spacer(minLength: 0)
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .frame(minHeight: 28)
        .contentShape(Rectangle())
    }

    private func reorder(
        _ originalIDs: [UUID], from offsets: IndexSet, to destination: Int, in target: ClipboardHistory.OrderTarget
    ) {
        var ids = originalIDs
        ids.move(fromOffsets: offsets, toOffset: destination)
        guard ids != originalIDs else { return }
        perform { try history.reorder(ids, from: originalIDs, in: target) }
    }

    private var historyList: some View {
        VStack(spacing: 8) {
            ScrollView(.horizontal) {
                HStack(spacing: 5) {
                    categoryButton("最近", id: nil)
                    ForEach(history.categories) { category in
                        categoryButton(category.name, id: category.id)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .fixedSize(horizontal: false, vertical: true)

            if selection.visibleClips.isEmpty {
                Text("沒有已儲存的項目")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    List(selection.visibleClips) { clip in
                        clipRow(clip)
                            .id(clip.id)
                            .listRowBackground(selection.selectedID == clip.id ? Color.accentColor.opacity(0.17) : Color.clear)
                            .accessibilityAddTraits(selection.selectedID == clip.id ? .isSelected : [])
                            .contextMenu {
                                Button("編輯") { beginItemEditing(clip) }
                                    .help("編輯此項目")
                                Menu("移至分類") {
                                    Button("最近") { move(clip, to: nil) }
                                        .disabled(clip.categoryID == nil)
                                        .help("將此項目移回「最近」")
                                    ForEach(history.categories) { category in
                                        Button(category.name) { move(clip, to: category.id) }
                                            .disabled(clip.categoryID == category.id)
                                            .help("將此項目移至「\(category.name)」")
                                    }
                                }
                                .help("將此項目移至其他分類")
                                Button("刪除", role: .destructive) {
                                    delete(clip)
                                }
                                .help("刪除此項目")
                            }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .onChange(of: selection.selectedID) { _, id in
                        if let id { proxy.scrollTo(id) }
                    }
                }
            }
        }
    }

    private func clearConfirmation(for target: MacClipboardPanelSelection.ClearTarget) -> some View {
        VStack(spacing: 12) {
            Text("確定清除「\(target.name)」中的所有項目？")
                .multilineTextAlignment(.center)
                .font(.headline)
            HStack(spacing: 12) {
                Button("取消") {
                    selection.pendingClear = nil
                    errorMessage = nil
                }
                .clipboardTooltip("取消清除項目", using: tooltips)
                Button("清除", role: .destructive) {
                    if perform({ try history.deleteClips(in: target.categoryID) }) {
                        selection.pendingClear = nil
                        selection.selectedID = nil
                    }
                }
                .buttonStyle(.bordered)
                .clipboardTooltip("清除「\(target.name)」中的所有項目", using: tooltips)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func categoryButton(_ name: String, id: UUID?) -> some View {
        Button {
            selection.categoryID = id
            selection.selectedID = nil
        } label: {
            Text(name)
                .lineLimit(1)
                .padding(.vertical, 4)
                .padding(.horizontal, 9)
                .background {
                    if selection.categoryID == id {
                        Capsule().fill(.tint.opacity(0.17))
                    }
                }
        }
        .buttonStyle(.plain)
        .clipboardTooltip("顯示「\(name)」的項目", using: tooltips)
        .accessibilityAddTraits(selection.categoryID == id ? .isSelected : [])
    }

    private func clipRow(_ clip: MacClipboardHistory.Clip) -> some View {
        HStack(spacing: 4) {
            clipLabel(clip)
                .accessibilityHidden(true)
                .overlay {
                    MacClipboardRowButton(label: clip.text ?? "貼上圖片") {
                        selection.selectedID = clip.id
                        onChoose(clip)
                    }
                }
                .clipboardTooltip(clip.kind == .image ? "點按貼上圖片" : "插入文字", using: tooltips)

            MacClipboardRowButton(imageName: "trash", label: "刪除") {
                delete(clip)
            }
            .frame(width: 32, height: 38)
            .clipboardTooltip("刪除此項目", using: tooltips)
            .layoutPriority(1)
        }
    }

    private func clipLabel(_ clip: MacClipboardHistory.Clip) -> some View {
        HStack(spacing: 8) {
            if clip.kind == .image, let thumbnail = history.thumbnail(for: clip) {
                Image(nsImage: thumbnail).resizable().scaledToFit()
                    .frame(width: 42, height: 34)
            } else {
                Image(systemName: clip.kind == .url ? "link" : clip.kind == .image ? "photo" : "text.alignleft")
                    .foregroundStyle(.secondary)
                    .frame(width: 42)
            }
            Text(clip.text ?? "複製圖片")
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var itemEditor: some View {
        VStack(spacing: 10) {
            if editingItem == nil {
                Picker("項目類型", selection: $usesImage) {
                    Text("文字").tag(false)
                    Text("圖片").tag(true)
                }
                .pickerStyle(.segmented)
                .overlay {
                    HStack(spacing: 0) {
                        Color.clear.clipboardTooltip("輸入文字", using: tooltips)
                        Color.clear.clipboardTooltip("選擇圖片", using: tooltips)
                    }
                    .allowsHitTesting(false)
                }
            }
            if usesImage {
                Spacer()
                if let imageName {
                    Text(imageName).lineLimit(1)
                } else if let editingItem, let thumbnail = history.thumbnail(for: editingItem) {
                    Image(nsImage: thumbnail).resizable().scaledToFit().frame(height: 64)
                }
                Button(editingItem == nil ? "選擇圖片" : "替換圖片") { showsImagePicker = true }
                    .clipboardTooltip(editingItem == nil ? "選擇要新增的圖片" : "選擇要替換的圖片", using: tooltips)
                Spacer()
            } else {
                MacClipboardItemTextEditor(draft: itemDraft)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(4)
                    .border(.quaternary)
                    .task {
                        onEditFocus()
                        if let editor = itemDraft.editor {
                            editor.window?.makeFirstResponder(editor)
                        }
                    }
            }
            HStack {
                Button("取消") { finishItemEditing() }
                    .clipboardTooltip(editingItem == nil ? "取消新增項目" : "取消編輯項目", using: tooltips)
                Button("儲存") { saveItem() }
                    .disabled(!canSaveItem)
                    .clipboardTooltip(editingItem == nil ? "儲存新項目" : "儲存項目變更", using: tooltips)
            }
        }
        .padding(.horizontal, 8)
    }

    private var canSaveItem: Bool {
        let content: ClipboardHistory.ItemContent = usesImage ? .image(itemImage ?? Data()) : .text(itemDraft.text)
        return content.canSave
    }

    private func beginItemEditing(_ item: MacClipboardHistory.Clip? = nil) {
        editingItem = item
        itemDraft.text = item?.text ?? ""
        usesImage = item?.kind == .image
        itemImage = nil
        imageName = nil
        errorMessage = nil
        selection.pasteIssue = nil
        selection.isEditingItem = true
        onEditFocus()
    }

    private func finishItemEditing() {
        selection.isEditingItem = false
        editingItem = nil
        itemImage = nil
        imageName = nil
        itemDraft.editor = nil
        itemDraft.text = ""
        errorMessage = nil
    }

    private func loadItemImage(_ result: Result<URL, Error>) {
        guard selection.isEditingItem else { return }
        do {
            let url = try result.get()
            let hasAccess = url.startAccessingSecurityScopedResource()
            defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
            itemImage = try Data(contentsOf: url)
            imageName = url.lastPathComponent
            errorMessage = nil
        } catch {
            errorMessage = "無法讀取圖片，請重新選擇。"
        }
    }

    private func saveItem() {
        let content: ClipboardHistory.ItemContent = usesImage ? .image(itemImage ?? Data()) : .text(itemDraft.textForSaving())
        let saved = perform {
            selection.selectedID = try history.saveItem(content, replacing: editingItem, in: selection.categoryID)
        }
        if saved { finishItemEditing() }
    }

    private func addCategory() {
        errorMessage = nil
        categoryName = ""
        selection.isAddingCategory = true
    }

    private func renameCategory(_ id: UUID) {
        guard let category = history.categories.first(where: { $0.id == id }) else { return }
        errorMessage = nil
        categoryName = category.name
        selection.renamingCategoryID = id
    }

    private func categoryForm(for id: UUID?) -> some View {
        VStack(spacing: 12) {
            Text(id == nil ? "新增分類" : "重新命名分類").font(.headline)
            TextField("分類名稱", text: $categoryName)
                .textFieldStyle(.roundedBorder)
                .focused($renameFieldFocused)
                .onSubmit { saveCategoryName(for: id) }
            HStack(spacing: 12) {
                Button("取消") {
                    errorMessage = nil
                    finishCategoryEditing()
                }
                .clipboardTooltip(id == nil ? "取消新增分類" : "取消重新命名分類", using: tooltips)
                Button("儲存") { saveCategoryName(for: id) }
                    .disabled(!hasCategoryName)
                    .clipboardTooltip(id == nil ? "儲存新分類" : "儲存分類名稱", using: tooltips)
            }
            .buttonStyle(.bordered)
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            onEditFocus()
            renameFieldFocused = true
        }
    }

    private func saveCategoryName(for id: UUID?) {
        guard hasCategoryName else { return }
        if perform({ try history.saveCategory(id: id, name: categoryName) }) {
            finishCategoryEditing()
        }
    }

    private func finishCategoryEditing() {
        selection.isAddingCategory = false
        selection.renamingCategoryID = nil
    }

    private func move(_ clip: MacClipboardHistory.Clip, to categoryID: UUID?) {
        perform { try history.moveClip(clip.id, to: categoryID) }
        selection.selectedID = nil
    }

    private func delete(_ clip: MacClipboardHistory.Clip) {
        perform { try history.deleteClip(clip.id) }
        if selection.selectedID == clip.id { selection.selectedID = nil }
    }

    @discardableResult
    private func perform(_ operation: () throws -> Void) -> Bool {
        do {
            try operation()
            errorMessage = nil
            onHistoryChanged()
            return true
        } catch MacClipboardHistory.StoreError.duplicateCategoryName {
            errorMessage = "已有同名分類，請使用另一個名稱。"
            return false
        } catch MacClipboardHistory.StoreError.clipboardOrderChanged {
            history.refresh()
            errorMessage = "剪貼簿已更新，請重新拖曳。"
            return false
        } catch MacClipboardHistory.StoreError.duplicateClip {
            errorMessage = "這項內容已儲存。"
            return false
        } catch MacClipboardHistory.StoreError.clipChanged {
            errorMessage = "項目或分類已變更，請返回清單再試。"
            return false
        } catch MacClipboardHistory.StoreError.invalidClipImage {
            errorMessage = "無法使用這張圖片，請重新選擇。"
            return false
        } catch {
            errorMessage = "無法儲存變更，請再試一次。"
            return false
        }
    }
}

@MainActor
@Observable
private final class MacClipboardItemDraft: NSObject, NSTextViewDelegate {
    var text = ""
    @ObservationIgnored weak var editor: NSTextView?

    func textDidChange(_ notification: Notification) {
        guard let editor, notification.object as? NSTextView === editor else { return }
        text = editor.string
    }

    func textForSaving() -> String {
        guard let editor else { return text }
        if editor.hasMarkedText() { editor.unmarkText() }
        text = editor.string
        return text
    }
}

private struct MacClipboardItemTextEditor: NSViewRepresentable {
    let draft: MacClipboardItemDraft

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        let editor = scrollView.documentView as! NSTextView
        editor.isRichText = false
        editor.font = .systemFont(ofSize: NSFont.systemFontSize)
        editor.string = draft.text
        editor.setAccessibilityLabel("文字")
        draft.editor = editor
        editor.delegate = draft
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {}
}

final class MacClipboardTooltipAnchor: NSView {
    var text = ""
    var controlBounds = NSRect.zero

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func hitBounds(in window: NSWindow) -> NSRect? {
        guard self.window === window, !isHiddenOrHasHiddenAncestor else { return nil }
        let hitBounds = controlBounds.intersection(bounds).intersection(visibleRect)
        guard !hitBounds.isEmpty else { return nil }
        return convert(hitBounds, to: nil)
    }
}

private struct MacClipboardTooltipRegion: NSViewRepresentable {
    let text: String
    let controlBounds: CGRect
    let tooltips: MacClipboardTooltips

    func makeNSView(context: Context) -> MacClipboardTooltipAnchor {
        let anchor = MacClipboardTooltipAnchor()
        tooltips.register(anchor)
        return anchor
    }

    func updateNSView(_ anchor: MacClipboardTooltipAnchor, context: Context) {
        anchor.text = text
        anchor.controlBounds = controlBounds
    }
}

private extension View {
    func clipboardTooltip(_ text: String, using tooltips: MacClipboardTooltips) -> some View {
        background {
            GeometryReader { geometry in
                let bounds = CGRect(origin: .zero, size: geometry.size)
                let visibleBounds = geometry.bounds(of: .scrollView).map { bounds.intersection($0) } ?? bounds
                MacClipboardTooltipRegion(text: text, controlBounds: visibleBounds, tooltips: tooltips)
                    .frame(width: bounds.width, height: bounds.height)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

private struct MacClipboardRowButton: NSViewRepresentable {
    var imageName: String?
    let label: String
    let onClick: () -> Void

    func makeNSView(context: Context) -> ActionButton {
        let button = ActionButton(frame: .zero)
        if let imageName {
            button.image = NSImage(systemSymbolName: imageName, accessibilityDescription: label)
            button.imagePosition = .imageOnly
        } else {
            button.isTransparent = true
        }
        button.isBordered = false
        button.target = button
        button.action = #selector(ActionButton.runAction)
        button.sendAction(on: .leftMouseUp)
        return button
    }

    func updateNSView(_ button: ActionButton, context: Context) {
        button.setAccessibilityLabel(label)
        button.onClick = onClick
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ActionButton, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height else { return nil }
        return CGSize(width: width, height: height)
    }

    final class ActionButton: NSButton {
        var onClick: (() -> Void)?

        override var needsPanelToBecomeKey: Bool { false }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        @objc func runAction() {
            onClick?()
        }
    }
}
