import Foundation

nonisolated enum KeyboardDiagnosticPreference {
    static let groupIdentifier = "group.com.sunny.inputmethod.hybridime.ios"
    static let defaultVisibility = false

    private enum PreferenceError: Error {
        case containerUnavailable
        case invalidValue
    }

    private static func url() throws -> URL {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupIdentifier) else {
            throw PreferenceError.containerUnavailable
        }
        return container.appendingPathComponent("diagnostic-button", isDirectory: false)
    }

    static func read() throws -> Bool {
        let url = try url()
        do {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            switch try file.read(upToCount: 2) {
            case Data([0]): return false
            case Data([1]): return true
            default: throw PreferenceError.invalidValue
            }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return defaultVisibility
        }
    }

    // Only the containing app writes the setting.
    static func write(_ isVisible: Bool) throws {
        try Data([isVisible ? 1 : 0]).write(to: url(), options: .atomic)
    }
}
