import CoreGraphics
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ClipboardHistoryPanel: View {
    private enum Page: Equatable {
        case clips
        case importImage(categoryID: UUID?, replacing: ClipboardHistory.Clip?)
        case move(UUID)
        case clear(categoryID: UUID?, name: String)
        case reorder(ClipboardHistory.OrderTarget)
    }

    private struct ImagePreview: Sendable {
        let thumbnail: CGImage?
        let message: String
        let didChange: Bool
    }

    @State private var snapshot = ClipboardHistory.Snapshot()
    @State private var historyReadTask: Task<Void, Never>?
    @State private var imageImportTask: Task<Void, Never>?
    @State private var imagePreview: ImagePreview?
    @State private var pasteboardHasImage = false
    @State private var didReadHistory = false
    @State private var historyReadFailed = false
    @State private var categoryID: UUID?
    @State private var page: Page = .clips
    @State private var message: String?
    @State private var pendingDeletion: UUID?
    @State private var selectingClip = false
    @ScaledMetric(relativeTo: .subheadline) private var categoryRowHeight = 36.0

    let onSelect: (ClipboardHistory.Clip) async throws -> Void
    let onEditCategory: (UUID?, String) -> Void
    let onEditItem: (ClipboardHistory.Clip?, UUID?) -> Void
    let canImportImage: () -> Bool
    let onHistoryChanged: () -> Void
    let onClose: () -> Void
    let onRead: (UInt64, Bool) -> Void

    var body: some View {
        VStack(spacing: 4) {
            HStack {
                Button {
                    if page == .clips {
                        onClose()
                    } else {
                        returnToClips()
                    }
                } label: {
                    Image(systemName: page == .clips ? "chevron.down" : "chevron.backward")
                        .padding(.leading, 14)
                        .frame(minHeight: 38)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(page == .clips ? "關閉剪貼簿" : "返回剪貼簿")
                Text(imagePreview?.message ?? title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Spacer()
                if page == .clips {
                    Menu {
                        Button("文字", systemImage: "text.alignleft") {
                            pendingDeletion = nil
                            message = nil
                            onEditItem(nil, categoryID)
                        }
                        Button("圖片", systemImage: "photo") {
                            showImageImport()
                        }
                    } label: {
                        Image(systemName: "plus").frame(minWidth: 36, minHeight: 38)
                    }
                    .accessibilityLabel("新增項目")
                    .disabled(!didReadHistory || historyReadFailed || selectingClip)
                    Menu {
                        Button("新增分類", systemImage: "folder.badge.plus") { onEditCategory(nil, "") }
                        if let category = currentCategory {
                            Button("重新命名分類", systemImage: "pencil") { onEditCategory(category.id, category.name) }
                        }
                        Button("調整項目次序", systemImage: "arrow.up.arrow.down") {
                            beginReordering(.clips(categoryID: categoryID))
                        }
                        .disabled(currentClips.count < 2 || selectingClip)
                        Button("調整分類次序", systemImage: "arrow.up.arrow.down") {
                            beginReordering(.categories)
                        }
                        .disabled(snapshot.categories.count < 2 || selectingClip)
                        Button("清除所有剪貼簿", systemImage: "trash", role: .destructive) {
                            pendingDeletion = nil
                            message = nil
                            page = .clear(categoryID: categoryID, name: currentCategory?.name ?? "最近")
                        }
                        .disabled(currentClips.isEmpty || selectingClip)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("管理剪貼簿")
                } else if imagePreview != nil {
                    Button("完成", action: returnToClips)
                        .frame(minHeight: 38)
                        .fixedSize(horizontal: true, vertical: false)
                } else if case .reorder = page {
                    Button("完成") {
                        page = .clips
                        message = nil
                    }
                }
            }
            .padding(.trailing, 14)

            switch page {
            case .clips: clipsPage
            case .importImage(let categoryID, let item):
                if let imagePreview {
                    imagePreviewPage(imagePreview.thumbnail)
                } else {
                    imageImportPage(in: categoryID, replacing: item)
                }
            case .move(let id): movePage(id)
            case .clear(let id, let name): clearPage(categoryID: id, name: name)
            case .reorder(let target): reorderPage(target)
            }
            if let message = message ?? (historyReadFailed ? "目前無法讀取剪貼簿紀錄。" : nil) {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(.background)
        .onAppear(perform: readHistory)
        .onDisappear {
            historyReadTask?.cancel()
            historyReadTask = nil
            cancelImageImport()
            imagePreview = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: .clipboardHistoryDidCapture)) { _ in readHistory() }
    }

    private var title: String {
        switch page {
        case .clips: "剪貼簿"
        case .importImage(_, let item): item == nil ? "新增圖片" : "替換圖片"
        case .move: "移至分類"
        case .clear: "清除所有剪貼簿"
        case .reorder(.categories): "調整分類次序"
        case .reorder(.clips): "調整項目次序"
        }
    }

    private var currentCategory: ClipboardHistory.Category? {
        snapshot.categories.first { $0.id == categoryID }
    }

    private var currentClips: [ClipboardHistory.Clip] {
        snapshot.orderedClips(in: categoryID)
    }

    private func imagePreviewPage(_ thumbnail: CGImage?) -> some View {
        Group {
            if let thumbnail {
                GeometryReader { available in
                    Image(thumbnail, scale: 1, label: Text("剛貼上的圖片"))
                        .resizable()
                        .scaledToFit()
                        .frame(width: available.size.width, height: available.size.height)
                }
            } else {
                Text("無法顯示圖片預覽")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding([.horizontal, .bottom], 4)
    }

    private func imageImportPage(in categoryID: UUID?, replacing item: ClipboardHistory.Clip?) -> some View {
        VStack(spacing: 8) {
            if imageImportTask != nil {
                ProgressView("正在儲存圖片…")
            } else {
                let instruction = item == nil ? "點「貼上」加入已複製的圖片。" : "點「貼上」以已複製的圖片替換此項目。"
                Text(pasteboardHasImage ? instruction : "剪貼簿沒有圖片。請先複製圖片。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                PasteButton(supportedContentTypes: [.image]) { providers in
                    importImage(from: providers, in: categoryID, replacing: item)
                }
                .accessibilityHint(item == nil ? "將已複製的圖片加入剪貼簿紀錄" : "以已複製的圖片替換此項目")
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { pasteboardHasImage = UIPasteboard.general.hasImages }
        .onReceive(NotificationCenter.default.publisher(for: UIPasteboard.changedNotification)) { _ in
            pasteboardHasImage = UIPasteboard.general.hasImages
        }
    }

    private func showImageImport(replacing item: ClipboardHistory.Clip? = nil) {
        pendingDeletion = nil
        message = nil
        imagePreview = nil
        page = .importImage(categoryID: categoryID, replacing: item)
    }

    private func importImage(from providers: [NSItemProvider], in categoryID: UUID?, replacing item: ClipboardHistory.Clip?) {
        guard imageImportTask == nil, imagePreview == nil,
              page == .importImage(categoryID: categoryID, replacing: item), canImportImage() else { return }
        message = nil
        imageImportTask = Task { @MainActor in
            defer { if !Task.isCancelled { imageImportTask = nil } }
            do {
                let data = try await imageData(from: providers)
                try Task.checkCancellation()
                guard canImportImage() else { return }
                let saved = await KeyboardClipboardStorage.perform {
                    Result {
                        let didChange: Bool
                        let status: String
                        do {
                            let id = try ClipboardHistory.saveItem(.image(data), replacing: item, in: categoryID)
                            didChange = id != item?.id
                            status = didChange ? (item == nil ? "已加入圖片。" : "已替換圖片。") : "這張圖片已儲存。"
                        } catch ClipboardHistory.StoreError.duplicateClip {
                            didChange = false
                            status = item == nil ? "這張圖片已儲存。" : "這張圖片已儲存，原有項目已保留。"
                        }
                        return ImagePreview(
                            thumbnail: ClipboardHistory.thumbnail(from: data, maxPixelSize: 768),
                            message: status,
                            didChange: didChange
                        )
                    }
                }
                if case .success(let preview) = saved, preview.didChange { onHistoryChanged() }
                try Task.checkCancellation()
                guard canImportImage() else { return }
                imagePreview = try saved.get()
                readHistory()
            } catch is CancellationError {
                return
            } catch ClipboardHistory.StoreError.clipChanged {
                message = "項目或分類已變更，請返回剪貼簿再試。"
            } catch ClipboardHistory.StoreError.invalidClipImage {
                message = "無法讀取圖片，請重新複製圖片。"
            } catch {
                message = "無法儲存圖片，請再試一次。"
            }
        }
    }

    private func imageData(from providers: [NSItemProvider]) async throws -> Data {
        for provider in providers {
            for identifier in provider.registeredTypeIdentifiers where UTType(identifier)?.conforms(to: .image) == true {
                try Task.checkCancellation()
                let data: Data? = await withCheckedContinuation { continuation in
                    _ = provider.loadDataRepresentation(forTypeIdentifier: identifier) { data, _ in
                        continuation.resume(returning: data)
                    }
                }
                try Task.checkCancellation()
                if let data, !data.isEmpty { return data }
            }
        }
        throw ClipboardHistory.StoreError.invalidClipImage
    }

    private func cancelImageImport() {
        imageImportTask?.cancel()
        imageImportTask = nil
    }

    private func returnToClips() {
        cancelImageImport()
        imagePreview = nil
        page = .clips
        message = nil
    }

    private var clipsPage: some View {
        VStack(spacing: 2) {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    categoryButton("最近", id: nil)
                    ForEach(snapshot.orderedCategories) { category in
                        categoryButton(category.name, id: category.id)
                    }
                }
                .padding(.horizontal, 10)
            }
            .scrollIndicators(.hidden)
            .scrollEdgeEffectHidden(true, for: .all)
            .frame(height: categoryRowHeight)
            .background(.background)

            let clips = currentClips
            if !didReadHistory {
                ProgressView("讀取剪貼簿紀錄")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if clips.isEmpty {
                if !historyReadFailed {
                    Text("沒有已儲存的項目")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                List(clips) { clip in
                    clipRow(clip)
                        .buttonStyle(.borderless)
                        .listRowInsets(EdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 10))
                        .listRowBackground(Color.clear)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if pendingDeletion == nil, !selectingClip {
                                Button(role: .destructive) {
                                    delete(clip.id)
                                } label: {
                                    Label("刪除", systemImage: "trash")
                                        .labelStyle(.iconOnly)
                                }
                                .accessibilityLabel("刪除")
                            }
                        }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .scrollEdgeEffectHidden(true, for: .all)
                .frame(maxHeight: .infinity)
                .clipped()
            }
        }
    }

    private func beginReordering(_ target: ClipboardHistory.OrderTarget) {
        pendingDeletion = nil
        message = nil
        page = .reorder(target)
    }

    private func reorderPage(_ target: ClipboardHistory.OrderTarget) -> some View {
        List {
            switch target {
            case .categories:
                let categories = snapshot.orderedCategories
                ForEach(categories) { category in
                    Text(category.name)
                }
                .onMove { offsets, destination in
                    reorder(categories.map(\.id), from: offsets, to: destination, in: target)
                }
            case .clips(let categoryID):
                let clips = snapshot.orderedClips(in: categoryID)
                ForEach(clips) { clip in
                    clipLabel(clip)
                }
                .onMove { offsets, destination in
                    reorder(clips.map(\.id), from: offsets, to: destination, in: target)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollEdgeEffectHidden(true, for: .all)
        .environment(\.editMode, .constant(.active))
    }

    private func reorder(
        _ originalIDs: [UUID], from offsets: IndexSet, to destination: Int, in target: ClipboardHistory.OrderTarget
    ) {
        var ids = originalIDs
        ids.move(fromOffsets: offsets, toOffset: destination)
        guard ids != originalIDs else { return }
        if perform({ try ClipboardHistory.reorder(ids, from: originalIDs, in: target) }) {
            onHistoryChanged()
        }
    }

    private func categoryButton(_ name: String, id: UUID?) -> some View {
        Button {
            categoryID = id
            pendingDeletion = nil
            message = nil
        } label: {
            Text(name)
                .font(.subheadline)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.vertical, 5)
                .padding(.horizontal, 10)
                .background {
                    if categoryID == id {
                        Capsule().fill(.tint.opacity(0.17))
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(categoryID == id ? .isSelected : [])
    }

    private func clipRow(_ clip: ClipboardHistory.Clip) -> some View {
        HStack(spacing: 6) {
            if pendingDeletion == clip.id {
                Text("刪除此項目？")
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                Spacer()
                Button("取消") { pendingDeletion = nil }
                Button("刪除", role: .destructive) {
                    delete(clip.id)
                }
            } else {
                Button {
                    guard !selectingClip else { return }
                    selectingClip = true
                    message = nil
                    Task { @MainActor in
                        defer { selectingClip = false }
                        do { try await onSelect(clip) }
                        catch {
                            message = clip.kind == .image ? "無法確認圖片已複製。" : "無法貼上這個項目。"
                        }
                    }
                } label: {
                    clipLabel(clip)
                }
                .buttonStyle(.plain)
                .accessibilityHint(clip.kind == .image ? "複製到系統剪貼簿" : "貼到目前的輸入欄")

                Menu {
                    Button("編輯", systemImage: "pencil") {
                        if clip.kind == .image {
                            showImageImport(replacing: clip)
                        } else {
                            message = nil
                            onEditItem(clip, clip.categoryID)
                        }
                    }
                    Button("移至分類", systemImage: "folder") {
                        page = .move(clip.id)
                        message = nil
                    }
                    Button("刪除", systemImage: "trash", role: .destructive) { pendingDeletion = clip.id }
                } label: {
                    Image(systemName: "ellipsis")
                        .frame(width: 44, height: 42)
                        .contentShape(Rectangle())
                }
                .disabled(selectingClip)
                .accessibilityLabel("管理項目")
            }
        }
        .frame(minHeight: 44)
    }

    private func clipLabel(_ clip: ClipboardHistory.Clip) -> some View {
        HStack {
            if clip.kind == .image, let thumbnail = ClipboardHistory.thumbnail(for: clip) {
                Image(uiImage: thumbnail)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 42, height: 36)
            } else {
                Image(systemName: clip.kind == .url ? "link" : clip.kind == .image ? "photo" : "text.alignleft")
                    .foregroundStyle(.secondary)
            }
            Text(clip.text ?? "複製圖片")
                .font(.subheadline)
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func movePage(_ id: UUID) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                if categoryID != nil {
                    Button("移回最近") { move(id, to: nil) }
                }
                ForEach(snapshot.orderedCategories) { category in
                    Button(category.name) { move(id, to: category.id) }
                        .disabled(categoryID == category.id)
                }
                if snapshot.categories.isEmpty {
                    Text("請先新增分類。")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
        }
        .scrollEdgeEffectHidden(true, for: .all)
    }

    private func clearPage(categoryID: UUID?, name: String) -> some View {
        VStack(spacing: 12) {
            Text("確定清除「\(name)」中的所有項目？")
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
            HStack(spacing: 20) {
                Button("取消") {
                    message = nil
                    page = .clips
                }
                Button("清除", role: .destructive) {
                    if perform({ try ClipboardHistory.deleteClips(in: categoryID) }) {
                        page = .clips
                onHistoryChanged()
                    }
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func move(_ id: UUID, to destination: UUID?) {
        if perform({ try ClipboardHistory.moveClip(id, to: destination) }) {
            categoryID = destination
            page = .clips
        }
    }

    private func delete(_ id: UUID) {
        if perform({ try ClipboardHistory.deleteClip(id) }) {
            pendingDeletion = nil
            onHistoryChanged()
        }
    }

    private func readHistory() {
        historyReadTask?.cancel()
        historyReadTask = Task { @MainActor in
            guard !Task.isCancelled else { return }
            let start = DispatchTime.now()
            let latest = await KeyboardClipboardStorage.perform { try? ClipboardHistory.snapshot() }
            guard !Task.isCancelled else { return }
            historyReadTask = nil
            applyHistory(latest)
            let elapsedMs = (DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000
            onRead(elapsedMs, latest != nil)
        }
    }

    private func reloadAfterEdit() {
        historyReadTask?.cancel()
        historyReadTask = nil
        applyHistory(try? ClipboardHistory.snapshot())
    }

    private func applyHistory(_ latest: ClipboardHistory.Snapshot?) {
        if let latest { snapshot = latest }
        didReadHistory = true
        historyReadFailed = latest == nil
    }

    @discardableResult
    private func perform(_ change: () throws -> Void) -> Bool {
        do {
            try change()
            message = nil
            reloadAfterEdit()
            return true
        } catch ClipboardHistory.StoreError.clipboardOrderChanged {
            reloadAfterEdit()
            message = "剪貼簿已更新，請重新拖曳。"
            return false
        } catch {
            message = "無法儲存變更，請再試一次。"
        }
        return false
    }
}

extension Notification.Name {
    static let clipboardHistoryDidCapture = Notification.Name("clipboardHistoryDidCapture")
}
