import SwiftUI

struct KeyboardDiagnosticsView: View {
    @State private var showsButton: Bool?
    @State private var errorMessage: String?
    @State private var report: String?
    @State private var isLoadingReport = false
    @State private var didLoadReport = false

    var body: some View {
        Form {
            Section {
                Toggle("顯示鍵盤診斷按鈕", isOn: Binding(
                    get: { showsButton ?? KeyboardDiagnosticPreference.defaultVisibility },
                    set: { saveVisibility($0) }
                ))
                .disabled(showsButton == nil)
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.secondary)
                }
            } footer: {
                Text("重新叫出 HybridIME 鍵盤後生效。關閉只會隱藏按鈕，鍵盤仍會在本機保留最近的診斷。毋須允許完整取用。")
            }

            Section {
                if let report {
                    ShareLink(item: report) {
                        Label("分享鍵盤診斷", systemImage: "square.and.arrow.up")
                    }
                    .disabled(isLoadingReport)
                } else if didLoadReport && !isLoadingReport {
                    Text("目前沒有可供主程式匯出的共享紀錄。")
                        .foregroundStyle(.secondary)
                }
                Button("讀取最新紀錄") {
                    Task { await loadReport() }
                }
                .disabled(isLoadingReport)
                if isLoadingReport { ProgressView() }
            } header: {
                Text("匯出報告")
            } footer: {
                Text("鍵盤獲允許完整取用並寫入共享紀錄後，即使叫不出鍵盤，也可在這裡分享。鍵盤內的診斷仍可標記問題並將本機報告插入筆記。")
            }
        }
        .navigationTitle("鍵盤診斷")
        .task {
            let value = await Task.detached(priority: .utility) {
                try? KeyboardDiagnosticPreference.read()
            }.value
            guard !Task.isCancelled else { return }
            showsButton = value
            errorMessage = value == nil ? "暫時無法讀取鍵盤設定。" : nil
        }
        .task { await loadReport() }
    }

    private func loadReport() async {
        guard !isLoadingReport else { return }
        isLoadingReport = true
        defer { isLoadingReport = false }
        let latest = await KeyboardDiagnosticStore.shared.sharedReport()
        guard !Task.isCancelled else { return }
        report = latest
        didLoadReport = true
    }

    private func saveVisibility(_ isVisible: Bool) {
        do {
            try KeyboardDiagnosticPreference.write(isVisible)
            showsButton = isVisible
            errorMessage = nil
        } catch {
            errorMessage = "未能儲存設定，請再試一次。"
        }
    }
}
