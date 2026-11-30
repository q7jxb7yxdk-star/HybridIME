import SwiftUI

struct KeyboardDiagnosticsView: View {
    @State private var showsButton: Bool?
    @State private var errorMessage: String?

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

            Section("匯出報告") {
                Text("在備忘錄開啟空白筆記，叫出 HybridIME，點候選列的「診斷」。可標記問題，再將報告插入筆記並分享。")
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
