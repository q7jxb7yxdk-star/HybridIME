import SwiftUI
import UIKit

struct ContentView: View {
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    header
                    instruction(
                        number: 1,
                        title: "加入鍵盤",
                        detail: "前往「設定」→「一般」→「鍵盤」→「鍵盤」→「新增鍵盤」，選擇 HybridIMEKeyboard。"
                    )
                    instruction(
                        number: 2,
                        title: "從剪貼簿貼上",
                        detail: linkingToSettings(
                            """
                            如要使用候選列的「貼上」功能，請前往「設定」→「一般」→「鍵盤」→「鍵盤」→「HybridIMEKeyboard」，開啟「允許完整取用」。剪貼簿有文字或網址時，鍵盤閒置的候選列才會顯示「貼上」。一般輸入及學習毋須開啟此權限。

                            如想持續允許剪貼簿預覽，請在「中英鍵盤」的系統設定頁，將「從其他 App 貼上」設為「允許」。此設定可隨時更改。
                            """,
                            linkText: "允許完整取用"
                        )
                    )
                    instruction(
                        number: 3,
                        title: "輸入倉頡碼",
                        detail: "點按英文字母後，從鍵盤上方的候選列直接選取中文字。已學習的智能候選會以藍色顯示，普通 Space 提交智能首選。"
                    )
                    instruction(
                        number: 4,
                        title: "輸出英文字",
                        detail: "Shift-Space：輸出英文字，不輸出對應倉頡字。"
                    )
                    instruction(
                        number: 5,
                        title: "取消聯想學習",
                        detail: "按 Shift，再點第一個藍色聯想候選，即可取消該項學習並更新候選。"
                    )
                    instruction(
                        number: 6,
                        title: "私隱與離線學習",
                        detail: "一般輸入及學習可離線使用，毋須「允許完整取用」。為改善候選排序而記錄的倉頡碼、已選候選及有限前文，只儲存在此裝置的鍵盤 extension 本機容器，不會傳送給開發者或第三方。刪除本 App（連同鍵盤 extension）會移除這些本機學習資料。"
                    )
                    instruction(
                        number: 7,
                        title: "系統限制",
                        detail: "密碼等安全文字欄位、電話／姓名電話鍵盤，以及停用第三方鍵盤的 App，會由 iOS 顯示系統鍵盤；這些情況無法使用 HybridIME。"
                    )
                    NavigationLink {
                        KeyboardDiagnosticsView()
                    } label: {
                        Label("鍵盤診斷", systemImage: "stethoscope")
                    }
                }
                .padding(24)
            }
            .navigationTitle("HybridIME")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: "keyboard")
                .font(.system(size: 42))
                .foregroundStyle(.tint)
            Text("中英混合倉頡鍵盤")
                .font(.title2.bold())
            Text("HybridIME 是支援智能候選及英文直接輸入的 iOS 倉頡鍵盤。")
                .foregroundStyle(.secondary)
        }
    }

    private func linkingToSettings(_ text: String, linkText: String) -> AttributedString {
        var detail = AttributedString(text)
        if let range = detail.range(of: linkText) {
            detail[range].link = URL(string: UIApplication.openSettingsURLString)
            detail[range].underlineStyle = .single
        }
        return detail
    }

    private func instruction(number: Int, title: String, detail: AttributedString) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text("\(number)")
                .font(.headline)
                .frame(width: 32, height: 32)
                .foregroundStyle(.white)
                .background(.tint, in: Circle())

            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.headline)
                Text(detail)
                    .font(.body)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

#Preview {
    ContentView()
}
