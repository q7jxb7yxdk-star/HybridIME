import CryptoKit
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#endif

struct ClipboardHistory {
    struct Clip: Codable, Identifiable, Equatable {
        enum Kind: String, Codable, Sendable {
            case text, url, image
        }

        let id: UUID
        let kind: Kind
        let text: String?
        let imageType: String?
        var categoryID: UUID?
        fileprivate var imageDigest: Data? = nil
        var copiedAt: Date? = nil
        fileprivate var usesIndependentCloudKey: Bool? = nil

        nonisolated var cloudKey: String {
            if usesIndependentCloudKey == true { return "clip-\(id.uuidString)" }
            let digest: Data
            if kind == .image, let imageDigest {
                digest = imageDigest
            } else {
                digest = Data(SHA256.hash(data: Data((text ?? id.uuidString).precomposedStringWithCanonicalMapping.utf8)))
            }
            return (kind == .image ? "image-" : "text-") + digest.map { String(format: "%02x", $0) }.joined()
        }

        fileprivate var contentKey: ContentKey? {
            if kind == .image {
                return imageDigest.map(ContentKey.image)
            }
            return text.map(ContentKey.text)
        }
    }

    fileprivate enum ContentKey: Hashable {
        case text(String)
        case image(Data)
    }

    struct Category: Codable, Identifiable, Equatable {
        let id: UUID
        var name: String
    }

    enum OrderTarget: Equatable {
        case categories
        case clips(categoryID: UUID?)

        fileprivate var key: String {
            switch self {
            case .categories: "categories"
            case .clips(let categoryID): categoryID?.uuidString ?? "recent"
            }
        }
    }

    fileprivate struct ManualOrder: Codable, Equatable {
        let keys: [String]
        let modifiedAt: Date
        let revision: UUID

        func isNewer(than other: Self) -> Bool {
            if modifiedAt == other.modifiedAt { return revision.uuidString > other.revision.uuidString }
            return modifiedAt > other.modifiedAt
        }

        func apply<Item>(
            to items: [Item], unlistedFirst: Bool, key: (Item) -> String, fallbackKey: ((Item) -> String)? = nil
        ) -> [Item] {
            let ranks = Dictionary(zip(keys, keys.indices), uniquingKeysWith: { first, _ in first })
            let unlistedRank = unlistedFirst ? -1 : keys.count
            return items.map { item in
                let rank = ranks[key(item)] ?? fallbackKey.flatMap { ranks[$0(item)] }
                return (item: item, rank: rank ?? unlistedRank)
            }.sorted { $0.rank < $1.rank }.map(\.item)
        }
    }

    struct Snapshot: Codable {
        var automaticallySaves = false
        var clips: [Clip] = []
        var categories: [Category] = []
        fileprivate var lastCapture: CaptureStamp?
        fileprivate var imageReplay: ImageReplay?
        fileprivate var didDeduplicateContent: Bool? = true
        fileprivate var cloud: CloudState?
        fileprivate var orders: [String: ManualOrder]?

        var orderedCategories: [Category] {
            orders?[OrderTarget.categories.key]?.apply(to: categories, unlistedFirst: false, key: { $0.id.uuidString })
                ?? categories
        }

        func orderedClips(in categoryID: UUID?) -> [Clip] {
            let clips = clips.filter { $0.categoryID == categoryID }
            guard let order = orders?[OrderTarget.clips(categoryID: categoryID).key] else { return clips }
            if categoryID == nil {
                // A fresh capture gets a new key, even when it has the same content as an earlier capture.
                return order.apply(to: clips, unlistedFirst: true, key: ClipboardHistory.recentOrderKey) { $0.cloudKey }
            }
            return order.apply(to: clips, unlistedFirst: true, key: { $0.cloudKey })
        }

        func canCapture(changeCount: Int) -> Bool {
            automaticallySaves && imageReplay?.matches(changeCount) != true
        }
    }

    fileprivate struct ImageReplay: Codable {
        let changeCount: Int
        let expiresAt: Date

        func matches(_ changeCount: Int) -> Bool {
            self.changeCount == changeCount && Date() < expiresAt
        }
    }

    fileprivate struct CaptureStamp: Codable, Equatable {
        let changeCount: Int
        let digest: Data
    }

