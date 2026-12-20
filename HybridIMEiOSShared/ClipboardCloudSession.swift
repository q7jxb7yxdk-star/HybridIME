import CloudKit
import Foundation

@MainActor
struct ClipboardCloudSession {
    private let transport = ClipboardCloudTransport()

    func accountID() async throws -> String {
        try await transport.accountID()
    }

    func synchronize(restoringMissingCategorizedText: Bool = false) async throws {
        let account = try await accountID()
        for attempt in 0..<4 {
            try Task.checkCancellation()
            do {
                try await synchronize(account: account, restoringMissingCategorizedText: restoringMissingCategorizedText)
                return
            } catch where attempt < 3 && Self.canRetry(error) {
                continue
            }
        }
    }

    private func synchronize(account: String, restoringMissingCategorizedText: Bool) async throws {
        let changes = try ClipboardHistory.cloudChanges(account: account)
        let cloudRecord = try await transport.readManifest(account: account)
        let remote = try cloudRecord.data.map {
            try JSONDecoder().decode(ClipboardHistory.CloudManifest.self, from: $0)
        } ?? ClipboardHistory.CloudManifest()
        let merged = changes.merge(into: remote, restoringMissingCategorizedText: restoringMissingCategorizedText)
        let addedImageKeys = merged.imageKeys.subtracting(remote.imageKeys)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("HybridIME-Clipboard-\(UUID().uuidString)", isDirectory: true)
        let needed = try ClipboardHistory.missingCloudImageKeys(in: merged, for: changes)
        if !needed.isEmpty || !addedImageKeys.isEmpty {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        }
        defer { try? FileManager.default.removeItem(at: directory) }
        var imageFilesToUpload = [String: URL]()
        for key in addedImageKeys {
            try Task.checkCancellation()
            let data = try ClipboardHistory.cloudImage(key: key, for: changes)
            let file = directory.appendingPathComponent(UUID().uuidString)
            try data.write(to: file, options: ClipboardHistory.fileWriteOptions)
            imageFilesToUpload[imageDigestKey(key)] = file
        }

        var images = [String: URL]()
        for key in needed {
            try Task.checkCancellation()
            let data = try await transport.downloadImage(key: imageDigestKey(key), account: account)
            let file = directory.appendingPathComponent(UUID().uuidString)
            try data.write(to: file, options: ClipboardHistory.fileWriteOptions)
            images[key] = file
        }

        try Task.checkCancellation()
        try ClipboardHistory.verifyCloudChanges(changes)
        if cloudRecord.data == nil || merged != remote {
            let removed = remote.imageKeys.subtracting(merged.imageKeys)
            try await transport.saveManifest(
                JSONEncoder().encode(merged), basedOn: cloudRecord, account: account,
                addingImageFiles: imageFilesToUpload, deletingImageKeys: Set(removed.map(imageDigestKey))
            )
        }
        guard try await transport.accountID() == account else {
            throw ClipboardHistory.StoreError.differentCloudAccount
        }
        try Task.checkCancellation()
        try ClipboardHistory.applyCloudManifest(merged, for: changes, images: images)
    }

    private func imageDigestKey(_ imageKey: String) -> String {
        String(imageKey.dropFirst("image-".count))
    }

    private static func canRetry(_ error: Error) -> Bool {
        if case ClipboardHistory.StoreError.cloudDataChanged = error { return true }
        if let cloudError = error as? CKError, cloudError.code == .unknownItem { return true }
        return ClipboardCloudTransport.isConflict(error)
    }
}
