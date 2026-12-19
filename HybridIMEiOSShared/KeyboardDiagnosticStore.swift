#if os(iOS)
import Darwin
import Foundation

nonisolated final class KeyboardDiagnosticStore: @unchecked Sendable {
    static let shared = KeyboardDiagnosticStore()

    private let queue = DispatchQueue(label: "com.sunny.inputmethod.hybridime.keyboard-diagnostics", qos: .utility)
    private let local = KeyboardDiagnosticDiskStorage(shared: false)
    private let appGroup = KeyboardDiagnosticDiskStorage(shared: true)

    private init() {}

    func append(_ message: String, shareWithApp: Bool) {
        let eventTime = Date()
        queue.async {
            autoreleasepool {
                self.local.append(message, at: eventTime)
                if shareWithApp { self.appGroup.append(message, at: eventTime) }
            }
        }
    }

    func report(completion: @escaping @MainActor @Sendable (String) -> Void) {
        queue.async {
            let report = autoreleasepool { self.local.report() }
            DispatchQueue.main.async { completion(report) }
        }
    }

    func sharedReport() async -> String? {
        await withCheckedContinuation { continuation in
            queue.async {
                let report = autoreleasepool { self.appGroup.sharedReport() }
                continuation.resume(returning: report)
            }
        }
    }
}

private nonisolated final class KeyboardDiagnosticDiskStorage {
    private static let fileLimit = 32 * 1024
    private var directory: URL?
    private let shared: Bool
    private let timestamp = ISO8601DateFormatter()
    private var storageFailed = false
    private var directoryPrepared = false

    init(shared: Bool) {
        self.shared = shared
    }

    private func withDirectory<T>(create: Bool, _ operation: (URL) throws -> T) throws -> T {
        if directory == nil {
            let root = shared
                ? FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: KeyboardDiagnosticPreference.groupIdentifier)
                : FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            directory = root?.appendingPathComponent("KeyboardDiagnostics", isDirectory: true)
        }
        guard var directory else { throw CocoaError(.fileNoSuchFile) }
        if create && !directoryPrepared {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup != true {
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try directory.setResourceValues(values)
            }
            directoryPrepared = true
        }
        guard shared else { return try operation(directory) }
        // Coordinate shared rotations and reports across the app and keyboard processes.
        let lockURL = directory.appendingPathComponent("report.lock")
        let flags = create ? O_CREAT | O_RDWR : O_RDONLY
        let descriptor = open(lockURL.path, flags, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else {
            throw CocoaError(errno == ENOENT ? .fileNoSuchFile : .fileReadUnknown)
        }
        defer { close(descriptor) }
        // An app suspended while reading a report must not stall the keyboard's local log queue.
        guard flock(descriptor, (create ? LOCK_EX : LOCK_SH) | LOCK_NB) == 0 else {
            throw CocoaError(.fileReadUnknown)
        }
        defer { flock(descriptor, LOCK_UN) }
        return try operation(directory)
    }

    private func read(_ name: String, in directory: URL) throws -> Data {
        do {
            let file = try FileHandle(forReadingFrom: directory.appendingPathComponent(name))
            defer { try? file.close() }
            return try file.read(upToCount: Self.fileLimit) ?? Data()
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return Data()
        }
    }

    func append(_ message: String, at eventTime: Date) {
        let line = Data("\(timestamp.string(from: eventTime)) \(message)\n".utf8)
        guard line.count <= Self.fileLimit else { return }
        do {
            try withDirectory(create: true) { directory in
                var current = try read("current.log", in: directory)
                if current.count + line.count > Self.fileLimit {
                    try current.write(to: directory.appendingPathComponent("previous.log"), options: .atomic)
                    current.removeAll(keepingCapacity: false)
                }
                current.append(line)
                try current.write(to: directory.appendingPathComponent("current.log"), options: .atomic)
            }
            storageFailed = false
        } catch {
            storageFailed = true
            directoryPrepared = false
        }
    }

    private func history() -> String {
        do {
            return try withDirectory(create: false) { directory in
                let previous = try read("previous.log", in: directory)
                let current = try read("current.log", in: directory)
                let history = previous == current ? current : previous + current
                return String(decoding: history, as: UTF8.self)
            }
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            return ""
        } catch {
            storageFailed = true
            return ""
        }
    }

    func report() -> String {
        report(history: history())
    }

    func sharedReport() -> String? {
        let history = history()
        return history.isEmpty && !storageFailed ? nil : report(history: history)
    }

    private func report(history: String) -> String {
        let status = storageFailed
            ? "本機日誌讀寫失敗，紀錄可能不完整。"
            : "最多保留兩份各 32 KiB 的近期紀錄；時間為 UTC。"
        let source = shared ? "\n此報告包含鍵盤成功寫入共享容器的近期事件。" : ""
        return "HybridIME 鍵盤診斷\n匯出時間：\(timestamp.string(from: Date()))\n\(status)\(source)\n不含輸入文字或候選；問題標記時間是回報時間。\n\n\(history)"
    }
}
#endif
