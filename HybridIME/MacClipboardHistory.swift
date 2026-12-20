import AppKit
import Foundation
import ImageIO
import Observation
import UniformTypeIdentifiers

@MainActor
@Observable
final class MacClipboardHistory {
    typealias Clip = ClipboardHistory.Clip
    typealias Category = ClipboardHistory.Category
    typealias StoreError = ClipboardHistory.StoreError

    static let shared = MacClipboardHistory()

    private var snapshot = ClipboardHistory.Snapshot()
    var categories: [Category] { snapshot.orderedCategories }
    private(set) var automaticallySaves = false
    private(set) var canCaptureCurrent = false
    private(set) var status: String?
    var cloudStatus: String?

    @ObservationIgnored var onCapture: (() -> Void)?

    @ObservationIgnored private var monitoringTask: Task<Void, Never>?
    @ObservationIgnored private var captureAvailabilityTask: Task<Void, Never>?
    @ObservationIgnored private var observedChangeCount = NSPasteboard.general.changeCount

    private init() {
        refresh()
        if automaticallySaves { startMonitoring() }
    }

    func refresh() {
        do {
            snapshot = try ClipboardHistory.snapshot()
            automaticallySaves = snapshot.automaticallySaves
        } catch {
            status = "無法讀取剪貼簿紀錄。"
        }
    }

    func setAutomaticallySaves(_ enabled: Bool) {
        do {
            try ClipboardHistory.setAutomaticallySaves(enabled)
            refresh()
            observedChangeCount = NSPasteboard.general.changeCount
            if enabled {
                startMonitoring()
            } else {
                monitoringTask?.cancel()
                monitoringTask = nil
            }
            status = nil
        } catch {
            status = "無法儲存剪貼簿設定。"
        }
    }

    func captureCurrent() -> Bool {
        capture(force: true)
    }

