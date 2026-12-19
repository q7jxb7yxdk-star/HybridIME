import CloudKit
import CryptoKit
import Foundation

@MainActor
struct ClipboardCloudTransport {
    static let containerIdentifier = "iCloud.com.sunny.inputmethod.hybridime.ios"

    struct Manifest {
        let data: Data?
        fileprivate let account: String
        fileprivate let record: CKRecord?
    }

    enum TransportError: Error {
        case accountChanged
        case invalidRecord
        case invalidImage
    }

    private let container = CKContainer(identifier: containerIdentifier)

    func accountID() async throws -> String {
        try await container.userRecordID().recordName
    }

    func readManifest(account: String) async throws -> Manifest {
        try await requireAccount(account)
        let zoneID = Self.zoneID(for: account)
        let recordID = Self.manifestID(in: zoneID)
        do {
            let record = try await container.privateCloudDatabase.record(for: recordID)
            guard record.recordType == "ClipboardManifest" else { throw TransportError.invalidRecord }
            let data = try Self.readAsset(from: record)
            try await requireAccount(account)
            return Manifest(data: data, account: account, record: record)
        } catch {
            guard Self.isMissing(error) else { throw error }
            try await ensureZone(zoneID, account: account)
            try await requireAccount(account)
            return Manifest(data: nil, account: account, record: nil)
        }
    }

    func saveManifest(
        _ data: Data,
        basedOn manifest: Manifest,
        account: String,
        addingImageFiles: [String: URL],
        deletingImageKeys: Set<String>
    ) async throws {
        guard manifest.account == account else { throw TransportError.accountChanged }
        let zoneID = Self.zoneID(for: account)
        let record = manifest.record ?? CKRecord(recordType: "ClipboardManifest", recordID: Self.manifestID(in: zoneID))
        let imageIDs = try deletingImageKeys.map { try Self.imageID(for: $0, in: zoneID) }
        let manifestFile = try Self.stageAsset(data)
        defer { try? FileManager.default.removeItem(at: manifestFile) }
        record["payload"] = CKAsset(fileURL: manifestFile)

        let newImages = try addingImageFiles.map { key, file in
            let id = try Self.imageID(for: key, in: zoneID)
            let image = CKRecord(recordType: "ClipboardImage", recordID: id)
            image["payload"] = CKAsset(fileURL: file)
            return image
        }
        try await save([record] + newImages, deleting: imageIDs, account: account)
    }

    func downloadImage(key: String, account: String) async throws -> Data {
        try await requireAccount(account)
        let id = try Self.imageID(for: key, in: Self.zoneID(for: account))
        let record = try await container.privateCloudDatabase.record(for: id)
        guard record.recordType == "ClipboardImage" else { throw TransportError.invalidRecord }
        let data = try Self.readAsset(from: record)
        guard Self.digest(data) == key else { throw TransportError.invalidImage }
        try await requireAccount(account)
        return data
    }

    static func isConflict(_ error: Error) -> Bool {
        guard let error = error as? CKError else { return false }
        return error.code == .serverRecordChanged
            || error.partialErrorsByItemID?.values.contains(where: isConflict) == true
    }

    private func ensureZone(_ zoneID: CKRecordZone.ID, account: String) async throws {
        let database = container.privateCloudDatabase
        do {
            _ = try await database.recordZone(for: zoneID)
        } catch {
            guard Self.isMissing(error) else { throw error }
            try await requireAccount(account)
            _ = try await database.save(CKRecordZone(zoneID: zoneID))
        }
    }

    private func save(_ records: [CKRecord], deleting recordIDs: [CKRecord.ID], account: String) async throws {
        try await requireAccount(account)
        let result = try await container.privateCloudDatabase.modifyRecords(
            saving: records,
            deleting: recordIDs,
            savePolicy: .ifServerRecordUnchanged,
            atomically: true
        )
        let saveErrors = result.saveResults.values.compactMap { result -> Error? in
            if case .failure(let error) = result { return error }
            return nil
        }
        if let conflict = saveErrors.first(where: Self.isConflict) { throw conflict }
        if let error = saveErrors.first { throw error }
        guard records.allSatisfy({ result.saveResults[$0.recordID] != nil }) else {
            throw TransportError.invalidRecord
        }
        for id in recordIDs {
            guard let deleted = result.deleteResults[id] else { throw TransportError.invalidRecord }
            try deleted.get()
        }
        try await requireAccount(account)
    }

    private func requireAccount(_ account: String) async throws {
        try Task.checkCancellation()
        guard try await accountID() == account else { throw TransportError.accountChanged }
        try Task.checkCancellation()
    }

    private static func isMissing(_ error: Error) -> Bool {
        guard let error = error as? CKError else { return false }
        return error.code == .unknownItem || error.code == .zoneNotFound
    }

    private static func zoneID(for account: String) -> CKRecordZone.ID {
        let accountDigest = digest(Data(account.utf8))
        return CKRecordZone.ID(zoneName: "ClipboardHistory-\(accountDigest)", ownerName: account)
    }

    private static func manifestID(in zone: CKRecordZone.ID) -> CKRecord.ID {
        CKRecord.ID(recordName: "history", zoneID: zone)
    }

    private static func imageID(for key: String, in zone: CKRecordZone.ID) throws -> CKRecord.ID {
        guard key.utf8.count == 64,
              key.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw TransportError.invalidImage
        }
        return CKRecord.ID(recordName: "image-\(key)", zoneID: zone)
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func stageAsset(_ data: Data) throws -> URL {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("HybridIME-iCloud-\(UUID().uuidString)", isDirectory: false)
        try data.write(to: file, options: ClipboardHistory.fileWriteOptions)
        return file
    }

    private static func readAsset(from record: CKRecord) throws -> Data {
        guard let asset = record["payload"] as? CKAsset, let file = asset.fileURL else {
            throw TransportError.invalidRecord
        }
        return try Data(contentsOf: file, options: .mappedIfSafe)
    }
}