    enum StoreError: Error {
        case unavailable, invalidCategoryName, duplicateCategoryName
        case differentCloudAccount, cloudDisabled, cloudDataChanged, invalidCloudImage
        case clipboardOrderChanged
        case emptyClip, invalidClipImage, duplicateClip, clipChanged
    }

    enum ItemContent {
        case text(String)
        case image(Data)

        var canSave: Bool {
            switch self {
            case .text(let text): !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            case .image(let data): !data.isEmpty
            }
        }
    }

    private static let replayType = "com.sunny.inputmethod.hybridime.clipboard-replay"
    private static let recentLimit = 10

    static var fileWriteOptions: Data.WritingOptions {
        #if os(iOS)
        [.atomic, .completeFileProtection]
        #else
        .atomic
        #endif
    }

    static func shouldCapture(_ types: [String]) -> Bool {
        !types.contains(replayType)
    }

    static func snapshot() throws -> Snapshot {
        try withStore { _, snapshot in snapshot }
    }

    static func setAutomaticallySaves(_ enabled: Bool) throws {
        try update { $0.automaticallySaves = enabled }
    }

    static func saveCategory(id: UUID?, name: String) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw StoreError.invalidCategoryName }
        try update { snapshot in
            guard !snapshot.categories.contains(where: {
                $0.id != id && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame
            }) else { throw StoreError.duplicateCategoryName }
            if let id {
                guard let index = snapshot.categories.firstIndex(where: { $0.id == id }) else { return }
                snapshot.categories[index].name = name
            } else {
                snapshot.categories.append(Category(id: UUID(), name: name))
            }
        }
    }

    static func moveClip(_ id: UUID, to categoryID: UUID?) throws {
        try update { snapshot in
            if let categoryID, !snapshot.categories.contains(where: { $0.id == categoryID }) { return }
            guard let index = snapshot.clips.firstIndex(where: { $0.id == id }) else { return }
            let clip = snapshot.clips[index]
            if let key = clip.contentKey, snapshot.clips.contains(where: { other in
                other.id != id && other.contentKey == key
                    && (other.categoryID == nil) == (categoryID == nil)
            }) {
                throw StoreError.duplicateClip
            }
            snapshot.clips[index].categoryID = categoryID
        }
    }

    static func reorder(_ ids: [UUID], from originalIDs: [UUID], in target: OrderTarget) throws {
        guard ids != originalIDs else { return }
        try update { snapshot in
            let currentIDs: [UUID]
            let keysByID: [UUID: String]
            switch target {
            case .categories:
                let categories = snapshot.orderedCategories
                currentIDs = categories.map(\.id)
                keysByID = Dictionary(categories.map { ($0.id, $0.id.uuidString) }, uniquingKeysWith: { first, _ in first })
            case .clips(let categoryID):
                let clips = snapshot.orderedClips(in: categoryID)
                currentIDs = clips.map(\.id)
                keysByID = Dictionary(clips.map {
                    ($0.id, categoryID == nil ? recentOrderKey($0) : $0.cloudKey)
                }, uniquingKeysWith: { first, _ in first })
            }
            guard currentIDs == originalIDs, ids.count == originalIDs.count, Set(ids) == Set(originalIDs) else {
                throw StoreError.clipboardOrderChanged
            }

            var orders = snapshot.orders ?? [:]
            let previousDate = orders[target.key]?.modifiedAt ?? .distantPast
            orders[target.key] = ManualOrder(
                keys: ids.compactMap { keysByID[$0] },
                modifiedAt: max(Date(), previousDate.addingTimeInterval(0.001)),
                revision: UUID()
            )
            snapshot.orders = orders
        }
    }

    nonisolated private static func recentOrderKey(_ clip: Clip) -> String {
        guard let copiedAt = clip.copiedAt else { return clip.cloudKey }
        return "\(clip.cloudKey):\(copiedAt.timeIntervalSinceReferenceDate)"
    }

    static func deleteClip(_ id: UUID) throws {
        try update { $0.clips.removeAll { $0.id == id } }
    }

    static func deleteClips(in categoryID: UUID?) throws {
        try update { $0.clips.removeAll { $0.categoryID == categoryID } }
    }

    @discardableResult
    static func saveItem(
        _ content: ItemContent, replacing item: Clip? = nil, in categoryID: UUID? = nil,
        preservingMatchingRecentText: Bool = false
    ) throws -> UUID {
        guard content.canSave else { throw StoreError.emptyClip }
        let kind: Clip.Kind
        let text: String?
        let image: Data?
        let imageType: String?
        switch content {
        case .text(let value):
            let address = URLComponents(string: value)
            let scheme = address?.scheme?.lowercased()
            let isURL = address?.host?.isEmpty == false && (scheme == "http" || scheme == "https")
                && value.rangeOfCharacter(from: .whitespacesAndNewlines) == nil
            kind = isURL ? .url : .text
            text = value
            image = nil
            imageType = nil
        case .image(let data):
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  CGImageSourceGetCount(source) > 0,
                  let type = CGImageSourceGetType(source), UTType(type as String)?.conforms(to: .image) == true
            else { throw StoreError.invalidClipImage }
            kind = .image
            text = nil
            image = data
            imageType = type as String
        }
        let digest = image.map { Data(SHA256.hash(data: $0)) }
        return try withStore { directory, previous in
            let index = item.flatMap { item in previous.clips.firstIndex { $0.id == item.id } }
            let original = index.map { previous.clips[$0] }
            if let item, original?.cloudKey != item.cloudKey { throw StoreError.clipChanged }
            let destination = original == nil ? categoryID : original?.categoryID
            if let destination, !previous.categories.contains(where: { $0.id == destination }) {
                throw StoreError.clipChanged
            }
            // A replacement gets its own file and sync identity so the old image remains valid until commit.
            var replacement = Clip(
                id: UUID(), kind: kind, text: text, imageType: imageType, categoryID: destination,
                imageDigest: digest, copiedAt: original == nil ? Date() : original?.copiedAt
            )
            let contentKey = replacement.contentKey
            if let original, original.contentKey == contentKey { return original.id }
            let matches = previous.clips.filter { $0.contentKey == contentKey }
            if !matches.isEmpty {
                guard preservingMatchingRecentText, text != nil, destination != nil,
                      matches.allSatisfy({ $0.categoryID == nil }) else {
                    throw StoreError.duplicateClip
                }
                // Keep the existing recent entry and its sync key intact.
                replacement.usesIndependentCloudKey = true
            }

            var next = previous
            if let index, let original {
                next.clips[index] = replacement
                replaceOrderKey(for: original, with: replacement, in: &next)
            } else {
                next.clips.insert(replacement, at: 0)
            }
            let file = imageURL(replacement, in: directory)
            if let image { try image.write(to: file, options: fileWriteOptions) }
            do {
                try persistLocal(next, previous: previous, in: directory,
                                 editedKey: original == nil ? nil : replacement.cloudKey)
            } catch {
                if image != nil { try? FileManager.default.removeItem(at: file) }
                throw error
            }
            return replacement.id
        }
    }

    private static func replaceOrderKey(for original: Clip, with replacement: Clip, in snapshot: inout Snapshot) {
        let target = OrderTarget.clips(categoryID: original.categoryID)
        guard let order = snapshot.orders?[target.key] else { return }
        let recent = original.categoryID == nil
        let originalKey = recent ? recentOrderKey(original) : original.cloudKey
        let replacementKey = recent ? recentOrderKey(replacement) : replacement.cloudKey
        let oldKey = order.keys.contains(originalKey) ? originalKey : original.cloudKey
        guard order.keys.contains(oldKey) else { return }
        let keys = order.keys.filter { $0 != replacementKey }.map { $0 == oldKey ? replacementKey : $0 }
        snapshot.orders?[target.key] = ManualOrder(
            keys: keys, modifiedAt: max(Date(), order.modifiedAt.addingTimeInterval(0.001)), revision: UUID()
        )
    }

    @discardableResult
    static func capture(
        changeCount: Int, kind: Clip.Kind, text: String?, image: Data? = nil,
        imageType: String? = nil, manually: Bool = false
    ) throws -> Bool {
        let bytes = image ?? Data((text ?? "").utf8)
        let stamp = CaptureStamp(changeCount: changeCount, digest: Data(SHA256.hash(data: bytes)))
        return try withStore { directory, previous in
            guard manually || (previous.canCapture(changeCount: changeCount) && previous.lastCapture != stamp)
            else { return false }
            var next = previous
            next.lastCapture = stamp
            let clip = Clip(
                id: UUID(), kind: kind, text: text, imageType: imageType, categoryID: nil,
                imageDigest: image == nil ? nil : stamp.digest, copiedAt: Date()
            )
            if let key = clip.contentKey {
                let matches = next.clips.indices.filter { next.clips[$0].contentKey == key }
                if let index = matches.first(where: { next.clips[$0].categoryID == nil }) {
                    var existing = next.clips.remove(at: index)
                    existing.copiedAt = clip.copiedAt
                    next.clips.insert(existing, at: 0)
                }
                if !matches.isEmpty {
                    try persistLocal(next, previous: previous, in: directory)
                    return false
                }
            }

            let imageURL = imageURL(clip, in: directory)
            if let image {
                try image.write(to: imageURL, options: fileWriteOptions)
            }
            next.clips.insert(clip, at: 0)
            do {
                try persistLocal(next, previous: previous, in: directory)
            } catch {
                if image != nil { try? FileManager.default.removeItem(at: imageURL) }
                throw error
            }
            return true
        }
    }

    #if os(macOS)
    static func imageFile(for clip: Clip) throws -> URL {
        guard clip.kind == .image else { throw StoreError.unavailable }
        return try imageURL(clip, in: storeDirectory())
    }
    #endif

    #if os(iOS)
    static func copyImage(_ clip: Clip, to pasteboard: UIPasteboard) async throws {
        guard clip.kind == .image else { throw StoreError.unavailable }
        let data = try withStore { directory, _ in try Data(contentsOf: imageURL(clip, in: directory)) }
        guard let image = UIImage(data: data), image.cgImage != nil else { throw StoreError.unavailable }

        let previousChangeCount = pasteboard.changeCount
        pasteboard.setObjects([image], localOnly: true, expirationDate: nil)

        // The system can publish the new change count at the end of the run loop.
        for _ in 0..<10 {
            try await Task.sleep(for: .milliseconds(20))
            let changeCount = pasteboard.changeCount
            guard changeCount != previousChangeCount,
                  pasteboard.numberOfItems == 1,
                  let readback = pasteboard.image, readback.cgImage != nil,
                  pasteboard.changeCount == changeCount else { continue }
            try update {
                $0.imageReplay = ImageReplay(changeCount: changeCount, expiresAt: Date().addingTimeInterval(300))
            }
            return
        }
        throw StoreError.unavailable
    }

    static func thumbnail(for clip: Clip) -> UIImage? {
        guard clip.kind == .image, let directory = try? storeDirectory(),
              let source = CGImageSourceCreateWithURL(imageURL(clip, in: directory) as CFURL, nil),
              let image = thumbnail(for: source, maxPixelSize: 112) else { return nil }
        return UIImage(cgImage: image)
    }

    static func thumbnail(from data: Data, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return thumbnail(for: source, maxPixelSize: maxPixelSize)
    }

    private static func thumbnail(for source: CGImageSource, maxPixelSize: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ] as CFDictionary)
    }
    #endif

    private static func update(_ change: (inout Snapshot) throws -> Void) throws {
        try withStore { directory, previous in
            var next = previous
            try change(&next)
            try persistLocal(next, previous: previous, in: directory)
        }
    }

    private static func retainedClips(_ clips: [Clip]) -> [Clip] {
        var recent = 0
        return clips.filter { clip in
            guard clip.categoryID == nil else { return true }
            recent += 1
            return recent <= recentLimit
        }
    }

    private static func persist(_ snapshot: Snapshot, in directory: URL) throws {
        var snapshot = snapshot
        snapshot.clips = retainedClips(snapshot.clips)
        try JSONEncoder().encode(snapshot).write(
            to: directory.appendingPathComponent("history.json"), options: fileWriteOptions
        )
        let kept = Set(snapshot.clips.filter { $0.kind == .image }.map { $0.id.uuidString })
        let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        for file in files ?? [] where file.pathExtension == "image"
            && !kept.contains(file.deletingPathExtension().lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private static func withStore<T>(_ operation: (URL, Snapshot) throws -> T) throws -> T {
        let directory = try storeDirectory()
        let lockURL = directory.appendingPathComponent("history.lock")
        let descriptor = open(lockURL.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw StoreError.unavailable }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { throw StoreError.unavailable }
        defer { flock(descriptor, LOCK_UN) }

        var snapshot: Snapshot
        do {
            let data = try Data(contentsOf: directory.appendingPathComponent("history.json"))
            snapshot = try JSONDecoder().decode(Snapshot.self, from: data)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            snapshot = Snapshot()
        }
        if snapshot.didDeduplicateContent != true {
            deduplicateExistingClips(&snapshot, in: directory)
            try persist(snapshot, in: directory)
        }
        return try operation(directory, snapshot)
    }

    private static func deduplicateExistingClips(_ snapshot: inout Snapshot, in directory: URL) {
        for index in snapshot.clips.indices {
            let clip = snapshot.clips[index]
            guard clip.kind == .image, clip.imageDigest == nil,
                  let data = try? Data(contentsOf: imageURL(clip, in: directory), options: .mappedIfSafe)
            else { continue }
            snapshot.clips[index].imageDigest = Data(SHA256.hash(data: data))
        }

        let categorized = Set(snapshot.clips.filter { $0.categoryID != nil }.compactMap(\.contentKey))
        var seen = Set<ContentKey>()
        // Clips run newest first. Ignore a recent copy if a categorized copy exists.
        snapshot.clips = snapshot.clips.filter { clip in
            guard let key = clip.contentKey else { return true }
            guard clip.categoryID != nil || !categorized.contains(key) else { return false }
            return seen.insert(key).inserted
        }
        snapshot.didDeduplicateContent = true
    }

    private static func storeDirectory() throws -> URL {
        #if os(macOS)
        let applicationSupport = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        let directory = applicationSupport.appendingPathComponent("HybridIME/ClipboardHistory", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #else
        guard let container = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: KeyboardDiagnosticPreference.groupIdentifier
        ) else { throw StoreError.unavailable }
        var directory = container.appendingPathComponent("ClipboardHistory", isDirectory: true)
        if !FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        if try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup != true {
            var resources = URLResourceValues()
            resources.isExcludedFromBackup = true
            try directory.setResourceValues(resources)
        }
        #endif
        return directory
    }

    private static func imageURL(_ clip: Clip, in directory: URL) -> URL {
        directory.appendingPathComponent(clip.id.uuidString).appendingPathExtension("image")
    }
}


extension ClipboardHistory {
    fileprivate enum CloudMutation: Codable {
        case seed, insert, recopy, update, delete(Date), edit(Date)
    }

    fileprivate struct CloudState: Codable {
        let account: String
        var enabled = true
        var revision = UUID()
        var clips: [String: CloudMutation] = [:]
        var categories: Set<UUID> = []
        var lastSync: Date?
    }

    struct CloudSettings {
        let enabled: Bool
        let lastSync: Date?
    }

    struct CloudManifest: Codable, Equatable {
        var clips: [String: Clip] = [:]
        var categories: [UUID: Category] = [:]
        var deletions: [String: Date] = [:]
        fileprivate var orders: [String: ManualOrder]?

        var imageKeys: Set<String> {
            Set(clips.values.lazy.filter { $0.kind == .image }.map(\.cloudKey))
        }

        fileprivate func isMissingIndependentCategorizedText(_ clip: Clip) -> Bool {
            guard clip.usesIndependentCloudKey == true, let categoryID = clip.categoryID,
                  let text = clip.text, categories[categoryID] != nil else { return false }
            let key = clip.cloudKey
            guard clips[key] == nil, deletions[key] == nil else { return false }
            return !clips.values.contains {
                $0.id == clip.id || ($0.categoryID == categoryID && $0.text == text)
            }
        }

        mutating func trimRecent() {
            let kept = ClipboardHistory.retainedClips(clips.values.sorted(by: ClipboardHistory.moreRecent))
            clips = Dictionary(kept.map { ($0.cloudKey, $0) }, uniquingKeysWith: { first, _ in first })
        }
    }

    struct CloudChanges {
        fileprivate let state: CloudState
        fileprivate let clips: [Clip]
        fileprivate let categories: [Category]
        fileprivate let orders: [String: ManualOrder]?

        func merge(into remote: CloudManifest, restoringMissingCategorizedText: Bool = false) -> CloudManifest {
            var merged = remote
            for category in categories where state.categories.contains(category.id) {
                merged.categories[category.id] = category
            }
            if let orders {
                var mergedOrders = merged.orders ?? [:]
                for (key, order) in orders {
                    if let remoteOrder = mergedOrders[key], !order.isNewer(than: remoteOrder) { continue }
                    mergedOrders[key] = order
                }
                merged.orders = mergedOrders
            }
            for (key, mutation) in state.clips {
                if case .delete(let date) = mutation {
                    merged.clips.removeValue(forKey: key)
                    merged.deletions[key] = max(merged.deletions[key] ?? date, date)
                }
            }
            for clip in clips {
                let key = clip.cloudKey
                guard let mutation = state.clips[key] else { continue }
                switch mutation {
                case .seed:
                    guard merged.deletions[key] == nil else { continue }
                    if let existing = merged.clips[key], existing.categoryID != nil || clip.categoryID == nil {
                        continue
                    }
                case .insert:
                    if let deletion = merged.deletions[key] {
                        guard let copiedAt = clip.copiedAt, copiedAt > deletion else { continue }
                        merged.deletions.removeValue(forKey: key)
                    }
                    if let existing = merged.clips[key], existing.categoryID != nil {
                        continue
                    }
                case .recopy:
                    guard merged.deletions[key] == nil else { continue }
                    if var existing = merged.clips[key] {
                        guard existing.categoryID == nil else { continue }
                        existing.copiedAt = max(existing.copiedAt ?? .distantPast, clip.copiedAt ?? .distantPast)
                        merged.clips[key] = existing
                        continue
                    }
                case .update:
                    guard merged.deletions[key] == nil else { continue }
                case .edit(let date):
                    if let deletion = merged.deletions[key] {
                        guard date > deletion else { continue }
                        merged.deletions.removeValue(forKey: key)
                    }
                    if let existing = merged.clips[key], existing.categoryID != nil { continue }
                case .delete:
                    continue
                }
                merged.clips[key] = clip
            }
            if restoringMissingCategorizedText {
                for clip in clips where merged.isMissingIndependentCategorizedText(clip) {
                    merged.clips[clip.cloudKey] = clip
                }
            }
            merged.trimRecent()
            return merged
        }
    }

    static func cloudSettings() throws -> CloudSettings {
        try withStore { _, snapshot in
            CloudSettings(enabled: snapshot.cloud?.enabled == true, lastSync: snapshot.cloud?.lastSync)
        }
    }

    static func enableCloudSync(account: String) throws {
        try withStore { directory, snapshot in
            var next = snapshot
            if var cloud = next.cloud {
                guard cloud.account == account else { throw StoreError.differentCloudAccount }
                cloud.enabled = true
                cloud.revision = UUID()
                next.cloud = cloud
            } else {
                var cloud = CloudState(account: account)
                let origin = Date()
                for index in next.clips.indices {
                    if next.clips[index].copiedAt == nil {
                        next.clips[index].copiedAt = origin.addingTimeInterval(-Double(index))
                    }
                    let clip = next.clips[index]
                    if clip.kind != .image || clip.imageDigest != nil {
                        cloud.clips[clip.cloudKey] = .seed
                    }
                }
                cloud.categories = Set(next.categories.map(\.id))
                next.cloud = cloud
            }
            try persist(next, in: directory)
        }
    }

    static func disableCloudSync() throws {
        try update { $0.cloud?.enabled = false }
    }

    static func cloudChanges(account: String) throws -> CloudChanges {
        try withStore { _, snapshot in
            guard let state = snapshot.cloud, state.enabled else { throw StoreError.cloudDisabled }
            guard state.account == account else { throw StoreError.differentCloudAccount }
            return CloudChanges(state: state, clips: snapshot.clips, categories: snapshot.categories, orders: snapshot.orders)
        }
    }

    static func verifyCloudChanges(_ changes: CloudChanges) throws {
        try withStore { _, snapshot in try verifyCloudChanges(changes, snapshot: snapshot) }
    }

    static func cloudImage(key: String, for changes: CloudChanges) throws -> Data {
        try withStore { directory, snapshot in
            try verifyCloudChanges(changes, snapshot: snapshot)
            guard let clip = snapshot.clips.first(where: { $0.kind == .image && $0.cloudKey == key })
            else { throw StoreError.invalidCloudImage }
            return try Data(contentsOf: imageURL(clip, in: directory), options: .mappedIfSafe)
        }
    }

    static func missingCloudImageKeys(in manifest: CloudManifest, for changes: CloudChanges) throws -> Set<String> {
        try withStore { directory, snapshot in
            try verifyCloudChanges(changes, snapshot: snapshot)
            return Set(manifest.clips.values.lazy.filter {
                $0.kind == .image && !FileManager.default.fileExists(atPath: imageURL($0, in: directory).path)
            }.map(\.cloudKey))
        }
    }

    static func applyCloudManifest(_ manifest: CloudManifest, for changes: CloudChanges, images: [String: URL]) throws {
        try withStore { directory, snapshot in
            try verifyCloudChanges(changes, snapshot: snapshot)
            var next = snapshot
            let remoteClips = manifest.clips.values
            let localOnly = snapshot.clips.filter { clip in
                if clip.kind == .image && clip.imageDigest == nil { return true }

                // Older clients can omit the categorized copy when collapsing equal text.
                return manifest.isMissingIndependentCategorizedText(clip)
            }
            next.clips = (Array(remoteClips) + localOnly).sorted(by: moreRecent)
            next.categories = manifest.categories.values.sorted {
                $0.name == $1.name ? $0.id.uuidString < $1.id.uuidString : $0.name < $1.name
            }
            next.orders = manifest.orders
            next.cloud?.clips.removeAll()
            next.cloud?.categories.removeAll()
            next.cloud?.lastSync = Date()
            next.cloud?.revision = UUID()

            var written = [URL]()
            do {
                for clip in next.clips where clip.kind == .image && clip.imageDigest != nil {
                    let destination = imageURL(clip, in: directory)
                    if FileManager.default.fileExists(atPath: destination.path) { continue }
                    guard let source = images[clip.cloudKey] else { throw StoreError.invalidCloudImage }
                    let image = try Data(contentsOf: source, options: .mappedIfSafe)
                    guard clip.imageDigest == Data(SHA256.hash(data: image)) else { throw StoreError.invalidCloudImage }
                    try image.write(to: destination, options: fileWriteOptions)
                    written.append(destination)
                }
                try persist(next, in: directory)
            } catch {
                for file in written { try? FileManager.default.removeItem(at: file) }
                throw error
            }
        }
    }

    private static func verifyCloudChanges(_ changes: CloudChanges, snapshot: Snapshot) throws {
        guard let cloud = snapshot.cloud, cloud.enabled else { throw StoreError.cloudDisabled }
        guard cloud.account == changes.state.account else { throw StoreError.differentCloudAccount }
        guard cloud.revision == changes.state.revision else { throw StoreError.cloudDataChanged }
    }

    nonisolated private static func moreRecent(_ lhs: Clip, _ rhs: Clip) -> Bool {
        let left = lhs.copiedAt ?? .distantPast
        let right = rhs.copiedAt ?? .distantPast
        return left == right ? lhs.id.uuidString < rhs.id.uuidString : left > right
    }

    private static func persistLocal(
        _ snapshot: Snapshot, previous: Snapshot, in directory: URL, editedKey: String? = nil
    ) throws {
        var next = snapshot
        if var cloud = next.cloud,
           next.clips != previous.clips || next.categories != previous.categories || cloud.enabled != previous.cloud?.enabled {
            let oldClips = Dictionary(previous.clips.map { ($0.cloudKey, $0) }, uniquingKeysWith: { first, _ in first })
            let newKeys = Set(next.clips.map(\.cloudKey))
            let retainedKeys = Set(retainedClips(next.clips).map(\.cloudKey))
            for (key, _) in oldClips where !newKeys.contains(key) {
                cloud.clips[key] = .delete(Date())
            }
            for clip in next.clips {
                guard clip.kind != .image || clip.imageDigest != nil else { continue }
                let key = clip.cloudKey
                guard retainedKeys.contains(key) else {
                    cloud.clips.removeValue(forKey: key)
                    continue
                }
                if let old = oldClips[key] {
                    if clip.categoryID != old.categoryID {
                        if let pending = cloud.clips[key] {
                            if case .recopy = pending { cloud.clips[key] = .update }
                        } else {
                            cloud.clips[key] = .update
                        }
                    } else if clip.copiedAt != old.copiedAt, cloud.clips[key] == nil {
                        cloud.clips[key] = .recopy
                    }
                } else if key == editedKey {
                    cloud.clips[key] = .edit(Date())
                } else {
                    cloud.clips[key] = .insert
                }
            }
            let oldCategories = Dictionary(previous.categories.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for category in next.categories where oldCategories[category.id] != category {
                cloud.categories.insert(category.id)
            }
            cloud.revision = UUID()
            next.cloud = cloud
        }
        if next.orders != previous.orders {
            next.cloud?.revision = UUID()
        }
        try persist(next, in: directory)
    }
}

#if os(iOS)
/// Only run while the containing app is active or the keyboard is visible.
final class ClipboardHistoryCapture {
    private var attemptedChangeCount: Int?

    struct Preview {
        let changeCount: Int
        let text: String?
    }

    struct PendingCapture: Sendable {
        let changeCount: Int
        let kind: ClipboardHistory.Clip.Kind
        let text: String?
        var image: Data? = nil
        var imageType: String? = nil

        func save() throws {
            try ClipboardHistory.capture(
                changeCount: changeCount, kind: kind, text: text, image: image, imageType: imageType
            )
        }
    }

    @discardableResult
    @MainActor
    func check(isActive: () -> Bool) -> Preview? {
        guard isActive() else { return nil }
        let clipboard = UIPasteboard.general
        let changeCount = clipboard.changeCount
        guard changeCount != attemptedChangeCount,
              (try? ClipboardHistory.snapshot().canCapture(changeCount: changeCount)) == true else { return nil }
        let result = prepare(changeCount: changeCount, isActive: isActive)
        try? result.capture?.save()
        return result.preview
    }

    @MainActor
    func prepare(
        changeCount: Int, isActive: () -> Bool
    ) -> (capture: PendingCapture?, preview: Preview?) {
        let clipboard = UIPasteboard.general
        guard isActive(), clipboard.changeCount == changeCount,
              attemptedChangeCount != changeCount else { return (nil, nil) }
        attemptedChangeCount = changeCount

        let types = clipboard.types
        guard ClipboardHistory.shouldCapture(types),
              clipboard.changeCount == changeCount else { return (nil, nil) }

        if clipboard.hasImages {
            for type in types where UTType(type)?.conforms(to: .image) == true {
                guard let data = clipboard.data(forPasteboardType: type), !data.isEmpty else { continue }
                guard isActive(), clipboard.changeCount == changeCount else { return (nil, nil) }
                return (PendingCapture(changeCount: changeCount, kind: .image, text: nil, image: data, imageType: type), nil)
            }
        }
        guard clipboard.hasStrings || clipboard.hasURLs else { return (nil, nil) }
        let url = clipboard.hasURLs ? clipboard.url?.absoluteString : nil
        let text = url ?? (clipboard.hasStrings ? clipboard.string : nil)
        guard isActive(), clipboard.changeCount == changeCount else { return (nil, nil) }
        let preview = Preview(changeCount: changeCount, text: text)
        if let text, !text.isEmpty {
            let address = URLComponents(string: text)
            let isWebAddress = address?.host != nil
                && (address?.scheme?.lowercased() == "https" || address?.scheme?.lowercased() == "http")
                && text.rangeOfCharacter(from: .whitespacesAndNewlines) == nil
            let kind: ClipboardHistory.Clip.Kind = url != nil || isWebAddress ? .url : .text
            return (PendingCapture(changeCount: changeCount, kind: kind, text: text), preview)
        }
        return (nil, preview)
    }

    func retryOnNextCheck() {
        attemptedChangeCount = nil
    }
}
#endif