    func setCaptureAvailabilityMonitoring(_ enabled: Bool) {
        captureAvailabilityTask?.cancel()
        captureAvailabilityTask = nil
        guard enabled else { return }
        refreshCaptureAvailability()
        captureAvailabilityTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) }
                catch { return }
                guard !Task.isCancelled, let self else { return }
                self.refreshCaptureAvailability()
            }
        }
    }

    private func refreshCaptureAvailability() {
        let pasteboard = NSPasteboard.general
        guard pasteboard.accessBehavior != .alwaysDeny, let types = pasteboard.types,
              ClipboardHistory.shouldCapture(types.map(\.rawValue)) else {
            if canCaptureCurrent { canCaptureCurrent = false }
            return
        }
        let available = types.contains { type in
            type == .string || type == .URL || UTType(type.rawValue)?.conforms(to: .image) == true
        }
        if canCaptureCurrent != available { canCaptureCurrent = available }
    }

    func saveCategory(id: UUID?, name: String) throws {
        try ClipboardHistory.saveCategory(id: id, name: name)
        refresh()
    }

    func moveClip(_ id: UUID, to categoryID: UUID?) throws {
        try ClipboardHistory.moveClip(id, to: categoryID)
        refresh()
    }

    func saveItem(_ content: ClipboardHistory.ItemContent, replacing item: Clip?, in categoryID: UUID?) throws -> UUID {
        let id = try ClipboardHistory.saveItem(
            content, replacing: item, in: categoryID, preservingMatchingRecentText: true
        )
        status = nil
        refresh()
        return id
    }

    func clips(in categoryID: UUID?) -> [Clip] {
        snapshot.orderedClips(in: categoryID)
    }

    func reorder(_ ids: [UUID], from originalIDs: [UUID], in target: ClipboardHistory.OrderTarget) throws {
        try ClipboardHistory.reorder(ids, from: originalIDs, in: target)
        refresh()
    }

    func deleteClip(_ id: UUID) throws {
        try ClipboardHistory.deleteClip(id)
        refresh()
    }

    func deleteClips(in categoryID: UUID?) throws {
        try ClipboardHistory.deleteClips(in: categoryID)
        refresh()
    }

    func thumbnail(for clip: Clip) -> NSImage? {
        guard clip.kind == .image, let file = try? ClipboardHistory.imageFile(for: clip),
              let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 112,
              ] as CFDictionary) else { return nil }
        return NSImage(cgImage: thumbnail, size: .zero)
    }

    func copyToPasteboard(_ clip: Clip) throws -> Int {
        do {
            let item = NSPasteboardItem()
            if clip.kind == .image, let type = clip.imageType {
                let data = try Data(contentsOf: ClipboardHistory.imageFile(for: clip), options: .mappedIfSafe)
                guard item.setData(data, forType: NSPasteboard.PasteboardType(type))
                else { throw StoreError.unavailable }
            } else if let text = clip.text {
                guard item.setString(text, forType: .string) else { throw StoreError.unavailable }
            } else {
                throw StoreError.unavailable
            }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            guard pasteboard.writeObjects([item]) else { throw StoreError.unavailable }
            observedChangeCount = pasteboard.changeCount
            status = nil
            return observedChangeCount
        } catch {
            status = "無法複製剪貼簿項目。"
            throw error
        }
    }

    private func startMonitoring() {
        monitoringTask?.cancel()
        monitoringTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) }
                catch { return }
                guard !Task.isCancelled, let self else { return }
                self.capture(force: false)
            }
        }
    }

    @discardableResult
    private func capture(force: Bool) -> Bool {
        let pasteboard = NSPasteboard.general
        let changeCount = pasteboard.changeCount
        guard force || changeCount != observedChangeCount else { return false }
        observedChangeCount = changeCount
        guard pasteboard.accessBehavior != .alwaysDeny else {
            status = "請在系統設定允許讀取剪貼簿。"
            return false
        }
        let types = pasteboard.types ?? []
        guard ClipboardHistory.shouldCapture(types.map(\.rawValue)) else {
            if force { status = "目前的剪貼簿項目已來自 HybridIME 紀錄。" }
            return false
        }

        do {
            for type in types where UTType(type.rawValue)?.conforms(to: .image) == true {
                guard let data = pasteboard.data(forType: type),
                      let source = CGImageSourceCreateWithData(data as CFData, nil),
                      CGImageSourceGetCount(source) > 0 else { continue }
                guard pasteboard.changeCount == changeCount else { return false }
                return try saveCapture(
                    changeCount: changeCount, kind: .image, text: nil,
                    image: data, imageType: type.rawValue, manually: force
                )
            }
            let url = pasteboard.string(forType: .URL)
            if let text = url ?? pasteboard.string(forType: .string), !text.isEmpty {
                let address = URLComponents(string: text)
                let isWebAddress = address?.host != nil
                    && (address?.scheme?.lowercased() == "https" || address?.scheme?.lowercased() == "http")
                    && text.rangeOfCharacter(from: .whitespacesAndNewlines) == nil
                guard pasteboard.changeCount == changeCount else { return false }
                return try saveCapture(
                    changeCount: changeCount, kind: url != nil || isWebAddress ? .url : .text,
                    text: text, manually: force
                )
            } else if force {
                status = "剪貼簿沒有可儲存的文字、網址或圖片。"
            }
        } catch {
            status = "無法儲存剪貼簿內容。"
        }
        return false
    }

    private func saveCapture(
        changeCount: Int, kind: Clip.Kind, text: String?, image: Data? = nil,
        imageType: String? = nil, manually: Bool
    ) throws -> Bool {
        let inserted = try ClipboardHistory.capture(
            changeCount: changeCount, kind: kind, text: text,
            image: image, imageType: imageType, manually: manually
        )
        refresh()
        status = manually ? (inserted ? "已儲存到「最近」。" : "這項內容已儲存。") : nil
        onCapture?()
        return inserted
    }
}
