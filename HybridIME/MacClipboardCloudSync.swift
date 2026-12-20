import CloudKit
import Foundation

@MainActor
final class MacClipboardCloudSync: NSObject {
    private let history: MacClipboardHistory
    private lazy var session = ClipboardCloudSession()
    private var syncTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var isEnabling = false
    private var panelIsOpen = false
    private var needsFollowUp = false
    private var pendingCategorizedTextRestore = false
    private var showsResult = false

    private(set) var enabled = false
    private(set) var lastSync: Date?

    init(history: MacClipboardHistory) {
        self.history = history
        super.init()
        refreshSettings()
        NotificationCenter.default.addObserver(self, selector: #selector(accountDidChange), name: .CKAccountChanged, object: nil)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        syncTask?.cancel()
        refreshTask?.cancel()
    }

    func setEnabled(_ enabled: Bool) async {
        do {
            if enabled {
                guard !isEnabling else { return }
                isEnabling = true
                defer { isEnabling = false }
                let account = try await session.accountID()
                try ClipboardHistory.enableCloudSync(account: account)
                refreshSettings()
                startPanelRefresh()
                requestSync(showResult: true)
            } else {
                try ClipboardHistory.disableCloudSync()
                refreshSettings()
                stopPanelRefresh()
                needsFollowUp = false
                pendingCategorizedTextRestore = false
                showsResult = false
                syncTask?.cancel()
                history.cloudStatus = nil
            }
        } catch {
            refreshSettings()
            history.cloudStatus = message(for: error)
        }
    }

    func panelDidOpen() {
        panelIsOpen = true
        startPanelRefresh()
        requestSync()
    }

    func panelDidClose() {
        panelIsOpen = false
        stopPanelRefresh()
    }

    func requestSync(
        afterLocalChange: Bool = false, showResult: Bool = false, restoringMissingCategorizedText: Bool = false
    ) {
        guard enabled else { return }

        if showResult {
            showsResult = true
            history.cloudStatus = "正在同步剪貼簿…"
        }
        if restoringMissingCategorizedText { pendingCategorizedTextRestore = true }
        if let syncTask {
            if afterLocalChange || restoringMissingCategorizedText || syncTask.isCancelled { needsFollowUp = true }
            return
        }

        let restoreCategorizedText = pendingCategorizedTextRestore
        pendingCategorizedTextRestore = false
        syncTask = Task { @MainActor [weak self] in
            await self?.synchronize(restoringMissingCategorizedText: restoreCategorizedText)
        }
    }

    private func synchronize(restoringMissingCategorizedText: Bool) async {
        defer {
            syncTask = nil
            refreshSettings()
            if needsFollowUp {
                needsFollowUp = false
                requestSync()
            }
        }
        do {
            try await session.synchronize(restoringMissingCategorizedText: restoringMissingCategorizedText)
            guard !Task.isCancelled else { return }
            history.refresh()
            guard !pendingCategorizedTextRestore else { return }
            history.cloudStatus = showsResult ? "剪貼簿已同步。" : nil
            showsResult = false
        } catch is CancellationError {
            return
        } catch ClipboardHistory.StoreError.cloudDisabled {
            return
        } catch where Self.isDifferentAccount(error) {
            try? ClipboardHistory.disableCloudSync()
            stopPanelRefresh()
            pendingCategorizedTextRestore = false
            showsResult = false
            history.cloudStatus = message(for: error)
        } catch {
            guard !pendingCategorizedTextRestore else { return }
            showsResult = false
            history.cloudStatus = message(for: error)
        }
    }

    private func startPanelRefresh() {
        guard enabled, panelIsOpen, refreshTask == nil else { return }
        refreshTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(5)) }
                catch { return }
                guard !Task.isCancelled, let self else { return }
                self.requestSync()
            }
        }
    }

    private func stopPanelRefresh() {
        refreshTask?.cancel()
        refreshTask = nil
    }

    private func refreshSettings() {
        guard let settings = try? ClipboardHistory.cloudSettings() else { return }
        enabled = settings.enabled
        lastSync = settings.lastSync
    }

    @objc nonisolated private func accountDidChange() {
        Task { @MainActor [weak self] in
            self?.requestSync(afterLocalChange: true)
        }
    }

    private static func isDifferentAccount(_ error: Error) -> Bool {
        if case ClipboardHistory.StoreError.differentCloudAccount = error { return true }
        if case ClipboardCloudTransport.TransportError.accountChanged = error { return true }
        return false
    }

    private func message(for error: Error) -> String {
        switch error {
        case ClipboardHistory.StoreError.differentCloudAccount, ClipboardCloudTransport.TransportError.accountChanged:
            return "Apple 帳戶已變更，請切回原先的帳戶再同步。"
        case let error as CKError where error.code == .notAuthenticated:
            return "請先在系統設定登入 iCloud。"
        case let error as CKError where error.code == .badContainer || error.code == .missingEntitlement:
            return "這個版本的 iCloud 同步尚未完成設定。"
        case let error as CKError where error.code == .networkFailure || error.code == .networkUnavailable:
            return "無法連接 iCloud，請稍後再試。"
        case let error as CKError where error.code == .quotaExceeded:
            return "iCloud 儲存空間不足。"
        default:
            return "無法完成剪貼簿同步，請稍後再試。"
        }
    }
}
