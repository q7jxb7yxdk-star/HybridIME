import BackgroundTasks
import CloudKit
import Foundation
import Observation

@MainActor
@Observable
final class ClipboardCloudSync {
    static let backgroundTaskID = "com.sunny.inputmethod.hybridime.ios.clipboard-refresh"

    private(set) var enabled = false
    private(set) var lastSync: Date?
    private(set) var isSyncing = false
    private(set) var status: String?

    @ObservationIgnored private lazy var session = ClipboardCloudSession()

    init() {
        reloadSettings()
    }

    func setEnabled(_ enabled: Bool) async {
        do {
            if enabled {
                let account = try await session.accountID()
                try ClipboardHistory.enableCloudSync(account: account)
            } else {
                try ClipboardHistory.disableCloudSync()
                BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.backgroundTaskID)
            }
            reloadSettings()
            status = nil
            if enabled { await synchronize() }
        } catch {
            reloadSettings()
            status = message(for: error)
        }
    }

    func synchronize() async {
        guard enabled, !isSyncing else { return }
        isSyncing = true
        status = nil
        defer {
            isSyncing = false
            reloadSettings()
            if enabled { scheduleBackgroundRefresh() }
        }
        do {
            try await session.synchronize()
        } catch is CancellationError {
            return
        } catch where Self.isDifferentAccount(error) {
            try? ClipboardHistory.disableCloudSync()
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.backgroundTaskID)
            status = message(for: error)
        } catch ClipboardHistory.StoreError.cloudDisabled {
            return
        } catch {
            status = message(for: error)
        }
    }

    private func reloadSettings() {
        guard let settings = try? ClipboardHistory.cloudSettings() else { return }
        enabled = settings.enabled
        lastSync = settings.lastSync
    }

    private func scheduleBackgroundRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: Self.backgroundTaskID)
        request.earliestBeginDate = Date().addingTimeInterval(15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    private static func isDifferentAccount(_ error: Error) -> Bool {
        if case ClipboardHistory.StoreError.differentCloudAccount = error { return true }
        if case ClipboardCloudTransport.TransportError.accountChanged = error { return true }
        return false
    }

    private func message(for error: Error) -> String {
        switch error {
        case ClipboardHistory.StoreError.differentCloudAccount, ClipboardCloudTransport.TransportError.accountChanged:
            return "目前的 Apple 帳戶與原先同步的帳戶不同。請切回原先的帳戶再同步。"
        case let cloudError as CKError where cloudError.code == .notAuthenticated:
            return "請先在系統設定登入 iCloud。"
        case let cloudError as CKError where cloudError.code == .networkUnavailable || cloudError.code == .networkFailure:
            return "無法連接 iCloud，請稍後再試。"
        case let cloudError as CKError where cloudError.code == .quotaExceeded:
            return "iCloud 儲存空間不足。"
        case let cloudError as CKError where cloudError.code == .badContainer || cloudError.code == .missingEntitlement:
            return "目前版本的 iCloud 同步尚未完成設定。"
        default:
            return "未能完成剪貼簿同步，請稍後再試。"
        }
    }
}
