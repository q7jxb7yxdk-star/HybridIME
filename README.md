# HybridIME

HybridIME 是一套以 Swift 開發的中英混合倉頡五代輸入工具，同一個 Xcode 專案目前包含：

- macOS InputMethodKit 輸入法 `HybridIME`。
- iOS／iPadOS 主程式 `HybridIMEiOS`。
- 嵌入主程式的自訂鍵盤延伸功能 `HybridIMEKeyboard`。

輸入英文字母時，兩個輸入法都會同時把內容視為英文與倉頡碼，並提供倉頡字、雙向翻譯、聯想與本機智能候選。詞典隨應用程式提供，輸入和學習可離線運作。剪貼簿紀錄儲存在本機，並可選擇透過 Apple iCloud 同步。

> 狀態說明：本文件以目前 Git 工作樹為準。「已實作」表示原始碼已接入正常路徑，不等同已在本次任務完成實機驗證；實際驗證結果見[開發與驗證](#開發與驗證)。

## 功能

### 共同功能（已實作）

- 倉頡五代單字解碼，輸入一至五碼時列出完整碼以目前輸入開頭的單字候選；解碼器以明確迴圈依序去重，避免 Release 最佳化下遺失 prefix 結果。超過五碼仍可輸入英文。
- 以 Core Text 過濾目前系統字型無法正常顯示的候選字。
- CC-CEDICT 英文至繁體中文候選，以及倉頡中文至英文翻譯。
- 以游標前的連續中文做最長詞組翻譯查詢。
- 中英文聯想候選與連續中文學習。
- 同一完整倉頡碼內曾選字依使用次數、最近選擇與詞庫順序排列，學習資料只寫入本機 SQLite。兩平台的候選來源與呈現次序有所不同，詳見[基本輸入方式](#基本輸入方式)。
- 依中文／英文前文選擇全形或半形標點，並提供替代標點候選。兩平台的單引號鍵以 `‘` 為預設，候選依序為 `‘`、`'`、`` ` ``；雙引號鍵以 `“` 為預設，候選依序為 `“`、`"`。這兩組候選直接顯示字元，不加「半／全」標籤。
- 以隨附的唯讀 SQLite 詞庫查詢倉頡、雙語與聯想資料。

### macOS（已實作）

- 傳統 InputMethodKit `.app`，以背景程序建立 `IMKServer`。
- 在文字插入點附近顯示不搶焦點的候選視窗。
- 從選單列、浮動按鈕或 `Control + Shift + V` 開啟[剪貼簿面板](#剪貼簿)。
- ASCII 字母會立即插入宿主應用程式；輸入法追蹤該文字範圍，以便候選選取時安全替換。
- `Space` 輸出英文及空格；若第一項是已學習的中文候選則提交中文。
- `Shift + Space` 輸出原始英文、不附加空格，並記錄該選擇。
- `1`–`0` 選取候選區的對應項目；沒有對應候選時，數字會交回宿主應用程式。
- 倉頡或聯想候選以藍色顯示時，按住 Shift 再按該字對應的數字鍵（第 10 項為 `0`），取消該項學習並立即更新候選，不插入文字。只移除對應完整碼／聯想上下文的選取記錄；內建候選仍可能出現。標點不適用。
- `Return` 不選取候選，而是結束目前英文組字並交回宿主應用程式處理。
- Safari URL 欄的自動完成尾段相容處理涵蓋首字母接回及後續組字；選取候選時會連同該尾段一起安全替換。2026-10-25 補上首字母接回時允許選取尾段的條件，處理 `egi` 可能只解碼 `gi` 的問題；此修正已通過語法解析，尚待實際驗證。
- Safari 的 Google Sheets 支援單擊儲存格後直接輸入；2026-10-21 使用者已確認可輸入文字與數字。控制器會在符合瀏覽器起始輸入條件時傳遞首個原始字母或符號按鍵，確認宿主已插入後再接續字母組字或符號候選；符號流程為 2026-10-22 新增，尚待實際驗證。
- 未選取候選的直接英文使用半形標點；只有實際提交中文字後，後續標點才依中文上下文選用全形。
- `=` 在兩平台均預設插入半形 `=`，候選依序顯示 `半 =`、`≤`、`≥`、`全 ＝`；半／全標籤不會寫入文字。macOS 的 `=` 通常直接進入標點候選流程；符合瀏覽器起始輸入條件時，會先傳遞原始按鍵，確認已插入後才顯示候選。Google Sheets 等試算表的公式模式觸發仍需手動驗證。
- Command、Control、Option、滑鼠及系統輸入事件交回目前應用程式。

### iOS／iPadOS（已實作，已進行有限執行期驗證）

- UIKit 自訂鍵盤，包含字母、數字與符號頁面。
- 按住倉頡字根、數字或符號鍵時顯示原生式放大鍵帽；字根鍵帽同時呈現倉頡碼與英文字母，iPhone 橫向改為左右排列。
- iPad 在水平尺寸類別為 `regular` 且鍵盤寬度至少 700 點時使用 11 格寬版配置；扣除 iPadOS 額外提供的約 75 點系統輸入輔助列後，自訂內容在縱向使用 265 點、橫向使用 353 點，使整體可見高度分別貼近原生倉頡鍵盤的 340 點與 428 點。寬版的字母、數字與符號列以 50 點按鍵高度基準及同一字母鍵格位排版；Delete、Return、右 Shift 為 1.25 格，左 Shift、逗號與句號為一格，第二列採半格縮排及尾端補償。非寬版或浮動 iPad 的緊湊配置維持 260 點。
- iPhone 縱向與橫向的自訂鍵盤基本高度分別為 237 點與 204 點。橫向沿用緊湊版的 QWERTY、Shift、Delete 與底列位置，字母鍵並排顯示倉頡字根與英文字母。Shift／Delete、頁面鍵及 Return 依方向採用不同寬度。
- 寬版數字符號鍵同時顯示主要與替代符號；向下滑動至少 12 點且垂直位移大於水平位移時，會顯示替代符號預覽並輸入替代符號。
- 候選列、倉頡字根提示、大小寫與 Caps Lock。
- 鍵盤閒置時，候選列可顯示剪貼簿文字或網址的預覽；HTTP／HTTPS 網址顯示網域，點按預覽會貼上完整內容。
- 自製的離線英文／倉頡滑動輸入：單指從字母鍵開始，超過移動門檻後顯示軌跡，放開時辨識並直接上字。清楚符合完整倉頡碼時使用該碼的首選，否則使用通過系統英文拼字檢查的結果；聯想語料中的字串不直接視為英文詞典。Shift／Caps Lock 保留英文大小寫。功能鍵起滑與 VoiceOver 操作不會啟動此字母滑動辨識。
- 滑動 `dup`、途經 `duiop` 的路徑可辨識為「想」；途中滑過的共線字母不必全是倉頡字根；辨識亦比較轉折位置，避免 `u` 附近的小幅偏移變成英文 `dip`。已學習的英文詞須與該路徑吻合，不能只因鄰近就優先蓋過明確倉頡碼。滑動後按 Shift＋Space，可將剛輸出的字換成保留的原始滑過字母，例如 `duiop`，不附加空格。這是單次原文輸出，不會將路徑字母自動學成英文詞。
- 逐字輸入按倉頡解碼順序排列，例如沒有藍色首選時 `ujmrt` 由「豐」開始；滑動輸入另外保留重複字根與相近碼，例如 `mks` 的候選由「功、勁」開始。同碼已有有效學習首選時優先標藍並排列。`mmks` 的選字紀錄不會成為 `mks` 的首選。
- 倉頡或聯想候選以藍色顯示時，按 Shift 再點選該字即可取消該項學習，立即更新候選，不插入或替換文字；滑動上字後的藍色候選也支援。內建候選仍可能出現。
- 滑動上字後點選其他候選會替換剛輸出的文字；再點同一個字不會重複插入。替換前須核對文件識別碼、前後文、選取狀態與原字尾；暫定上字的中文序列學習延後至確認或繼續輸入，避免把被替換的字誤記成連續詞。
- 候選按鈕依文字自然寬度加左右各 6 點內距排列，間距 4 點，超出時可橫向捲動；滑動擴展候選不再以 8 字截斷。
- 候選列固定保留在鍵盤總高度之內；iPhone 縱向、iPhone 橫向及 iPad 寬版均由四列按鍵在剩餘高度內平均分配，空間不足時由按鍵列垂直壓縮，不因候選內容把鍵盤根視圖向上撐高。
- 點按已學習候選、翻譯、標點或聯想候選時替換已插入文字。
- 點按 Delete 刪除一個字元；長按 0.35 秒後會連續刪除，放開時停止。
- 在沒有組字時連按兩次 Space，第二擊會將第一個由鍵盤插入且仍位於游標前的空格換成句點；最近實際提交的非空白字元為中文時輸出 `。`，英文或無法判定時輸出 `.`，不保留空格。
- 長按 Space 後水平／垂直拖曳游標，並提供選取回饋。
- 鍵盤輸入、學習及診斷匯出均毋須「允許完整取用」。
- 為降低 Xcode 覆蓋安裝或系統重載已啟用鍵盤時的啟動工作，倉頡 decoder 與唯讀詞典會延後至首次輸入英文字母才建立；extension 消失時會清除暫存組字狀態。
- 緊湊版面只在 `needsInputModeSwitchKey` 要求時顯示自訂地球鍵，並使用 `handleInputModeList(from:with:)` 切換或長按選擇已啟用鍵盤；Face ID iPhone 已由系統在鍵盤下方提供地球鍵時不會重複顯示。
- iPhone 沒有自訂地球鍵時，底列為 `123／ABC`、`,`、填滿可用寬度的 Space、`.`、Return；左右控制鍵等寬，Space 位於中間。Return 一律顯示向左折返箭頭圖示；有自訂地球鍵時保留既有 fallback 底列。
- `123` 頁面的單引號與雙引號鍵帽分別顯示 `‘`、`“`；iPad 寬版保留向下輕掃輸入 `{`、`}`。
- 控制器明確設定 `hasDictationKey=false`，不宣告自訂聽寫鍵，讓 iOS／iPadOS 在允許時管理及顯示系統咪高峰；實際顯示仍取決於系統聽寫設定、裝置、版面及目前 App。
- 鍵盤根視圖保持透明，沿用 iOS 管理的鍵盤背景材質，讓內容區與系統地球／咪高峰區視覺一致。
- 鍵盤按鍵不強制採用個別宿主文字欄的 `keyboardAppearance`，而是繼承 iOS 提供給鍵盤 extension 的 Light／Dark trait，並在系統外觀切換時更新按鍵 configuration，避免同一系統外觀下因 App 而出現與原生鍵盤不同的鍵色。Dark 使用近黑面板與深灰鍵面，Light 使用淺灰面板、白色字元鍵與較深控制鍵；這些是以公開 UIKit 動態色彩貼近原生鍵盤的實作，並非私有系統材質。
- SwiftUI 主程式提供加入與使用鍵盤、離線本機學習及第三方鍵盤系統限制的說明。
- `HybridIMEKeyboard/PrivacyInfo.xcprivacy` 宣告不追蹤、不收集資料，以及 Shift 雙擊計時所需的 `SystemBootTime` 原因 `35F9.1`。

### iOS 鍵盤突然變成注音時

毋須連接 Mac 或開啟「允許完整取用」。主 App 的「鍵盤診斷」可開關候選列右側的「診斷」按鈕。開關預設關閉，重新叫出 HybridIME 後生效。隱藏按鈕時，鍵盤仍會在背景保存近期診斷。

1. 問題發生後，記下實際時間及使用中的 App。
2. 在備忘錄開啟空白筆記，叫出 HybridIME，點「診斷」。可按「剛才變成注音」標記按鈕按下的時間，此步驟可略過。
3. 點「插入診斷報告」，再由備忘錄分享筆記內容。

鍵盤在私有容器保留兩份各 32 KiB 的近期紀錄。若鍵盤已開啟「允許完整取用」並成功寫入共享紀錄，即使叫不出鍵盤，也可在主 App 的「鍵盤診斷」讀取及分享。診斷只記錄事件中繼資料。詳見[技術文件](TECHNICAL_DOCUMENTATION.md#ios-鍵盤切換診斷)。

## 剪貼簿

- **macOS**：在剪貼簿面板按「＋」輸入文字、網址或選擇圖片檔案。旁邊的按鈕可儲存目前的系統剪貼簿。按右鍵選「編輯」可以修改文字或替換圖片。
- **iPhone／iPad**：開啟「允許完整取用」後，在閒置鍵盤的候選列點剪貼簿圖示，再按「＋」。選「文字」輸入文字或網址。要加入圖片，先在通訊 App 或網頁複製圖片，再選「圖片」並點「貼上」。儲存後的預覽會按面板可用空間顯示完整圖片。要替換圖片，點項目的「⋯」→「編輯」，再貼上新圖片。
- 兩平台都可建立分類、移動及排序項目。未分類的「最近」最多保留十筆。手動儲存可在關閉「自動儲存剪貼簿」時使用。
- 「自動儲存剪貼簿」和「剪貼簿 iCloud 同步」預設關閉。iPhone／iPad 可在主 App 設定，macOS 可從選單列剪貼簿圖示的右鍵選單設定。開啟同步後，同一 Apple 帳戶可同步剪貼簿項目、分類與排序。

## 系統需求

| 項目 | 儲存庫宣告 |
| --- | --- |
| macOS 部署目標 | `27.0` |
| iOS／iPadOS 部署目標 | `26.0` |
| Swift 語言版本 | 建置設定為 `5.0` |
| Xcode | 使用能讀取 `object version 77` 並提供所需 macOS／iOS SDK 的 Xcode |
| 第三方套件 | 無 Swift Package、CocoaPods、Carthage、npm 或其他套件資訊清單／鎖定檔 |

應用程式執行期使用 Apple 平台框架及系統 SQLite3。剪貼簿圖片處理使用 ImageIO，iCloud 同步使用 CloudKit。

macOS 日常開發建置可停用程式碼簽署；要安裝並實際啟用輸入法，需有效的本機開發簽署。iOS 真機執行亦需使用自己的 Apple Development 團隊。專案目前含有擁有者專用的團隊設定，其他開發者應在 Xcode 的 Signing & Capabilities 選擇自己的團隊，不應沿用儲存庫中的值作為憑證。

## 取得與開啟專案

```sh
git clone <repository-url>
cd HybridIME
open HybridIME.xcodeproj
```

儲存庫不需要另外安裝套件相依項目，也沒有環境設定檔或執行期 API 金鑰。

Xcode 中可使用以下 scheme：

- `HybridIME`：macOS 輸入法。
- `HybridIMEiOS`：iOS／iPadOS 主程式，會同時建置並嵌入鍵盤延伸功能。
- `HybridIMEKeyboard`：獨立建置鍵盤延伸功能；通常由主程式的 scheme 驅動。

## 建置與執行

### macOS

在 Xcode 選擇 `HybridIME` scheme 與 `My Mac`。不簽署的命令列建置：

```sh
xcodebuild \
  -project HybridIME.xcodeproj \
  -scheme HybridIME \
  -configuration Debug \
  -destination 'generic/platform=macOS' \
  -derivedDataPath /tmp/HybridIME-macOS \
  CODE_SIGNING_ALLOWED=NO \
  build
```

要使用輸入法，需把已適當簽署的 `HybridIME.app` 放入 `~/Library/Input Methods/`，再從「系統設定 > 鍵盤 > 文字輸入」加入「中英混合輸入法」。建置成功只證明產物可建立，不證明已安裝的應用程式、LaunchServices 註冊或 InputMethodKit 端點正常。

本機 Debug 更新可在 Xcode 選 `HybridIME` scheme 與 `My Mac`，依序執行 Product > Run、Product > Stop，再把輸入來源切換至 ABC。於 Terminal 執行 `killall HybridIME 2>/dev/null || true` 後，將 Xcode `Build/Products/Debug/HybridIME.app` 複製至 `~/Library/Input Methods/`，替換已安裝的 App；建議先把舊 App 備份到該目錄之外。若 Finder 顯示 App 正在使用中，先確認 Xcode 已停止且已切換輸入來源，再結束 HybridIME 程序。複製後重新註冊並啟動：

```sh
APP="$HOME/Library/Input Methods/HybridIME.app"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP"
killall TextInputMenuAgent 2>/dev/null || true
open "$APP"
```

最後重新選取「中英混合輸入法」，在真實文字欄檢查所需功能。`~` 在引號內不會展開，Terminal 指令應使用 `$HOME`。此流程只供本機開發安裝，不等同 Developer ID 發行封存或公證。

若已安裝版本出現「已選取但沒有輸入反應」，請先檢查 `~/Library/Logs/DiagnosticReports/` 是否有新的 `HybridIME-*.ips`，再參閱[技術文件的 InputMethodKit 診斷](TECHNICAL_DOCUMENTATION.md#macos-inputmethodkit-生命週期)，檢查註冊與 XPC endpoint。

macOS 控制器會以 `IMKTextInput.insertText` 直接插入並自行追蹤可替換範圍，不以 InputMethodKit marked text 保存字母組字。狀態清理不會呼叫 `updateComposition()`；`composedString(_:)` 只保留作為 InputMethodKit 協定介面，並明確回傳 `NSString`。

瀏覽器起始輸入另有原始按鍵傳遞流程，讓尚未編輯的儲存格有機會進入編輯模式。Safari 的 Google Sheets 文字與數字輸入已由使用者確認；新增的符號首鍵流程會沿用已插入的原始符號，避免重複送字，只有回讀文字與游標均吻合時才顯示候選。符號輸入與候選切換、中文候選替換、其他瀏覽器及 `=` 公式模式仍需分別驗證。

#### macOS 輸入診斷

在 macOS「主控台」（Console）選取本機、開始串流，再按類別篩選。

- **`InputSourceDiagnostic`** 自動記錄輸入來源切換前後的 ID、前景 App，以及 HybridIME 控制器的啟用與停用。可先切換 `HybridIME → U.S. → HybridIME` 驗證記錄。
- **`CangjieDiagnostic`** 用於追蹤倉頡首碼遺漏。選取 HybridIME 後，在輸入選單勾選「詳細倉頡診斷（記錄字根及候選）」，再以 `hqi`（竹手戈）等測試組合重現。詳細記錄預設關閉，重啟 HybridIME 會關閉，亦可在選單手動關閉。重現期間宜使用測試文字，因日誌會保留送進組字的英文字母及候選。

詳見[技術文件的 macOS 輸入診斷](TECHNICAL_DOCUMENTATION.md#macos-輸入診斷)。

### iOS／iPadOS

在 Xcode 選擇 `HybridIMEiOS` scheme 與模擬器或已簽署的裝置。模擬器命令列建置：

```sh
xcodebuild \
  -project HybridIME.xcodeproj \
  -scheme HybridIMEiOS \
  -configuration Debug \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath /tmp/HybridIME-iOS \
  CODE_SIGNING_ALLOWED=NO \
  build
```

安裝主程式後，前往「設定 > 一般 > 鍵盤 > 鍵盤 > 新增鍵盤」，選擇 `HybridIMEKeyboard`。若 HybridIME 底列顯示地球鍵，點按可切換鍵盤，長按可選擇已啟用的鍵盤；Face ID iPhone 則可使用鍵盤下方由系統提供的地球鍵。

使用剪貼簿面板及候選列的快速貼上功能前，請在 `HybridIMEKeyboard` 的設定開啟「允許完整取用」。主 App 的說明連結會開啟「中英鍵盤」的系統設定頁，可在該頁調整「從其他 App 貼上」。剪貼簿有文字或網址但未能取得預覽時，候選列會提供「貼上」按鈕。

## 基本輸入方式

macOS 輸入 `vnd` 時會立即在宿主應用程式顯示該字母，候選區顯示 `1 好`；按 `1` 會把已輸入字母替換成「好」。`Return` 不會選取候選，而會交回宿主執行換行、送出或前往網址等原有動作。未選候選的 `www.` 保持英文及半形句點；候選區即使存在中文字，也不會自行改變英文或標點。iOS 同樣會先透過 `UITextDocumentProxy` 把鍵入字母插入宿主應用程式，點選候選後再刪除該字碼並插入候選。

macOS 一般候選次序為：

1. 完整碼以目前輸入開頭的倉頡中文候選；目前輸入的完整碼優先，其餘按完整碼長度、碼字典序排列，同一完整碼內才依學習次數及最近使用排序。單碼字根固定第一；二至三碼的純 descendant prefix 在沒有已學習候選時保留首字根 fallback。四碼或以上不加入首字根。
2. 倉頡候選的中譯英結果。
3. 完整英文詞的繁體中文翻譯。

macOS 完全沒有倉頡完整碼或 descendant 的英文只顯示英中字典候選；例如 `good` 不會加入 `g` 的「土」或「土」的英譯。四碼或以上不會加入首字根；例如完整碼 `qwlj` 由「擇」開始，純 descendant prefix `mrko` 的倉頡候選只有「硤」。

iOS／iPadOS 的逐字候選與中文滑動替換候選共用生成入口，依輸入模式排列：精確倉頡碼候選先顯示，其次是完整英文字典命中，再列其餘倉頡候選及相關翻譯；例如未有學習時 `hey` 先列「冬、处、哎喲、喂、嘿、噲、欸……」。逐字模式使用倉頡解碼順序，滑動模式另外擴展重複字根與合理相近路徑，再加入相關翻譯。滑動的兩至五碼可擴展幾何候選；其他輸入沿用有上限的 prefix／字典路徑。候選會去重並過濾無法顯示的字，滑動列表保留已上字文字供替換或取消學習。

iOS 的藍色首選以目前輸入碼的精確學習紀錄及有效同碼候選判定，不只核對幾何推測的第一字。例如逐字輸入 `toog`、點選「難」，再輸入 `toog` 時可將「難」設為藍色首選。字典選字目前不寫成倉頡選字學習；滑動後的替換只在實際手動選字時記錄該候選的真正倉頡碼。英文滑動上字後仍使用既有聯想流程。

標準倉頡鍵位：

```text
a 日  b 月  c 金  d 木  e 水  f 火  g 土
h 竹  i 戈  j 十  k 大  l 中  m 一  n 弓
o 人  p 心  q 手  r 口  s 尸  t 廿  u 山
v 女  w 田  x 難  y 卜  z 重
```

## 專案結構

```text
HybridIME/                 macOS InputMethodKit 建置目標與可更新的字典／聯想來源 TSV
HybridIMEKeyboard/         iOS 自訂鍵盤、兩平台共用的隨附 SQLite 詞庫及鍵盤資源
HybridIMEiOS/              iOS／iPadOS 主程式與設定說明介面
HybridIMEiOSShared/        共用剪貼簿儲存、CloudKit 同步及 iOS 診斷儲存
HybridIME.xcodeproj/       建置目標、建置設定與 schemes
Scripts/                   資料生成、SQLite 驗證、獨立測試及發佈工具
README.md                  開發者入口與執行方式
TECHNICAL_DOCUMENTATION.md 架構、資料流、設定、測試及維護細節
Info.plist                 macOS InputMethodKit 套件設定
```

## 開發與驗證

儲存庫沒有 XCTest／UI 測試建置目標、格式化工具、程式碼檢查工具或 CI。`Scripts/` 下的測試是以 `swiftc` 編譯執行的離線測試工具；其存在只代表相關範圍已有測試，不代表任何版本的工作樹都已通過。

`Scripts/check_swipe_decoder.swift` 提供 57 項獨立幾何與中英文選擇檢查，涵蓋英文重複字母、倉頡路徑、途中滑過字母、座標抖動與無效輸入。這些檢查不涵蓋 UIKit 手勢、字型、候選排版或真機準確度。本次滑動與首選修正沒有執行 Xcode Build/Test、模擬器或裝置驗證，仍由使用者手動完成。

靜態詞庫的一致性驗證會以唯讀方式開啟 SQLite，將雙語與聯想資料逐列比對其來源；`cangjie` 是固定的 SQLite canonical source，不會由工具重建：

```sh
swiftc -parse-as-library -module-cache-path /tmp/hybridime-module-cache-verify \
  Scripts/verify_static_lexicon.swift -lsqlite3 -o /tmp/hybridime-verify-static
/tmp/hybridime-verify-static
```

更新器只會在單一 SQLite transaction 中重新寫入 `association` 與 `bilingual`，並更新 `LexiconData` 的授權／聲明；它會在開始前驗證固定的 `cangjie` 表，絕不 drop、重建或修改它：

```sh
swiftc -parse-as-library -module-cache-path /tmp/hybridime-module-cache-update \
  Scripts/update_static_lexicon.swift -lsqlite3 -o /tmp/hybridime-update-static
/tmp/hybridime-update-static
```

實際驗證結果記錄在[技術文件的測試章節](TECHNICAL_DOCUMENTATION.md#12-測試)。本機 Developer ID 簽署與 macOS 安裝驗證會和一般建置、真實文字輸入、公證及發佈結果分開記錄。

### macOS GitHub Release

發行前須讓 Xcode macOS target 與 `Scripts/release.sh` 的版本、組建編號及部署目標一致。專案目前設定為 `1.6.1`／`20261219`／macOS `27.0`，腳本仍要求 `1.5.1`／`20261021`／macOS `26.0`，目前前置檢查會停止發行流程。可先檢查腳本語法：

```zsh
zsh -n ~/Documents/Xcode/HybridIME/Scripts/release.sh
```

沒有輸出並返回提示符號代表語法檢查通過。準備正式建置與公證時，再執行：

```zsh
GIT_PAGER=cat zsh ~/Documents/Xcode/HybridIME/Scripts/release.sh
```

腳本會自行切換到專案根目錄；`GIT_PAGER=cat` 避免前置 Git 檢查進入分頁器。預設公證設定檔為 `sunny-notary-WX793X49GJ`，可透過 `HYBRIDIME_NOTARY_PROFILE` 覆寫；本機必須已有有效的 Keychain 公證設定及 Developer ID Application 憑證。設定檔名稱不是密碼。

完整流程包含 Debug／Release build、靜態分析、Developer ID archive、App 與 DMG 簽署／公證／Staple、Gatekeeper 與掛載後內容驗證，以及 SHA-256。只有最後顯示 `Release artifacts are ready:` 才表示整個腳本成功。成品位於 `/private/tmp/HybridIME-v<版本>.*`，應另存 DMG 與 `.sha256.txt` 到固定位置。

完成手動功能驗證，並確認所有發行變更已 Commit／Push、版本 tag 對應該次建置輸入後，再到 GitHub 建立 Release、上傳 DMG 與 checksum，儲存草稿檢查後公開。腳本不會自動 Commit、建立 tag 或發佈 GitHub Release；tag 也不會包含未提交變更。2026-10-21 的 macOS 發行成品驗證紀錄見技術文件；真實文字輸入與公開下載仍須分別驗證。

## 已知限制

- SQLite 執行期與學習資料庫的發佈／安裝後行為必須以本次建置結果及後續實機測試分開判斷。
- 舊版 `UserDefaults` 學習鍵值沒有遷移到 SQLite 的程式；現有學習可能不會延續。
- macOS 建置目標未啟用 App Sandbox；學習資料庫沒有額外加密，也沒有清除學習資料的設定介面。
- Apple 沒有公開 macOS 內建倉頡解碼 API，碼表與候選次序不能保證完全一致。
- macOS 候選視窗最多顯示十項，沒有翻頁；候選位置與中文詞組替換依賴宿主應用程式正確實作文字輸入 API。
- iOS 先插入英文字碼再刪除替換；若宿主應用程式不提供足夠前後文、游標已移動或文字已改變，防護條件會拒絕替換。
- 滑動的共線字根與重複字根可能形成相同軌跡，須依候選替換處理歧義；英文結果由隨附聯想資料產生，再經系統英文拼字詞彙過濾，仍存在缺詞且取決於裝置支援的英文詞彙。原始滑過字母按字母鍵中心區辨識，並不代表能推定重複字母次數。手勢門檻、候選捲動、記憶體及延遲仍需真機驗證，不能由離線幾何結果推定。
- iOS 緊湊版面依 `needsInputModeSwitchKey` 決定是否提供自訂地球鍵；系統地球鍵與自訂地球鍵在各種裝置、方向及多鍵盤組合下的實際顯示仍需持續實機驗證。
- 已啟用 HybridIME 時以 Xcode 覆蓋安裝後的 keyboard extension 終止／重載行為尚未完成實機驗證；應以 `HybridIMEKeyboard`、`keyboardd` 與 `extensionkitd` 的 crash／Console 診斷，分辨系統重載與延伸功能問題。
- iPhone 的按鍵比例、字根／英文標籤與地球鍵在不同裝置、方向及宿主 App 的實際顯示仍需實機驗證。
- iPad 寬版配置、原生式按鍵格線、Light／Dark 外觀、替代符號下滑門檻與預覽在不同裝置、方向及應用程式內的視覺與操作行為仍需模擬器／實機驗證。
- 第三方鍵盤在安全文字欄位、電話／姓名電話鍵盤或宿主應用程式禁用延伸功能時會由系統鍵盤取代；本次未做裝置／多應用程式相容性驗證。
- 剪貼簿跨 App 授權、圖片貼上及預覽尺寸、macOS 面板點擊與工具提示、跨裝置 iCloud 同步均需實機驗證。
- `Scripts/release.sh` 的前置檢查會讀取 `HybridIME` macOS scheme 的 Debug／Release 已解析建置設定，並硬性要求版本 `1.5.1`、組建編號 `20261021` 與部署目標 `26.0`。前置檢查通過本身不代表後續簽署、公證或公開發佈已完成。
- 儲存庫沒有自動測試建置目標、CI、效能量測或記憶體預算迴歸測試。

## 授權

儲存庫沒有找到涵蓋整個專案的 `LICENSE`，因此不能推斷 HybridIME 原始碼的再利用授權。

第三方資料的授權與歸屬分別位於：

- `HybridIME/CangjieData/LICENSE-Rime-Cangjie.txt` 與 `HybridIME/CangjieData/NOTICE.txt`。
- `HybridIME/DictionaryData/LICENSE-CC-CEDICT.txt` 與 `HybridIME/DictionaryData/NOTICE-CC-CEDICT.txt`。
- `HybridIME/AssociationData/LICENSE-Rime-Essay.txt`、`HybridIME/AssociationData/NOTICE-Rime-Essay.txt` 與 `HybridIME/AssociationData/NOTICE-Tatoeba-CC0.txt`。
- `HybridIMEKeyboard/LexiconData/` 內隨附 SQLite 一併提供 Rime Cangjie、CC-CEDICT、Rime Essay 與 Tatoeba 的對應授權／聲明文件。

詳細實作請參閱 [TECHNICAL_DOCUMENTATION.md](TECHNICAL_DOCUMENTATION.md)。
