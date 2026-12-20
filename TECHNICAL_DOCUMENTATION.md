# HybridIME 技術文件

本文件描述目前工作樹中的實際原始碼、Xcode 設定與資料資產。它不以舊版發行結果、檔名推測或先前實機結果代替本次證據。

狀態用語：

- **已實作**：原始碼已存在並接入正常執行路徑。
- **已有測試涵蓋**：儲存庫有相應的測試工具，但不表示本次已執行。
- **本次工作已驗證**：本次文件工作確實執行並成功完成驗證。
- **尚未經外部驗證**：需要安裝、真實文字用戶端、模擬器／裝置、憑證或外部系統才能確認。
- **實驗性／未啟用**：存在，但目前不能作為正常保證路徑。
- **規劃中／尚未實作**：只有合理的擴充點，尚未實作。

## 1. 系統概覽

HybridIME 在一個 Xcode 專案中提供兩套平台配接器：

- macOS `HybridIME`：經典的 InputMethodKit 應用程式，`IMKInputController` 接收事件並用 `IMKTextInput` 更新宿主應用程式。
- iOS／iPadOS `HybridIMEKeyboard`：`UIInputViewController` 鍵盤延伸功能，以 `UITextDocumentProxy` 插入、刪除與移動游標；由 SwiftUI 宿主應用程式 `HybridIMEiOS` 嵌入。

兩平台各有自己的控制器、詞典包裝層、聯想邏輯與學習儲存庫，使用同一份生成後的 SQLite 詞彙資產。剪貼簿儲存與 CloudKit 同步的原始碼由各建置目標共用 `HybridIMEiOSShared/`。

一般輸入與學習可離線運作：

1. 以隨附的唯讀 SQLite 查詢倉頡、雙語與聯想資料。
2. 由平台控制器管理組字狀態、候選及宿主文字替換。
3. 把使用者選擇寫入建置目標容器的本機 SQLite 學習資料庫。

啟用剪貼簿同步後，程式會使用 Apple CloudKit 私人資料庫。輸入與學習沒有自有帳戶、後端或遙測服務。

## 2. 架構

```mermaid
flowchart LR
    subgraph staticSources["靜態來源"]
        T[CC-CEDICT / Rime Essay / Tatoeba TSV]
        B[update_static_lexicon.swift]
        L[(hybridime-lexicon.sqlite3)]
        T --> B --> L
        L -.驗證固定 cangjie.-> B
    end

    subgraph macOS
        IMK[IMKServer + InputMethodController]
        MC[CangjieDecoder / StaticLexicon]
        MW[(UserLearningStore SQLite)]
        MP[CandidateWindowController]
        L --> MC
        MC --> IMK
        MW <--> IMK
        IMK --> MP
        IMK -->|IMKTextInput| MH[宿主應用程式]
    end

    subgraph iOS
        KVC[KeyboardViewController]
        IC[CangjieDecoder / OfflineLexicon]
        IW[(KeyboardUserLearningStore SQLite)]
        L --> IC
        IC --> KVC
        IW <--> KVC
        KVC -->|UITextDocumentProxy| IH[宿主應用程式]
    end
```

### 依賴方向

- 平台控制器擁有生命週期與組字狀態。
- 解碼器／詞彙／聯想／排序器不會呼叫 UI 程式碼。
- 候選 UI 使用控制器產生的呈現資料。
- 學習儲存庫負責 SQLite 結構與持久化；儲存庫無法使用時，呼叫端會收到空結果。
- 更新腳本讀取雙語／聯想來源並更新已納入儲存庫的執行期資產；執行期絕不讀取原始 CC-CEDICT 或聯想 TSV，倉頡則只讀取 SQLite canonical table。

沒有相依性注入框架。macOS `InputResources` 與 iOS 控制器屬性充當組字根。正式執行使用共用的單例學習儲存庫；接受資料庫 URL 的初始化器支援獨立測試。

## 3. 專案結構

| 路徑 | 職責 |
| --- | --- |
| `HybridIME/HybridIMEApp.swift` | macOS `NSApplication` 入口、`IMKServer`、共用資源預載入 |
| `HybridIME/InputMethodController.swift` | macOS 事件狀態機、候選、提交、標點與聯想 |
| `HybridIME/CandidateWindowController.swift` | 不啟用的 macOS 候選面板與插入點定位 |
| `HybridIME/MacClipboardWindowController.swift`、`MacClipboardPanelView.swift`、`MacClipboardHistory.swift` | macOS 剪貼簿面板、工具提示、貼上目標與系統剪貼簿存取 |
| `HybridIME/CangjieDecoder.swift` | macOS SQLite 倉頡查詢與字形過濾器 |
| `HybridIME/StaticLexicon.swift` | macOS 唯讀 SQLite 倉頡／雙語／聯想查詢 |
| `HybridIME/BilingualDictionary.swift` | macOS 雙語詞彙查詢的領域包裝層 |
| `HybridIME/AssociationDictionary.swift` | macOS 靜態與學習聯想的合併／排序 |
| `HybridIME/SmartCandidateRanker.swift` | macOS 依使用次數、最近時間與詞庫順序排列智慧候選 |
| `HybridIME/UserLearningStore.swift` | macOS 可寫入的 SQLite 學習結構 |
| `HybridIMEKeyboard/KeyboardViewController.swift` | iOS 鍵盤 UI、文字代理操作與組字狀態 |
| `HybridIMEKeyboard/ClipboardHistoryPanel.swift`、`ClipboardCategoryDraft.swift` | 鍵盤剪貼簿面板、圖片匯入及本機文字草稿 |
| `HybridIMEiOSShared/ClipboardHistory.swift`、`ClipboardCloudSession.swift`、`ClipboardCloudTransport.swift` | 共用持久化、同步合併及 CloudKit 傳輸 |
| `HybridIMEiOSShared/KeyboardDiagnosticStore.swift` | iOS 鍵盤私有與 App Group 診斷紀錄 |
| `HybridIMEKeyboard/SwipeInputGestureRecognizer.swift` | 單指字母滑動門檻、軌跡取樣、取消與點按共存 |
| `HybridIMEKeyboard/SwipePathDecoder.swift` | 無 UIKit 相依的英文／倉頡幾何路徑比對 |
| `HybridIMEKeyboard/OfflineLexicon.swift` | iOS 具有限制快取的唯讀 SQLite 倉頡／雙語／聯想查詢 |
| `HybridIMEKeyboard/KeyboardAssociationDictionary.swift` | iOS 聯想合併／排序 |
| `HybridIMEKeyboard/SmartCandidateRanker.swift` | iOS 依使用次數、最近時間與詞庫順序排列智慧候選 |
| `HybridIMEKeyboard/KeyboardUserLearningStore.swift` | iOS 可寫入的 SQLite 學習結構 |
| `HybridIMEKeyboard/PunctuationStrategy.swift` | iOS 標點定義、上下文與顯示標籤 |
| `HybridIMEKeyboard/PrivacyInfo.xcprivacy` | 鍵盤延伸功能隱私權資訊清單：不追蹤／無收集資料，以及 SystemBootTime 理由 `35F9.1` |
| `HybridIMEiOS/ContentView.swift` | 宿主應用程式設定、離線本機學習與第三方鍵盤系統限制說明 |
| `HybridIME/CangjieData/` | 保留的倉頡變更記錄、授權與聲明；不含可重建資料 |
| `HybridIME/DictionaryData/` | 用於產生 SQLite 的 CC-CEDICT 來源索引、覆寫項目、授權與聲明 |
| `HybridIME/AssociationData/` | 中文／英文聯想來源索引、授權與聲明 |
| `HybridIMEKeyboard/LexiconData/` | 鍵盤延伸功能使用的隨附 SQLite 詞彙與複製的聲明 |
| `Scripts/` | 資料集建置器、驗證器、獨立測試與發行工具 |

專案使用 Xcode 檔案系統同步群組。macOS 建置目標明確排除原始詞典／聯想 TSV 資源，並明確包含 `HybridIMEKeyboard/LexiconData/hybridime-lexicon.sqlite3`；因此兩個平台建置目標都使用儲存庫中同一份生成的詞彙檔案，且不封裝可重建的資料 TSV。

## 4. 資料流程

### 靜態資料產生

`Scripts/build_cedict_index.swift`、`Scripts/build_chinese_associations.swift` 與 `Scripts/build_english_associations.swift` 產生來源 TSV 索引。`Scripts/update_static_lexicon.swift` 會：

1. 先驗證既有 SQLite 的完整性、`user_version=2`、固定表次序 `cangjie → association → bilingual`，以及 `cangjie` 的結構、33,318 筆資料、36,862 個候選與固定內容指紋。
2. 只在 transaction 中清除並重新寫入 `association(language, key, candidates)` 與 `bilingual(direction, key, candidates)`；絕不 drop、重建或修改 `cangjie`。
3. 將英文鍵值正規化為小寫，保留來源候選順序，並套用 `HybridIME/DictionaryData/dictionary-overrides.tsv` 的 `add-e`、`add-z`、`replace-e`、`replace-z` 操作。
4. 將 Rime Cangjie、CC-CEDICT、Rime Essay 與 Tatoeba 的授權／聲明更新至 `LexiconData/`。

`cangjie` 的唯一且固定來源是 `HybridIMEKeyboard/LexiconData/hybridime-lexicon.sqlite3` 內的二進位 SQLite 表；不再有可重建它的 TSV／YAML 或建置工具。`Scripts/verify_static_lexicon.swift` 唯讀開啟該資料庫，驗證固定結構和列數，並完整比對 `association`、`bilingual` 與其來源。

目前已納入儲存庫的資料庫回報 177,576 個雙語資料列與 244,887 個聯想資料列。這些數量是儲存庫快照，不是服務狀態。

### macOS 輸入流程

1. `HybridIMEApp` 建立 `IMKServer`；`InputResources` 建立 `StaticLexicon`、詞典包裝層與聯想詞典，接著在分離的工作中載入倉頡。
2. `InputMethodController.handle` 接受 `keyDown`；Command／Control／Option 與不支援的系統事件會返回宿主應用程式。`=` 依一般標點流程處理，即使沒有組字也會插入預設值並顯示候選。
3. ASCII 字母立即插入宿主應用程式，並附加到記憶體中的緩衝區；控制器另行追蹤其 UTF-16 範圍，不使用標記文字顯示英文組字。
4. 最多五個字母會按小寫字典序查詢完整碼以緩衝區開頭的倉頡資料列；候選以明確 eager 迴圈依序去重，保留真實完整碼，之後按完整碼長度及碼字典序排列，完整緩衝區也會查詢英譯中的 SQLite 項目。
5. 倉頡候選完成排序後才加入中譯英結果；翻譯使用前方中文加目前候選的最長尾綴。
6. 結果會去除重複並限制為十個；單碼固定以字根字為首。目前輸入的完整碼優先，其餘按完整碼長度、碼字典序排列；學習分數只重排同一完整碼的候選。二至三碼在沒有已學習 descendant、沒有完整碼但仍有 descendant 時加入首字根 fallback。四碼或以上不加入首字根；完全沒有倉頡 prefix 的英文也不加入字根候選。最後的學習預測只標記排序後的首項，不會把較長碼或原始英文移到倉頡候選之前。
7. `1`–`0` 只在對應候選存在時攔截按鍵，並以 `IMKTextInput` 替換已追蹤範圍；沒有對應候選的數字交回宿主。
8. `Return` 不提交候選，只清除目前組字狀態並交回宿主處理。
9. 若 Safari URL 欄在已輸入字母後選取自動完成尾段，只要選取起點仍在追蹤範圍尾端，組字便會繼續；候選替換及 Delete 會一併處理該尾段。若游標、範圍或原文不再吻合，控制器會拒絕替換並重設狀態。
10. 直接英文緩衝區在標點輸入前以原文提交，並強制使用英文的半形標點預設值；候選區中的中文不參與標點語言判斷。只有已實際提交的中文字會建立後續中文標點上下文。

在倉頡預載入完成前，原始英文仍可使用；倉頡結果為空。SQLite 包裝層會同步建立，因此可用的詞典結果不必等待分離的倉頡工作。

### iOS 鍵盤流程

iOS 無法透過目前實作的路徑使用標記文字。`enterLetter` 立即呼叫 `textDocumentProxy.insertText`，將相同字元附加到 `buffer`，再推導候選。只有當 `documentContextBeforeInput` 仍以該緩衝區結尾時，選取候選才會成功；控制器會刪除那些字元並插入替換文字。

這項「失敗即拒絕」的尾綴檢查也保護翻譯與標點替換。如果宿主應用程式不提供上下文，或文字在插入與選取之間改變，系統會拒絕替換，而不會刪除無關內容。

沒有組字時，第一次 Space 實際插入空格後會建立僅限控制器本身的「等待第二擊」狀態；這包含以 Space 提交直接英文後所附加的空格。第二次 Space 只會在 `documentContextBeforeInput` 仍以該空格結尾時刪除它並插入句點，因此不會修改游標前既有的空格，也不會留下尾隨空格。句點寬度沿用 `PunctuationStrategy` 對最近實際提交非空白字元的判定：中文為 `。`，英文或無可用上下文時為 `.`。候選選取、Shift-Space、刪除與長按 Space 游標手勢都會清除等待狀態。

Delete 按鈕的點按動作會呼叫一次 `deleteBackward()`。長按手勢在 0.35 秒後先刪除一次，再以加入主執行緒 common run-loop mode 的 `Timer` 每 0.08 秒重複呼叫相同路徑，因此每次刪除都會同步更新組字緩衝區與候選。手勢結束或取消、鍵盤版面重建，以及控制器檢視即將消失時都會停止並清除計時器。

#### 離線滑動輸入

`SwipeInputGestureRecognizer` 只接受從已註冊字母鍵開始的單指直接觸控；VoiceOver 開啟及空白鍵游標模式期間不接受。位移達 14 點才進入連續辨識並取消原按鈕點按，保留最多約 512 個取樣點；功能鍵起滑不參與。超出鍵盤邊界過遠、非字母區放手、重建鍵盤或離開控制器時取消，軌跡以不攔截觸控的 `CAShapeLayer` 顯示。

放手後依實際按鍵中心建立 `SwipePoint`／`SwipeKey`。`SwipeDecodingWorker` actor 從隨附英文聯想提取 2–24 個 ASCII 字母的詞及近似權重，並讀取 1–5 碼倉頡碼。完整詞表載入、滑動幾何排序及候選理想路徑的全碼掃描都在此 actor 串行執行，跨 actor 傳遞 `Sendable` 值。載入使用獨立唯讀 SQLite 連線，於同步載入結束時關閉，不共用 `OfflineLexicon` 的主 actor 連線。呼叫工作的取消狀態直接傳入 actor；SQL 逐列載入、詞碼正規化、模板篩選及逐模板評分均檢查取消。提交前再次核對 generation、文件快照、可見狀態、頁面、Shift 及鍵盤尺寸，避免等待期間的舊結果寫入文字。

`SwipePathDecoder` 將觀察路徑與按鍵模板重採樣為 24 點，以起終點、形狀、長度及穩定轉折位置評分，以最多 768 項的最大堆保留模板，再按原比較規則排序；篩選期間另有一個正在評估的模板，不再建立全部合資格模板後才截斷。起終點／長度、權重及文字的比較規則不變；英文另以詞料權重輔助。此上限不涵蓋完整詞表、正規化字典或整個 extension 的記憶體。倉頡結果池最多 64 碼，英文最多 24 詞，再由主 actor 上的 `UITextChecker` 檢查英文詞彙。優先使用可用的 `en_US`，否則使用其他可用的 `en_` 語言；沒有可用英文語言時不自動接受英文猜測。檢查結果最多快取 512 詞，聯想語料本身不作為有效英文單字的證明。相差不超過 0.03 的碼視為近乎同形，跨碼順序由折疊相鄰重複字根後的長度、完整碼長度、詞庫預設首字的聯想權重、幾何分數及碼序決定；學習只調整同碼字序。聯想權重是語料使用程度的近似，並非完整的字頻模型。

小寫狀態下，通過詞彙檢查的明確英文學習偏好，僅在其幾何分數不比倉頡首選差超過 0.03（或沒有倉頡候選）時優先；學習不再跳過路徑檢查。中文須通過幾何分數不高於 0.50，分數不高於 0.10 的清晰路徑須優於有效英文比對超過 0.05，其他路徑須超過 0.10。相同路徑保留英文，例如 `hi`；`dup` 或 `duiop` 路徑則優於鄰近英文 `dip`，輸出「想」。英文比較改用支援 2–24 字母的 `geometricScore`，不再誤用限五碼的倉頡入口。否則輸出通過檢查的英文；無有效結果則不插入猜測文字，仍可明確要求原文。Shift／Caps Lock 走有效英文大小寫路徑。共線及重複字根不能僅靠空間路徑確定次數；例如 `mks` 與 `mmks` 可共用模板，因此需要替換候選。

幾何評分另外以 0.20 鍵距的容差簡化原始路徑，再取內部轉折點；候選模板亦使用相同簡化。觀察與模板的轉折以雙向平均最近距離比較，每個距離最多計兩個鍵距，最後以 0.20 權重加入分數；只有一方存在轉折時使用固定 0.5 誤差。此項補足均勻重採樣對 `u`／`i` 轉折區別太弱的情況，使 `u` 附近 2 點偏移不再僅因固定分數差退回 `dip`。共線途中鍵不會被當成額外轉折；真實觸控仍可能有歧義，離線測試不保證所有偏移或裝置比例。

#### 共用候選快照與替換

逐字輸入的 `refreshComposition` 與中文滑動上字的 `commitSwipeCandidate` 都使用 `compositionCandidates(for:precedingChinese:canonicalMatches:)`。逐字模式只使用倉頡 decoder 的候選順序（例如無學習時 `ujmrt → 豐`）；滑動模式以碼的理想路徑生成 canonical matches，不採用每次手指的偏移來排列候選；快取只保留最多 16 個碼的幾何結果，按鍵中心改變即清除。理想路徑掃描由 worker 執行，主 actor 接收結果後才組合候選及上字；取消或文件狀態變更會捨棄舊結果。忘記滑動候選的學習紀錄時沿用相同幾何快取；未命中時非同步更新候選 UI，該更新不刪除或插入文件文字。學習排序與翻譯每次重新查詢。滑動候選包含基本碼、重複字根碼、最佳分數加 0.60 內的相近完整碼、既有 prefix 候選及雙語結果；每個碼都保留通過字型檢查的字，再去重。

精確倉頡碼候選優先，其次是完整英文字典命中，再列 prefix／幾何候選，最後加入相關中譯英結果；各組保留原有排序並共用去重及數量限制。例如未有學習時 `hey` 先顯示「冬、处、哎喲、喂、嘿、噲、欸……」。沒有精確倉頡碼時，完整英文字典仍排在其餘倉頡候選之前。未有同碼學習時，滑動模式保留基本碼首選在前，再交錯列出等價路徑的候選，例如 `mks` 自動輸出「功」，列表從「功、勁」開始。藍色首選直接使用目前輸入碼的精確學習紀錄，並只接受仍在列表中的同碼倉頡候選或明確的原始英文偏好；沒有字典命中時，有效同碼首選會移到最前。`toog → 難` 不再因幾何推測的首字不同而失去標記；`mmks` 紀錄也不會成為 `mks` 的首選。候選按鈕採單行自然寬度、左右各 6 點內距、4 點間距及水平抗伸縮優先級，橫向捲動，不設固定／最大寬度或額外 8 字截斷。

`PendingSwipeReplacement` 保存已上字、文件 ID、完整可用前後文、選取狀態及 `CompositionCandidates`。點選列表中的已上字是零刪字、零插字、零學習的 no-op；其他候選須通過快照及尾綴檢查才刪舊上新。中譯英候選還須驗證要消耗的中文前綴，完成後不再沿用舊快照。手動倉頡替換記錄候選的實際完整碼，字典替換不記為倉頡學習。

暫定滑動上字有快照時，中文序列學習延後至確認／繼續輸入，只學最終保留字；不把被替換的「功」與「勁」誤記成連續詞。新 swipe 的 `.began` 使用不取消目前 recognizer 的 finalize 路徑。一般按字母、符號、Space 或 Return 會完成暫定字；Shift 會在文件快照仍相符時保留替換候選供取消學習；刪除、重建、隱藏、游標及文件變動則清理狀態。已上字的退格會實際刪字；仍在辨識的 swipe 則先取消。前後文不可用時不提供破壞性替換。英文滑動上字仍走既有聯想流程。

#### 滑動原文與 Shift-Space

`SwipePathDecoder.lettersCrossed` 依原始取樣線段與字母鍵中心區的相交次序保留原始字母，中心區半徑為鍵距中位數的 0.20 倍；使用線段相交可在稀疏取樣時保留途中鍵。連續停留在同鍵不增加字母，離開後經其他鍵再返回則保留再次出現的字母。這是經過的鍵序列，不是英文或倉頡解碼結果，因此 `dup`／`duiop` 的保留原文可同為 `duiop`；實際字母仍取決於觸控路徑與鍵盤幾何。

`PendingRawSwipe` 獨立保存原文、剛上字及完整文件快照，與中文替換快照共存，也適用於英文上字及未辨識的路徑。Shift 保留兩份狀態；Shift-Space 在完成暫定字之前，核對文件 ID、前後文、選取狀態與已插入尾綴，再只替換本次上字；未辨識時不刪字而插入原文。不附加尾隨空格，也不把這次原文寫入英文首選學習。普通逐字輸入的 Shift-Space 學習行為維持不變。更換中文候選後原文仍對應同一路徑，取消藍色學習亦保留原文；翻譯消耗前綴後不沿用原文快照。繼續輸入、刪除、文件／游標／版面變動或離開鍵盤會清除原文狀態；文件上下文不可讀時不建立替換狀態。

### 聯想流程

- 中文查詢會嘗試最長的靜態尾綴與最長的學習尾綴，接著選取較長的鍵值；長度相同時優先使用靜態查詢鍵值，再合併學習候選。
- 英文查詢使用最後一個以空白分隔的小寫單字。
- 排序順序為最近選取、學習次數、靜態權重，最後是字典序。
- 中文提交序列會儲存最近上下文最多八個字元的一字元延續，並為每個上下文保留最多十個學習候選。
- 英文聯想提交會加入尾端空格；中文提交不會。

## 5. 核心元件

### macOS 生命週期與 UI

`HybridIMEApp` 以 `.accessory` 啟用策略執行 `NSApplication`，且沒有一般視窗。它從 `Info.plist` 讀取 `InputMethodConnectionName` 與套件識別碼；缺少值會觸發 `assertionFailure` 並阻止建立伺服器。

`CandidateWindowController` 使用位於 `.statusBar` 層級的無邊框 `NSPanel`，不取得鍵盤焦點，也不成為主視窗。它忽略滑鼠事件、加入所有 Spaces，並在可能時定位於插入點上方，否則放在下方或螢幕中央附近。候選寬度有限，超過十個項目不會分頁。

### macOS InputMethodKit 生命週期

此套件是經典的 InputMethodKit 應用程式，而不是文字輸入應用程式延伸功能。`LSUIElement=true` 與 `LSBackgroundOnly=false` 都是刻意設定。啟動時不會呼叫 `TISRegisterInputSource` 或自行啟用。

macOS 控制器以 `IMKTextInput.insertText` 直接插入字母，並用 `directComposition` 記錄宿主內可替換的 UTF-16 範圍；它不以 InputMethodKit marked text 保存這段組字。清除候選、標點、聯想或系統接管狀態時不需呼叫 `updateComposition()`。`composedString(_:)` 仍實作 InputMethodKit 協定，並明確把 Swift `String` 橋接為 `NSString`；這符合 SDK 所述可回傳 `NSString` 或 `NSAttributedString` 的介面契約。

瀏覽器首個字母或符號由 `beginBrowserInputIfNeeded` 處理相容性例外。符號僅在沒有進行中的字母組字、標點候選或聯想選取時嘗試此流程。當組字 buffer 為空且前景應用程式符合程式內的瀏覽器識別碼清單時，選取範圍為 `(0,0)` 或 `NSNotFound`，並且起始文字無法取得或為空，控制器會回傳未處理，讓宿主收到原始按鍵。Safari／Safari Technology Preview 的 `(0,1)` 選取範圍另外直接允許此流程，不受起始文字檢查限制；這對應 Safari Google Sheets 尚未進入編輯時的實際診斷結果。此判斷依賴宿主狀態，不會讀取網頁 URL，因此也可能套用至符合條件的一般瀏覽器文字欄位。

`pendingBrowserInput` 暫存首個字元、是否為標點、文字用戶端身分與前景程序 PID。控制器於 50 ms 後或下一個 key-down 嘗試接續，只有用戶端與前景程序一致、選取起點位於該字元末端，且回讀的文字確實相等時才接續。一般情況要求選取長度為零；Safari／Safari Technology Preview 的首字母允許選取自動完成尾段，以免首字母被排除於組字之外，標點及其他瀏覽器仍要求零長度選取。字母會建立 `buffer`／`directComposition` 並更新候選，後續字母插入會替換選取尾段；符號則把已插入的原始符號作為首個候選，透過 `existingInsertion` 保存可替換範圍，不會再次送字。下一個 key-down 嘗試接續後會清除未接續的暫存；狀態重設也會清除。宿主不提供可確認的文字時，不會接續候選。單憑 `insertText` 後游標前進，不能證明 Google Sheets 已啟動儲存格編輯。

一般標點由控制器以 `insertText` 插入並回傳已處理，`=` 預設插入半形並提供四項候選。符合上述瀏覽器起始輸入條件時，標點（包括 `=`）會先傳遞原始 key-down，再在確認插入後建立候選；此流程也可能套用至空白瀏覽器文字欄位，因此初始符號保留原始按鍵內容，不套用一般標點的預設全半形轉換。Google Sheets 未編輯儲存格的符號輸入、候選替換及公式模式觸發仍需手動驗證。

僅憑建置輸出無法驗證已安裝的輸入來源。對於已安裝、已選取但沒有回應的已簽署應用程式，先檢查 `~/Library/Logs/DiagnosticReports/HybridIME-*.ips` 是否有程序崩潰，再檢查統一日誌中是否有 `NO Endpoint`、無法辨識的 `InputMethodConnectionName`，或 `com.apple.inputmethodkit.setxpcendpoint`／`getxpcendpoint` 是否成功建立連線。開發環境的復原順序如下：

```sh
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister \
  -f "$HOME/Library/Input Methods/HybridIME.app"
killall HybridIME
killall TextInputMenuAgent
open "$HOME/Library/Input Methods/HybridIME.app"
```

成功復原後仍需要真實文字用戶端檢查；僅有程序存在並不足夠。這些指令會變更本機執行期狀態，不屬於一般未簽署建置驗證。

本機 Debug 更新可由使用者在 Xcode 以 `HybridIME` scheme 執行 Run、Stop，切換至 ABC 後結束 `HybridIME` 程序，再將 `Build/Products/Debug/HybridIME.app` 複製至 `~/Library/Input Methods/`。若舊 App 正在使用中，須先停止執行程序才能替換；舊版備份應放在 `Input Methods` 之外。替換後以 `lsregister -f` 重新註冊，重啟 `TextInputMenuAgent`，並從正式安裝路徑開啟 App。此流程不包含 Developer ID 封存、公證或發佈；實際候選行為仍須在文字用戶端驗證。

### macOS 輸入診斷

兩種診斷均以 `OSLog` 寫入 macOS 統一日誌，subsystem 為 `com.sunny.inputmethod.hybridime`。直接在「主控台」（Console）開始串流，按類別篩選。

| 類別 | 記錄範圍 |
| --- | --- |
| `InputSourceDiagnostic` | `AppDelegate` 於啟動時記錄當前來源，接收 `kTISNotifySelectedKeyboardInputSourceChanged` 後重新查詢來源。來源有變化時記錄 `previous`、`current` 與前景 App 的 bundle ID。控制器另記錄 `client activated` 和 `client deactivated`，便於對照視窗或文字欄切換。 |
| `CangjieDiagnostic` | 控制器以 App ID、控制器識別及事件序號關聯字根事件。記錄收到的 ASCII 字母、組字前後、瀏覽器首鍵傳遞與接續、組字清空，以及實際解碼碼串、首個字典比對、首個可見倉頡候選、候選列首項及選取的倉頡候選。 |

「詳細倉頡診斷（記錄字根及候選）」開關只在目前 HybridIME 程序內有效，預設關閉，重新啟動後重設。它也控制既有的 `ObsidianDiagnostic`，後者只記錄 Obsidian 的組字中繼資料，例如選取範圍、長度與修飾鍵狀態。診斷毋須系統「輸入監察」權限。詳細日誌可能包含 HybridIME 收到的英文字母及對應候選，因此應使用測試文字，分享日誌前先檢視內容。

排查首碼遺漏時，先找第一個 `key received`，再查看 `key finished` 與 `decode code=`。例如 `hqi` 若送進解碼時已成為 `qi`，可往前查 `h` 是否到達、是否交給瀏覽器，或組字是否被清空。若 `decode code=hqi` 仍有問題，可對照字典比對、可見候選及候選列首項。選取來源通知只在 HybridIME 程序運行時可記錄，且沒有提供切換原因。控制器停用事件也可能由焦點變動觸發，需與來源 ID 的變化對照。

安裝後可依序驗證 `HybridIME → U.S. → HybridIME` 有兩次來源變化、預設關閉時輸入 `hqi` 沒有詳細字根記錄，以及啟用後可追溯 `hqi → 我` 的輸入與候選流程。靜態檢查涵蓋 Swift 語法及診斷程式碼的獨立編譯器檢查，實際輸入選單、通知傳遞及日誌由使用者手動驗證。

### 詞彙包裝層

macOS `StaticLexicon` 以 `SQLITE_OPEN_FULLMUTEX` 唯讀開啟資料庫、啟用 `query_only`、每批最多處理 32 個鍵值，並維持 256 項 FIFO 快取。iOS `OfflineLexicon` 在主 actor 上使用唯讀 `SQLITE_OPEN_NOMUTEX` 與 128 項 FIFO 快取。

iOS 的英文滑動詞陣列與倉頡碼陣列由程序共用的 `SwipeDecodingWorker` actor 各保留一份，不受上述 128 項查詢快取限制，也不在各控制器分別保存完整詞表。控制器隱藏及記憶體警告會先取消自身解碼，再排入 worker 快取清理；清理須等待當前同步工作回應取消或完成，不保證即時降低 physical footprint。完整提取及全碼掃描已移出主 actor；小量精確／prefix 查詢、字型檢查、學習排序及候選按鈕建立仍在主 actor。真機啟動延遲、捲動、記憶體壓力及注音切換是否改善尚待驗證。

傳入 SQL 輔助程式的所有資料表與欄位名稱都是內部常數。使用者衍生的鍵值會使用繫結參數。

### 平台控制器

`InputMethodController` 是 macOS 組字與事件的負責者，並維護直接插入英文的追蹤範圍、Safari 自動完成尾段相容性及數字候選選取。`KeyboardViewController` 同時是 iOS UI 與狀態機的負責者，負責按鍵版面、候選、標點、聯想上下文、游標手勢、鍵盤切換、顏色及 Return 鍵標籤。大型 iOS 控制器是目前的耦合點。

iOS 控制器在緊湊版面只於 `needsInputModeSwitchKey` 為 `true` 時建立自訂地球鍵；按鈕以 `handleInputModeList(from:with:)` 為目標並處理所有觸控事件，讓 iOS 同時處理切換與長按顯示已啟用鍵盤清單。Face ID iPhone 已由系統在 extension 下方提供地球鍵時，該屬性為 `false`，因此不會在鍵盤內容內重複建立。寬版 iPad 仍固定建立自訂地球鍵。控制器明確設定 `hasDictationKey=false`，不宣告自訂聽寫鍵，讓 iOS／iPadOS 在允許時自行管理及顯示系統咪高峰；實際顯示仍取決於系統聽寫設定、裝置、版面及目前 App。目前鍵盤 UI 不包含表情符號目錄、搜尋預留位置或表情符號頁面。

`KeyboardViewController` 不會在 `viewDidAppear` 預載 `CangjieDecoder` 或因此開啟 `OfflineLexicon`；首次 `enterLetter(_:)` 才建立 decoder，避免 Xcode 覆蓋安裝或 iOS 終止並重載已啟用 extension 的啟動階段同步開啟詞庫。`viewWillDisappear(_:)` 停止 Delete repeat 並只清除控制器的暫存組字狀態，不會寫入、刪除或遷移學習 SQLite。這是降低啟動工作的措施；一次重新安裝後 keyboard 可正常使用，但沒有 crash report 或跨裝置重現結果，不能據此宣稱已完整覆蓋所有系統終止情況。

### iOS 版面模式與替代符號

字根鍵、數字鍵與符號鍵以鍵盤根視圖承載的非互動 overlay 顯示按住時的放大鍵帽，避免被列 stack view 裁切；觸控放開、取消、滑出或鍵盤重建時會隱藏。字根鍵帽同時顯示倉頡碼與英文字母：直向上下排列，iPhone 橫向左右排列並縮小為同一字級。頁面切換、Shift、Delete、Space、地球鍵與 Return 不顯示放大鍵帽。

在沒有自訂地球鍵的 iPhone 緊湊版，底列使用 `123／ABC`、`,`、Space、`.`、Return 的左右約束，而非 stack view；`123／ABC`、`,`、`.` 和 Return 共用頁面鍵寬度，Space 填滿其間可用空間。需要自訂地球鍵時保留原 stack view fallback，避免窄螢幕重疊。Return 不再依宿主的 `returnKeyType` 切換「完成／搜尋／前往」等文字，iPhone 與 iPad 均固定使用公開 SF Symbol `arrow.turn.down.left`；這是根據系統鍵盤截圖選擇的近似圖示，非可取用的私有鍵帽 asset。

`KeyboardViewController` 在版面配置後，若裝置是 iPhone 且 window scene 的介面方向為橫向，便選取 `landscapePhone`；檢視尚未附著到 window 時，改以 `verticalSizeClass == .compact` 作暫時判斷。若裝置是 iPad、水平尺寸類別為 `regular` 且鍵盤檢視寬度至少 700 點，便選取 `wideIPad`；否則使用 `compact`。初始版面配置前，iPad 仍接受任何非 `compact` 的水平尺寸類別，接著由 `viewWillLayoutSubviews()` 依最終寬度重新協調。從同一裝置 Apple 內建倉頡截圖量得的整體可見高度為縱向 340 點、橫向 428 點；由於 iPadOS 會在第三方鍵盤自訂內容上方另加約 75 點的系統輸入輔助列，`wideIPad` 的自訂內容高度分別設為縱向 265 點與橫向 353 點。即使旋轉前後皆為 `wideIPad`，版面週期也會更新高度約束。iPhone 的 `compact` 縱向基本高度為 237 點，`landscapePhone` 為 204 點，非寬版或浮動 iPad 的 `compact` 配置為 260 點。所有版面均以低優先權的按鍵高度與 `.fillEqually` 列分配收納可用空間，避免固定 50 點按鍵連同候選列把鍵盤根視圖撐高。iPhone 緊湊版 Shift／Delete 在直向與橫向分別為 46／88 點寬，頁面鍵為 43／66 點寬，Return 為 93／138 點寬；高度不套用原生量度值，而是盡量填滿各列的可用高度。iPhone 橫向沿用緊湊版的 QWERTY、Shift、Delete、數字符號及底列位置，字母鍵將倉頡字根置左、英文字母置右，但保留原始字母的輸入與 Shift 行為，以及依 `needsInputModeSwitchKey` 決定的地球鍵。iPad 寬版使用以 50 點高度基準建立的固定 11.25 格列：一般字母、數字、符號、左 Shift、逗號及句號各佔一格；Delete、Return 及右 Shift 各佔 1.25 格。第二列以 0.45 格開始並在尾端補 0.55 格，使九個字母鍵與第一、三列同寬。字母列將 Delete 放在第一列、Return 放在第二列，第三列兩端放置 Shift。

候選捲動列固定為 38 點並保留在上述鍵盤總高度之內，而不是作為額外高度加入。候選區維持其高度；所有版面的按鍵堆疊與按鍵本身使用較低的垂直內容壓縮阻力，讓空間不足時由四列按鍵吸收壓縮，避免候選 placeholder 或候選按鈕的 intrinsic content size 推高根視圖。候選有無不會切換候選列的可見性，因此按鍵位置不會在開始組字時跳動。

候選列使用水平 `UIScrollView`。iOS 26 的捲動邊緣效果可能模糊這條只有 38 點高的列內文字，因此控制器會隱藏該捲動視圖四邊的效果，同時保留水平捲動。這項調整已通過原始碼與差異檢查，實際顯示效果仍待使用者在裝置上驗證。

鍵盤根視圖使用透明且非不透明的 surface，讓 iOS 宿主提供的鍵盤背景材質延伸至自訂內容區，視覺上銜接由系統管理的底部地球／咪高峰區。按鍵使用自己的動態顏色。根視圖的 `overrideUserInterfaceStyle` 維持 `.unspecified`，不直接採用個別宿主文字欄的 `keyboardAppearance`，而是繼承 iOS 提供給鍵盤 extension 的 `userInterfaceStyle`；這避免 WhatsApp 與 Obsidian 等宿主在相同系統外觀下令 HybridIME 顯示不同鍵色，而原生鍵盤維持同色。控制器使用 iOS 17 的 `registerForTraitChanges([UITraitUserInterfaceStyle.self])` 在切換外觀時更新按鍵 configuration。Dark 以近黑背景和深灰鍵面、Light 以淺灰背景、白色字元鍵及較深控制鍵貼近原生英文鍵盤；這些公開 UIKit 色彩不是可取得的私有系統材質。系統底部區不屬於 extension，程式不能直接設定其顏色。

寬版數字模式呈現上下堆疊的主要／替代配對：`@／¥`、`#／€`、`$／£`、`&／_`、`*／^`、`(／[`、`)／]`、`‘／{`、`“／}`、`%／§`、`-／|`、`+／~`、`=／…`、`/／\\`、`;／<`、`:／>`、`,／!` 與 `.／?`。單指平移只有在向下位移達到 12 點且大於水平位移時才會選取替代符號。選取期間會隱藏堆疊標籤、顯示置中的替代預覽並反白按鍵；結束手勢會提交替代符號，取消則還原一般標籤。主要按鍵 `@`、`#`、`$`、`&`、`(`、`)`、`‘`、`“` 與 `/` 使用零堆疊間距與邊緣內縮；其餘配對使用 -5 點堆疊間距與 2 點邊緣內縮。寬版字母標點控制也會將 `!` 與 `?` 作為逗號與句號的向下輕掃替代符號。

## 6. 資料模型與狀態管理

重要的暫時狀態包括緩衝區文字、候選動作陣列、選取的聯想上下文、標點替換中繼資料，以及智慧排序標記。兩個控制器都將 UI 狀態限制在主 actor／平台主執行緒。

候選動作保留行為邊界：

- 倉頡提交：符合智慧學習資格。
- 原始英文提交：保留輸入的大小寫，並可能取代該代碼的學習資料。
- 詞典提交：英譯中結果，不會作為倉頡選擇進行智慧學習。
- 翻譯：中譯英結果，以及可選的前置字首替換。
- 聯想：記錄聯想選擇並繼續鏈結。

### 靜態資料庫

`hybridime-lexicon.sqlite3` 結構版本為 `2`，依序包含 `cangjie`、`association` 與 `bilingual` 表。它隨附於產品並以唯讀方式開啟，不包含任何使用者資料。

### 使用者學習資料庫

macOS 與 iOS 儲存庫各自建立：

- `smart_candidate(code, candidate, selection_count, last_used)`；既有 schema 1 資料會原位升級至 schema 2，舊列的次數保守回填為 1。
- `association_selection(language, context, candidate, selection_count, last_selected)`.
- `learned_chinese(context, candidate, position)`.

它們使用 WAL、`synchronous=NORMAL`、`SQLITE_OPEN_FULLMUTEX` 與結構版本 `2`。檔案命名為 `hybridime-user-learning.sqlite3`，位於建置目標容器的使用者域 Application Support `HybridIME/` 目錄下。

沒有從舊版 `UserDefaults` 智慧／聯想鍵值遷移的機制，學習資料也不寫入 App Group。macOS 與鍵盤的學習資料維持分離。由於靜態詞彙在程序存續期間不可變，因此沒有快取失效處理。

## 7. 重要邏輯與演算法

### 倉頡

靜態 SQLite 的 `cangjie` 表將小寫 ASCII 代碼對應到有順序的單字元候選。它是版本控制中的唯一固定 canonical source：更新工具只讀取它並拒絕變更，而不再存在可重新生成它的 TSV／YAML。既有變更歷史仍記錄在 `HybridIME/CangjieData/cangjie-change-log.tsv`。

兩個解碼器都使用 Core Text 拒絕替換字型為 `LastResort` 或沒有非零字形的候選。可用性會依字元快取。結果取決於作業系統字型，不能保證普遍支援 Unicode。

### 智慧候選排序

正規化的小寫完整碼對應到選取次數與最後使用時間。查詢某個輸入 prefix 時，同一字在 descendant 完整碼下的次數以總和合併，最後使用時間取最大值。候選先按完整碼長度由短到長，再按碼字典序排列；同一完整碼內已學習的字才依總次數及最近時間遞減排列，其餘維持 canonical 資料列內順序。因此 `my` 的完整碼「下」先於 `mym`、`mybp` 等較長碼候選。單碼的字根字固定在首位；二至三碼沒有學習結果、查不到目前完整碼但仍存在 descendant 時，才加入首字根 fallback。四碼或以上不加入首字根，因此 `mrko` 的倉頡候選只有 descendant `mrkoo` 的「硤」。完全沒有倉頡完整碼或 descendant 的輸入不產生字根候選，因此 `good` 只進入英中字典，而 `qwlj` 由完整碼「擇」開始。最後的學習預測僅會標記排序後首項，不再跨碼長置頂。每個候選動作保存真實完整碼，選取 prefix 候選不會把當前短 buffer 寫成新的學習碼。翻譯及詞典候選排在倉頡候選之後；詞典候選及 canonical 倉頡資料不受學習資料修改。這不是機率、百分比或具上下文的語言模型。

透過 macOS `Shift + Space`，或 iOS 非小寫 Shift 狀態加 Space 選擇原始英文時，會以保持大小寫的原始字串取代該代碼的所有學習候選。

### 取消藍色候選學習

macOS 以 Shift 加藍色候選對應數字鍵（1–9、0）取消學習，在一般數字選字及 Shift 標點解析前處理。iOS 以非小寫 Shift 狀態點選藍色候選取消學習，在滑動替換與一般候選提交前處理。兩平台均只接受當前標藍項目，標點、一般字典及翻譯候選不適用。

倉頡使用候選動作保存的實際完整碼，透過 `SmartCandidateRanker.forget` 與學習儲存庫的 `forgetSmartCandidate` 刪除 `smart_candidate` 中指定 code/candidate 一列，其他字與碼的記錄不變。明確學習的原始英文以目前 buffer 作碼。聯想使用既有 `forgetSelection` 刪除指定語言／上下文／候選及成對的中文末字 fallback。固定字庫及已學習中文序列仍保留，因此該字仍可能作為非藍色候選出現，其他已學習候選亦可能成為新的藍色首選。

取消後重新查詢排序，不提交、刪除或替換文件文字；iOS 單次 Shift 回復小寫，Caps Lock 保持。滑動上字保留原字與安全文件快照，只更新候選快照；Shift 切換期間不會提前完成該字的序列學習。

### 標點

兩個平台都從最近實際提交的非空白字元判定上下文，遇到句末標點即停止。macOS 尚未選取候選的直接英文固定使用半形標點，不會因候選區存在中文字而轉換。中文字元涵蓋常見的 CJK 統一表意文字、相容表意文字與擴充純量範圍。在中文上下文中，某些字元刻意優先維持半形；貨幣、斜線、括號與箭頭替代符號使用固定候選清單。

兩平台的 `=` 候選值固定依序為 `=`、`≤`、`≥`、`＝`，中文與英文上下文均以半形 `=` 為預設值。候選呈現依序為 `半 =`、`≤`、`≥`、`全 ＝`；「半／全」僅為顯示標籤，選取時只插入對應符號。

macOS 實體鍵盤送入 ASCII `'`／`"`，iOS 鍵帽則直接送入 `‘`／`“`；兩端的標點定義會把直引號與對應彎引號合併到同一規則。單引號固定先插入 `‘`，候選依序為 `‘`、`'`、`` ` ``；雙引號固定先插入 `“`，候選依序為 `“`、`"`。這些候選按直接字元呈現，不使用一般標點的「半／全」標籤，也不加入全形 `＇` 或 `＂`。

macOS 立即插入預設標點候選並記錄其範圍，在替換前驗證用戶端選取／範圍。iOS 同樣立即插入，並在刪除與替換前驗證前方完全相符的尾綴。

### iOS 游標移動

長按 Space 會進入游標移動模式，但不會以覆蓋層遮住鍵盤。模式期間保留每顆鍵帽輪廓，隱藏按鍵文字、倉頡字根、替代符號及圖示，並根據系統外觀將鍵帽切換為 Light 淺灰或 Dark 深灰；候選列維持可見。放開或取消手勢、重建鍵盤或 extension 消失時會復原原有外觀。水平距離除以 10 點閾值後傳給 `adjustTextPosition`。垂直移動首先使用實際換行上下文與偏好的欄位；看不到邏輯換行時，會估算每行十個字元。此備援機制刻意採用近似值。

## 8. 外部依賴

| 依賴 | 用途 | 版本來源 | 必要性 |
| --- | --- | --- | --- |
| AppKit + InputMethodKit | macOS 服務、事件與候選視窗 | 平台 SDK | 僅 macOS |
| UIKit | 自訂鍵盤與文字代理 | 平台 SDK | iOS 鍵盤 |
| SwiftUI | iOS 宿主指示 | 平台 SDK | iOS 宿主 |
| Foundation | 檔案、字串、套件與生命週期輔助程式 | 平台 SDK | 所有建置目標 |
| CoreText | 字形可用性檢查 | 平台 SDK | 兩個輸入建置目標 |
| SQLite3 | 隨附的詞彙與學習儲存庫 | 系統函式庫；未鎖定套件版本 | 兩個輸入建置目標 |
| Rime Cangjie 資料 | 倉頡代碼表 | 聲明中記錄的提交版本 | 執行期資料 |
| CC-CEDICT | 雙語索引 | 聲明中記錄的日期／項目數 | 執行期資料 |
| Rime Essay | 中文聯想權重 | 聲明，無套件相依性 | 生成資料 |
| Tatoeba 英文 CC0 匯出資料 | 英文雙詞組 | 聲明，無套件相依性 | 生成資料 |

不會呼叫非官方的執行期端點。聲明中的外部 URL 僅用於識別資料集來源，不代表目前仍可用。

## 9. 設定

### 建置目標

| 建置目標 | 產品 | 套件識別碼 | 部署目標 | 版本 |
| --- | --- | --- | --- | --- |
| `HybridIME` | macOS 應用程式／輸入法 | `com.sunny.inputmethod.hybridime` | macOS 27.0 | 1.6.1（組建編號 20261219） |
| `HybridIMEiOS` | iOS／iPadOS 應用程式 | `com.sunny.inputmethod.hybridime.ios` | iOS 26.0 | 1.6.1（組建編號 20261219） |
| `HybridIMEKeyboard` | 鍵盤延伸功能 | `com.sunny.inputmethod.hybridime.ios.keyboard` | iOS 26.0 | 1.6.1（組建編號 20261219） |

所有建置目標都將 Swift 語言版本設定為 5.0。專案沒有 `.xcconfig`、`.swift-version`、`.xcode-version`、CI 矩陣或套件鎖定檔。中繼資料記錄以 Xcode 26.5／26.6 建立或升級，但這不是正式的最低 Xcode 宣告。

兩個 iOS 產品都以裝置系列 `1,2`（iPhone 與 iPad）為建置目標，並使用 iPhoneOS SDK。`HybridIMEiOS` 與 `HybridIMEKeyboard` 均明確將 `SUPPORTED_PLATFORMS` 限制為 `iphoneos iphonesimulator`，並停用 Mac Catalyst、Designed for iPhone／iPad on Mac，以及 Designed for iPhone／iPad on visionOS。

### macOS Info.plist 與權限設定

重要名稱包括 `InputMethodConnectionName=com.sunny.inputmethod.hybridime_Connection`、輸入模式 ID `com.sunny.inputmethod.hybridime.input`、`zh-Hant` 語言與美式鍵盤配置。Debug 使用 `HybridIME/HybridIMEDebug.entitlements` 並指定 CloudKit Development 環境，Release 使用 `HybridIMEMacCloud.entitlements` 並指定 Production。兩種設定都停用 App Sandbox 並啟用強化執行期。

### 鍵盤 Info.plist

延伸功能端點是 `com.apple.keyboard-service`，主要類別是 `KeyboardViewController`，主要語言是 `zh-Hant`，`IsASCIICapable=true` 且 `RequestsOpenAccess=true`。主 App 與鍵盤使用 `HybridIMEiOSCloud.entitlements`，其中宣告 App Group 與 CloudKit 容器。主 App 的 `HybridIMEiOSInfo.plist` 宣告剪貼簿背景更新所需的任務識別碼及 `fetch` 模式。

### 剪貼簿

#### 本機資料與同步

`ClipboardHistory` 將文字、網址、圖片中繼資料、分類與排序寫入 `history.json`，圖片另存為以項目 UUID 命名的 `.image` 檔案。macOS 路徑為 `~/Library/Application Support/HybridIME/ClipboardHistory/`。iOS／iPadOS 使用 App Group `group.com.sunny.inputmethod.hybridime.ios` 下的 `ClipboardHistory/`，該目錄排除於裝置備份。

`history.lock` 的排他鎖協調儲存操作，JSON 以原子方式寫入。未分類的「最近」保留十筆，分類項目另行保留。手動新增與編輯使用 `saveItem`，檢查重複內容並保留原項目的分類與排序。圖片替換先寫入新檔再提交索引，成功後清理舊檔。自動儲存與同步預設關閉，手動儲存可獨立使用。

啟用同步時，`ClipboardCloudSession` 在 `iCloud.com.sunny.inputmethod.hybridime.ios` 的 CloudKit 私人資料庫合併剪貼簿項目、圖片、分類、排序與刪除紀錄。同步核對帳戶及本機修訂，對可重試的衝突重新讀取並合併。macOS 與鍵盤面板先顯示本機紀錄，開啟時嘗試同步；iOS 主 App 另有手動同步及背景更新工作。

#### macOS 面板

選單列圖示、浮動按鈕與 `Control + Shift + V` 可開啟不啟用應用程式的 `NSPanel`。面板支援保存目前剪貼簿、輸入文字或網址、選擇圖片檔案與編輯項目。工具提示根據游標所處的控制項範圍顯示，提示視窗忽略滑鼠事件。項目按鈕可在面板未取得焦點時接收第一下點擊。

有效的 InputMethodKit 輸入欄可直接插入文字或網址。圖片和無有效輸入欄的文字路徑先寫入系統剪貼簿，核對剪貼簿版本、原本的前景 App 及事件傳送權限後嘗試送出 `⌘V`。前置條件未通過時，面板會顯示相應提示。

#### iOS／iPadOS 鍵盤面板

鍵盤閒置且 `hasFullAccess` 時，候選列提供剪貼簿面板入口，以及文字／網址的預覽或 `UIPasteControl`。HTTP／HTTPS 預覽只顯示網域。快速貼上核對剪貼簿版本或貼上請求與文件識別碼，再透過 `textDocumentProxy.insertText` 插入完整內容。iOS 可能要求跨 App 貼上授權。

手動輸入文字與網址使用本機草稿。新增或替換圖片由面板內的系統 `PasteButton` 接收 `NSItemProvider` 圖片資料，並在 `KeyboardClipboardStorage` 的 utility queue 儲存及產生限尺寸的縮圖。面板核對鍵盤可見狀態、完整取用及原本文件。儲存結果與「完成」位於頂列，預覽按鍵盤剩餘空間等比例顯示。選取已儲存的圖片時，鍵盤將圖片複製到本機系統剪貼簿，使用者可在宿主輸入欄貼上。

主 App 提供自動儲存及 iCloud 同步設定。圖片新增與替換在鍵盤面板完成。一般輸入、學習與鍵盤私有診斷仍可在未開啟完整取用時使用。

### 鍵盤隱私權資訊清單與歸屬聲明

`HybridIMEKeyboard/PrivacyInfo.xcprivacy` 宣告 `NSPrivacyTracking=false`、空的資料收集清單，以及 `NSPrivacyAccessedAPICategorySystemBootTime` 理由 `35F9.1`。這與 `KeyboardViewController` 僅使用 `ProcessInfo.systemUptime` 判斷 Shift 雙擊相符；不會傳送衍生值。採用檔案系統同步群組的 `HybridIMEKeyboard` 建置目標，會將此資訊清單與延伸功能資源一併包含。

`LexiconData/` 保留隨附 SQLite 詞彙所使用的 Rime Cangjie、CC-CEDICT、Rime Essay 與 Tatoeba 聲明／授權。

### 環境變數

執行期原始碼不會讀取環境變數。`Scripts/release.sh` 辨識 `HYBRIDIME_NOTARY_PROFILE`、`HYBRIDIME_RESUME_AFTER_APP_NOTARIZATION` 與 `HYBRIDIME_RELEASE_ROOT_OVERRIDE`；這些是僅供發行使用的控制項。`HYBRIDIME_NOTARY_PROFILE` 預設為共用設定檔 `sunny-notary-WX793X49GJ`；設定檔名稱可記錄，對應的 Keychain 憑證內容與密碼不得寫入儲存庫。指令前的環境變數指派只影響該次執行，不會改寫腳本預設值。

發行腳本解析 `HybridIME` macOS scheme 的 Debug 與 Release 建置設定，要求版本 `1.5.1`、組建編號 `20261021`、部署目標 `26.0`，以及預期的 macOS 建置目標與套件識別碼。目前專案設定為 `1.6.1`／`20261219`／macOS `27.0`，按目前設定執行前置檢查會停止發行流程。第 12 節保留 2026-10-21 的 macOS 發行驗證紀錄。

封存後以 `vtool -show-build` 取得 Mach-O 部署資訊，再以 `/usr/bin/awk` 比較 `minos` 欄位：必須恰有兩筆，且均等於 `HYBRIDIME_DEPLOYMENT_TARGET`。此檢查不依賴 `rg` 的輸出格式；另以 `lipo -archs` 顯示架構。腳本可在任意目錄透過 `GIT_PAGER=cat zsh ~/Documents/Xcode/HybridIME/Scripts/release.sh` 執行，避免內部 `git diff --check` 進入分頁器。成功訊息只會在 SHA-256 產生後顯示；成品預設存放於 `/private/tmp`，必須另存。腳本不會建立 Git commit／tag 或 GitHub Release。

## 10. 錯誤處理與記錄

- 缺少靜態詞彙資源時會以 `NSLog` 記錄；倉頡、雙語與聯想查詢會降級為空結果，原始英文仍可使用。
- 建立或開啟學習資料庫失敗時會記錄錯誤，學習操作會變成無操作／空查詢。
- 無效的雙語／聯想來源 TSV 會令更新工具停止，不會寫入部分資料。
- 大多數 SQLite 準備、繫結與步驟執行失敗都會靜默回傳空值；沒有具型別的公開錯誤模型、重試或退避機制。
- macOS 缺少伺服器識別碼時，Debug 會觸發斷言且不建立 `IMKServer`。
- 候選替換會檢查目前宿主的範圍／尾綴，文字狀態過期時採取失敗即拒絕。
- 剪貼簿面板提供儲存、貼上與同步的狀態訊息；iOS 診斷可匯出近期紀錄。

記錄的錯誤包含資源名稱或本機錯誤描述；原始碼不會刻意記錄輸入文字、候選或憑證。

### iOS 鍵盤切換診斷

`KeyboardViewController` 以 `OSLog.Logger` 的 `notice` 層級寫入系統 Unified Logging，subsystem 為 `com.sunny.inputmethod.hybridime.ios.keyboard`，category 為 `KeyboardDiagnostic`。鍵盤亦在自己的私有容器保存 `Application Support/KeyboardDiagnostics/current.log` 及 `previous.log`。每份最多 32 KiB，按 UTC 事件時間記錄。檔案在背景序列讀寫，以原子方式替換，目錄排除備份。尚未寫入的本機事件可能在程序突然終止時遺失。

iOS 主 App 在 App Group 寫入 `diagnostic-button` 顯示設定，鍵盤於 `viewWillAppear` 在背景讀取，未設定時預設隱藏。鍵盤獲允許完整取用時，`KeyboardDiagnosticStore` 亦嘗試在 App Group 的 `KeyboardDiagnostics/` 保留同樣有輪替上限的副本。共用紀錄使用非阻塞的檔案鎖協調讀寫，主 App 的「鍵盤診斷」可讀取並分享成功保存的副本。學習資料維持在鍵盤私有容器。

- `view.loaded`：控制器載入，附版本、build 及目前的 `diagnosticFormat=11`。一般控制器事件附 PID、程序 session UUID、控制器 UUID 及遞增序號，可區分同程序視圖重建與新程序啟動。
- `clipboard.appearance.*`、`clipboard.panel.*`：記錄鍵盤出現時的剪貼簿檢查及面板生命週期、耗時與結果。這些事件只記錄診斷中繼資料。
- `liveLoadedControllers`：目前程序內，已執行 `viewDidLoad` 且仍存活的控制器數量，使用 `NSHashTable` 弱引用追蹤，不保留控制器。這不是顯示中的鍵盤數量，也不包括尚未載入 view 的控制器；系統可能暫時保留多個實例，不能只憑數量大於 1 判定洩漏。
- `controller.released`：控制器執行 `deinit` 後，將控制器 UUID、當時 UTC 時間（`releasedAt`）及自建 UI 引用交給 main actor；不捕捉控制器本身，也不存取或修改 UIKit 私有欄位。格式 6 在指定自建約束停用、root 移除、按鍵／候選清空及手勢／圖層移除後寫入 `appInterfaceDetached=true`。這只表示這些清理操作已執行，不代表全部物件或程序記憶體已釋放；Task 自己仍可能短暫持有清理所需的引用。此事件沒有控制器序號、版面或顯示狀態；行首時間及 `liveLoadedControllers` 是延後寫入時的狀態，可能已有其他控制器載入／釋放。未載入 view 的控制器亦可能產生釋放事件。程序被強制終止時不保證執行 `deinit` 或寫完這筆紀錄；缺少事件不能單獨證明洩漏。
- `view.initialization`：`interface.begin`（開始建立外殼）、`interface.ready`（外殼建立完成）、`input.ready`（滑動輸入及外觀監聽設定完成）在首次 `viewDidLoad` 記錄；格式 6 的 `view.ready` 只表示外殼及初始外觀完成。`keyboard.ready`／`composition.ready` 改在 `viewWillAppear` 需要首次建立或重建完整按鍵／候選時記錄，接着記錄 `memory.resourcesRestored`；因此同一控制器可以有多輪。格式 5 以前這兩個階段也在 `viewDidLoad` 內。若缺少下一階段，只能縮小未完成或未留下紀錄的範圍，不能單靠它判定卡死或崩潰。
- `view.willAppear`、`view.appeared`、`view.willDisappear`、`view.disappeared`：即將顯示／已顯示／離開生命週期。`view.ready` 不保證介面會被系統顯示；有 `view.willAppear` 而沒有 `view.appeared` 也可能是顯示流程中止。系統強制終止時不保證有離開事件。
- `memory.warning`：收到 UIKit 記憶體警告；沒有此事件不表示沒有記憶體壓力或 Jetsam。
- `memory.resourcesReleased`、`memory.resourcesRestored`：鍵盤完全消失後清理可重建資源，以及同一控制器準備顯示前建立／重建 UI（格式 6 也包括首次完整按鍵建立）。兩筆事件附 `footprintBeforeBytes`、`footprintAfterBytes`、`footprintDeltaBytes`，單位為 bytes；負差值代表後一次程序用量較低。數值由 `task_info(mach_task_self_, TASK_VM_INFO, ...)` 的 `phys_footprint` 取得，只讀取目前程序，不讀取宿主文字或其他程序；查詢失敗時記為 `unavailable`。測量在寫入該事件日誌之前完成。
- `layout.changed`、`page.changed`、`globe.visibilityChanged`：版面、字母／數字／符號頁及自訂地球鍵需求變化。`globe` 是控制器保存的需求旗標，不代表系統底部地球鍵是否顯示；寬版 iPad 固定建立自訂地球鍵。
- `fieldTraits.changed`（歷史報告）：格式 2 至 6 會記錄鍵盤及 Return 鍵類型，格式 5 至 6 另記錄驗證碼及安全輸入旗標。格式 7 停止讀取這四個屬性。判讀已匯出的舊報告時，請按各程序的 `view.loaded` 格式區分。
- `diagnostic.opened`、`diagnostic.problemMarked`、`diagnostic.insertRequested`：開啟鍵盤診斷、標記回報時間及請求插入報告。標記時間是實際按鈕時間。
- `globe.touch`：自訂地球鍵的觸控開始／結束／取消，`phase` 對應 UIKit raw value（0／3／4）。全部觸控事件仍原樣交給 `handleInputModeList(from:with:)`；此事件不表示使用者已選取某個鍵盤。

日誌只包含上述中繼資料。診斷訊息以 public 寫入，方便匯出判讀。顯示開關只控制按鈕，背景記錄照常執行。每筆本機事件會在背景讀取並更新目前的日誌檔。兩份各 32 KiB 是檔案容量上限，CPU 及記憶體開銷未經真機量度。診斷面板開啟時才讀取兩份紀錄以供預覽，報告文字框隱藏頂部捲動邊緣效果，讓第一行保持清晰。

鍵盤在使用者按下「插入診斷報告」後先等候先前的寫入，再確認診斷面板仍開啟、鍵盤仍可見，且文件識別碼相同才插入。文件識別碼只在記憶體比對。日誌不包含文件內容、文件識別碼、候選或宿主 App 識別碼。

2026-11-22 19:52:54（香港時間）的 iPhone 崩潰報告顯示，HybridIME 在 `viewWillAppear` 為診斷讀取 `textDocumentProxy.keyboardType`，UIKit 拋出 Objective-C 例外，程序以 `SIGABRT` 終止。格式 7 移除整個欄位取樣，包括 `keyboardType`、`returnKeyType`、`textContentType` 和 `isSecureTextEntry`，讓診斷不會在鍵盤交接時觸發這條呼叫路徑。既有的生命週期、記憶體和手動問題標記仍可用來判讀。格式 7 不再提供 SMS 驗證碼或安全欄位的狀態快照。

手動驗證時，從 WhatsApp 切到 Telegram，再點入文字欄，確認 HybridIME 出現且可正常輸入。若再遇到注音，記下實際發生時間。需要對照紀錄時，用新程序的 `view.loaded` 確認 `diagnosticFormat` 至少為 7。有新崩潰報告時，再比較其終止原因與呼叫堆疊。

`makeKey` 的字型 transformer 預先計算並捕捉 `UIFont`，不捕捉控制器。先前 closure 呼叫 `self.controlKeyFontSize`，形成「控制器 → 按鍵 → configuration transformer → 控制器」強引用循環，使舊控制器及其資源無法只靠外部引用釋放。此處已移除該循環；是否還有其他保留路徑、實際記憶體是否改善，以及是否影響前景／背景切換後的鍵盤異常，仍需實機驗證，不能視為已證實的注音畫面修復。

格式 4 在 `viewDidDisappear` 才清理，保留退場動畫期間的介面；重複消失回呼不會重複執行同一輪清理。清理取消滑動解碼及長按刪除、重設暫存組字、清除控制器及詞典的重建式快取（沿用 `OfflineLexicon.releaseCaches()` 釋放 SQLite 可回收記憶體），移除按鍵列、候選按鈕及放大鍵帽，並清除 `swipeLetterButtons`、Return／Space 按鈕等引用。輕量的外層 stack／候選捲動容器、手勢及既有 SQLite 連線保留，不刪除學習資料。放大鍵帽改為首次按住按鍵時才建立，消失時移除。

格式 6 令 `keepsKeyboardResources` 初值為 false；`viewDidLoad` 只建立外殼及手勢（含適用版本的診斷入口），不建立完整按鍵列或候選 placeholder。`viewWillAppear` 才啟用資源建立，按目前版面及既有字母／數字／符號頁首次建立或重建按鍵與候選列，不會只因重建 UI 就初始化詞典。未準備顯示及隱藏清理後的版面／文字回呼不會重新建立按鍵／候選按鈕，直到下一次即將顯示。地球鍵需求仍延後至 `viewDidAppear` 後查詢。中途取消顯示但未收到 `viewDidDisappear` 的控制器，若仍存活，完整按鍵可能保留至下次清理或控制器結束；不宣稱消除所有保留情況。

格式 6 另在 `deinit` 取消尚存的滑動 Task，將 root、按鍵／候選 stack、手勢、圖層及浮層引用交給 main actor 的清理 Task。只停用 `configureInterface` 建立並追蹤的高度及四邊約束，移除自建 root、清空按鍵／候選／root 的 arranged subviews，解除自建滑動手勢的回呼及目標並移除其圖層、放大鍵帽和診斷浮層。不依賴已收到消失回呼，也不更改系統容器或 UIKit 私有欄位。尚未載入 view 時這些操作亦可安全執行；Task 不會強迫讀取控制器的 `view`。

2026-11-21 的實機 Allocations 及後續記憶體圖確認了「控制器已釋放但自建 UI 仍存活」的現象；圖中可見 UIKit 的 `UIInputView` 與其內容視圖雙向強引用，並經 subview 陣列持有自建 root／按鍵。這是此次資源清理的依據，不代表已量化 12:05 Jetsam 前的所有增長，也不代表此改動已在裝置驗證。應比較新版在相同操作後仍存活的按鍵、標籤、約束數量及程序用量，而非只比較控制器數量。

`phys_footprint` 是整個鍵盤 extension 程序的用量，並非單一控制器或快取的配置大小；其他控制器、UIKit／CoreAnimation、allocator 保留頁面及已取消但尚未結束的工作，均可能影響前後差值。清理不保證立即降低用量；單次差值不能當作釋放了多少物件或證明已消除 Jetsam。`autoreleasepool` 只協助釋放本次清理產生的暫存引用及可釋放物件，不能強制系統收回全部頁面。

手動驗證記憶體清理時，安裝目前版本後，在 WhatsApp 多次鎖屏／解鎖、切換前景／背景、收起／叫出鍵盤，再匯出報告。核對首次及重新顯示時的 `memory.resourcesRestored`、消失後的 `memory.resourcesReleased`，以及控制器結束後 `controller.released appInterfaceDetached=true`；若系統建立新 controller，應看到新一輪 `view.loaded`。另驗證首次鍵盤的高度及按鍵是否完整、正常點按、滑動、候選、長按刪除、放大鍵帽、數字／符號頁、橫直向切換及中途取消退場後的顯示。觀察相同程序 session 中的記憶體趨勢、`liveLoadedControllers` 及 `controller.released`；程序 session 更換後需分開比較。單次數值、短時間沒有釋放或缺少事件，都不足以判定洩漏已解決或仍存在。上述生命週期重建、實際記憶體差值及輸入功能仍待實機驗證；本次未執行 App Build/Test，由使用者手動進行。

iPhone 收集方法（毋須 Mac 或「允許完整取用」）：

1. 在主 App 的「鍵盤診斷」確認「顯示鍵盤診斷按鈕」已開啟，重新叫出 HybridIME。
2. 遇到問題時，記下實際時間及使用中的 App。在備忘錄開啟空白筆記，切到 HybridIME，點「診斷」。需要時按「剛才變成注音」標記回報時間。
3. 點「插入診斷報告」，再由備忘錄分享。

簽署時，確認 Apple Developer 帳戶的 App Group 同時指派給 iOS 主 App 與鍵盤 extension。真機驗證時，關閉完整取用，分別確認開關兩個狀態、再次叫出鍵盤、跨程序保留及插入報告。隱藏按鈕時可用整行候選列，診斷仍會記錄。

若另有 Mac，也可用 Console 選取已連接的 iPhone 並開始串流，以 `KeyboardDiagnostic` 或上述 subsystem 篩選；這只是額外收集方式。

限制：HybridIME 沒有注音版面，但無法直接觀察系統選了哪個其他鍵盤，也無法攔截系統底部地球鍵。消失事件可能來自收起鍵盤、換 App、系統代用鍵盤或切換輸入法，不能單憑它證明原因。新的程序 session 只代表程序曾重啟，必須配合系統終止／Jetsam 紀錄才可判斷原因。系統日誌由 iOS 管理；本機日誌有輪替上限，強制終止或儲存失敗仍可能缺少最後事件，完整性不保證。這項診斷並非修復或自動故障偵測。iPhone 的開關同步、鍵盤匯出、跨程序保存及實機事件仍需手動驗證。

## 11. 安全性與隱私

- 一般輸入使用離線詞庫與本機學習。剪貼簿同步由使用者啟用並使用 Apple CloudKit 私人資料庫。
- iOS 的 App Group 保存剪貼簿紀錄、診斷按鈕設定與可供主 App 匯出的診斷副本。離線詞典與學習有各自的儲存路徑，毋須開啟完整取用。
- 靜態 SQLite 是唯讀；學習 SQLite 位於本機，但沒有應用程式層級加密。
- 鍵盤的隱私權資訊清單宣告不追蹤且不收集資料，並依 SystemBootTime 理由 `35F9.1` 使用 `systemUptime` 進行本機 Shift 雙擊時間判斷。
- 宿主應用程式說明學習資料保留在鍵盤延伸功能的本機容器、不會傳送，且刪除應用程式（及其延伸功能）後會移除。它也說明在安全欄位、電話／姓名-電話欄位，或宿主停用第三方鍵盤的欄位中，iOS 會使用系統鍵盤。
- macOS App Sandbox 是目前 InputMethodKit 建置目標設定的一部分，且已停用。強化執行期已啟用，但本文件不將此設定等同於已驗證的簽署發行版。
- SQL 查詢值使用準備好的繫結。資料集資料表／欄位選擇器是內部固定字串。
- 宿主文字僅供候選上下文與替換防護使用，該內容不參與剪貼簿同步。
- 沒有可檢視或清除學習資料的 UI，也沒有針對不同代碼／上下文的文件化保留期限。只有每個已學習中文上下文的候選數量受到限制。
- `Scripts/release.sh` 中存在發行簽署、公證、封裝釘選與 Gatekeeper 檢查；一般開發不會執行這些外部驗證，其存在也不代表發行版已完成。

## 12. 測試

Xcode 專案沒有測試建置目標。測試涵蓋由獨立腳本提供：

| 測試工具 | 涵蓋範圍 | 外部服務 |
| --- | --- | --- |
| `Scripts/test_static_lexicon.swift` | 倉頡候選順序／限制、雙語查詢、批次最長比對、中文／英文聯想測試資料 | 無 |
| `Scripts/test_cangjie_decoder.swift` | 倉頡 prefix 解碼、完整碼保存、去重與候選上限 | 無；唯讀隨附 DB |
| `Scripts/test_user_learning_store.swift` | macOS 學習結構與讀寫行為 | 無；暫存 SQLite |
| `Scripts/test_mac_dictionary.swift` | macOS 詞彙 + 聯想整合與學習重新排序 | 無；暫存 SQLite |
| `Scripts/test_keyboard_user_learning_store.swift` | iOS 學習結構、替換與完整性 | 無；暫存 SQLite |
| `Scripts/check_swipe_decoder.swift` | 57 項英文／倉頡幾何、中英文選擇、原始滑過字母、重複字根、抖動、無效路徑與限制值檢查 | 無；合成座標，不含 UIKit |
| `Scripts/verify_static_lexicon.swift` | 唯讀完整性、版本、表次序、固定倉頡結構／列數，以及雙語／聯想來源完全相等 | 無；以唯讀方式開啟隨附 DB |

代表性指令只使用 `/tmp` 輸出：

```sh
swiftc -parse-as-library -module-cache-path /tmp/hybridime-module-cache-swipe \
  HybridIMEKeyboard/SwipePathDecoder.swift Scripts/check_swipe_decoder.swift \
  -o /tmp/hybridime-check-swipe
/tmp/hybridime-check-swipe

swiftc -parse-as-library -module-cache-path /tmp/hybridime-module-cache-verify \
  Scripts/verify_static_lexicon.swift -lsqlite3 -o /tmp/hybridime-verify-static
/tmp/hybridime-verify-static

swiftc -module-cache-path /tmp/hybridime-module-cache-static \
  HybridIME/StaticLexicon.swift Scripts/test_static_lexicon.swift \
  -lsqlite3 -o /tmp/hybridime-test-static
/tmp/hybridime-test-static HybridIMEKeyboard/LexiconData/hybridime-lexicon.sqlite3

swiftc -O -module-cache-path /tmp/hybridime-module-cache-decoder \
  HybridIME/StaticLexicon.swift HybridIME/UserLearningStore.swift \
  HybridIME/SmartCandidateRanker.swift HybridIME/CangjieDecoder.swift \
  Scripts/test_cangjie_decoder.swift \
  -lsqlite3 -o /tmp/hybridime-test-decoder
/tmp/hybridime-test-decoder \
  HybridIMEKeyboard/LexiconData/hybridime-lexicon.sqlite3

swiftc -module-cache-path /tmp/hybridime-module-cache-learning \
  HybridIME/UserLearningStore.swift HybridIME/SmartCandidateRanker.swift \
  Scripts/test_user_learning_store.swift \
  -lsqlite3 -o /tmp/hybridime-test-learning
/tmp/hybridime-test-learning

swiftc \
  -module-cache-path /tmp/hybridime-module-cache-mac \
  HybridIME/StaticLexicon.swift \
  HybridIME/UserLearningStore.swift \
  HybridIME/BilingualDictionary.swift \
  HybridIME/AssociationDictionary.swift \
  Scripts/test_mac_dictionary.swift \
  -lsqlite3 -o /tmp/hybridime-test-mac-dictionary
/tmp/hybridime-test-mac-dictionary \
  HybridIMEKeyboard/LexiconData/hybridime-lexicon.sqlite3

swiftc -module-cache-path /tmp/hybridime-module-cache-keyboard \
  HybridIMEKeyboard/KeyboardUserLearningStore.swift \
  HybridIMEKeyboard/SmartCandidateRanker.swift \
  Scripts/test_keyboard_user_learning_store.swift \
  -lsqlite3 -o /tmp/hybridime-test-keyboard-learning
/tmp/hybridime-test-keyboard-learning
```

### 本次工作已驗證

剪貼簿與診斷更新後，macOS、iOS 主 App 與鍵盤延伸功能均通過 Swift 靜態型別檢查。專案設定、Info.plist、entitlements 與鍵盤隱私權資訊清單通過 `plutil -lint`。Xcode Build/Test 由使用者手動執行，跨 App 貼上、圖片預覽、診斷匯出及 iCloud 同步仍待裝置驗證。

2026-10-21 的 macOS 1.5.1（組建編號 20261021）發行封裝：

- 發行腳本的部署版本檢查改用 `awk` 欄位比較；zsh 語法檢查、既有 universal archive，以及版本不符、缺少／多出版本資料、版本後綴與空白差異等隔離案例通過。先前 Terminal 中 `rg` 計數檢查失敗的原因尚未重現；既有 archive 的 x86_64 與 arm64 均為 `minos 26.0`。
- 使用者自行執行腳本並回報最後的 `Release artifacts are ready:`。依腳本流程，此回報涵蓋 Debug／Release build、靜態分析、Developer ID archive、App／DMG 簽署與公證、Staple、Gatekeeper、DMG 掛載與內容比對；代理沒有重新執行上述流程。
- 代理唯讀檢查該次工作目錄內的 `app-notary.plist` 與 `dmg-notary.plist`，兩者 `status` 均為 `Accepted`；另重新計算 `HybridIME-v1.5.1.dmg` 的 SHA-256，與 checksum 檔案一致：`8f0d278aaa704d560727560a54c3f809b61be5cc1618348903ae4f4334f0358b`。
- 本次封裝不證明真實文字用戶端的功能、iOS／iPadOS 裝置行為或 GitHub 公開下載已通過驗證。發佈前須保留成品並完成手動功能驗證，確認 tag 包含對應建置輸入；建立 tag 不會自動納入未提交的腳本修改。

2026-10-25 的 Safari URL 欄首字母接回修正：

- 使用者回報輸入 `egi` 預期取得「法」，但只解碼 `gi`。靜態檢查發現首鍵接回要求零長度選取，與 Safari URL 欄可能選取自動完成尾段的狀態不相容；此為依程式碼推斷的原因，尚未取得執行期追蹤確認。
- Safari／Safari Technology Preview 的首字母接回改為允許選取尾段，仍要求選取起點位於首字母末端、回讀字元吻合，且用戶端及前景程序一致。標點及其他瀏覽器維持原有條件。
- 控制器的 Swift 語法解析與 `git diff --check` 通過。未執行 Build/Test、安裝或 Safari 操作；由使用者手動建置並驗證 URL 欄的 `egi → 法`，以及 Google Sheets 首鍵文字及符號輸入。

2026-10-22 的 macOS 瀏覽器符號首鍵修正：

- 將既有瀏覽器首字母傳遞流程延伸至符號；確認用戶端、前景程序、回讀文字及游標一致後，沿用已插入的符號建立候選與替換範圍，避免重複送字。
- `swiftc -frontend -parse HybridIME/InputMethodController.swift` 與 `git diff --check` 通過。未執行 Xcode Build/Test、安裝或瀏覽器操作；由使用者手動編譯並驗證 Google Sheets 尚未編輯儲存格時的符號、`=` 公式及候選切換。

2026-10-21 的 Safari Google Sheets 起始輸入修正：

- 使用者依序測試單擊與雙擊空白儲存格；暫時診斷分別取得初始選取範圍 `(0,1)` 與 `(0,0)`。單擊時原有條件產生 `browser.skip.selection`，未把首個原始字母按鍵傳給 Safari。
- 新增 Safari `(0,1)` 原始按鍵傳遞分支後，使用者回報「成功了，可以輸入文字和數字」。此為使用者實際操作回報，未單獨確認中文候選替換、其他瀏覽器或 `=` 公式模式。
- 暫時的 `OSLog` 診斷、事件計數及追蹤呼叫已移除，保留瀏覽器輸入修正。移除診斷後的 Swift 語法解析與 `git diff --check` 通過；該清理版本尚未重新取得使用者的執行期驗證。
- 本次代理未執行 Xcode Build/Test、安裝或重啟；建置及安裝由使用者自行處理，沒有據此宣稱 SDK 型別檢查、簽署或發行驗證通過。

2026-10-21 的 `dup → 想`、英文詞彙過濾與滑動原文修正：

- 隨附 `check_swipe_decoder.swift` 的 57 項獨立幾何與中英文選擇檢查通過，涵蓋 `dup／duiop`、稀疏及密集路徑、途中滑過字母、抖動、重複字母與長英文比較，並新增四種鍵列比例、`u` 附近偏移及真正 `dip` 轉折的回歸。解碼器的 Swift 5 strict-concurrency 型別檢查、控制器與解碼器的語法檢查及 whitespace 檢查通過。
- 額外 60 項暫存流程檢查使用從目前控制器擷取的函式、實際字庫／Core Text 解碼器與隔離的 SQLite 學習庫，驗證 `dup／duiop → 想`、Shift-Space 原文替換、正常英文、與路徑吻合的明確英文偏好、已有 `dip` 學習但路徑仍為 `dup`、`u` 附近偏移、Shift／Caps Lock、`mks → 功、勁`、取消藍色學習及文件快照保護。系統英文拼字詞彙、鍵盤幾何、文字代理及畫面更新使用替身；沒有讀寫裝置上的正式學習資料。此暫存檢查不是永久測試套件。
- 未執行 Xcode Build/Test、Simulator／CoreSimulator 或實機驗證。`UITextChecker` 的裝置詞彙、UIKit 回呼與 Shift-Space 實際替換仍須手動驗證；本機檢查不證明 iOS SDK 型別相容性或真實手勢準確度。

2026-10-20 的 iOS／iPadOS 滑動、共用候選、字典優先及精確碼首選修正：

- 當時隨附 `check_swipe_decoder.swift` 的 12 項獨立幾何檢查通過；相關 Swift 原始碼語法檢查與 whitespace 檢查通過。
- 額外的 69 項暫存檢查使用目前控制器函式、解碼器、排序器、標點邏輯及隨附資料，驗證共用候選／動作序列、`mks`／`hqi`、替換安全、英文與字典優先等回歸。UI、文字代理、字型及該組學習儲存庫使用替身；這些暫存檢查不屬於儲存庫內的永久測試套件。
- 另有 11 項暫存檢查使用實際 `KeyboardUserLearningStore` 與 SQLite，驗證逐字 `toog` 選「難」後的寫入、再次組字首選判定、次數、重新開啟資料庫、無效歷史字排除及同碼其他字。資料庫位於 `/tmp`；UI／文字代理／字型仍為替身，沒有讀寫裝置上的正式學習資料。
- 本次沒有執行 Xcode Build/Test、Simulator／CoreSimulator、真機安裝或驗證。離線結果不證明 SDK 型別相容性、實際藍色顯示、HEIC 截圖的候選排版、UIKit 回呼順序、手勢準確度或裝置效能。

2026-09-19 的四碼候選調整與本機 Debug 安裝：

- macOS 與 iOS 候選排序器均將首字根 fallback 限於二至三碼；`mrko` 的詞庫 descendant 為 `mrkoo → 硤`，兩平台已加入對應回歸檢查。Swift 語法檢查及 `git diff --check` 通過；本次未由代理執行 Xcode Build 或 Test。
- 使用者回報在 Xcode 以 `HybridIME` scheme Run、Stop 後切換至 ABC、結束 HybridIME 程序、複製 Debug App、重新註冊 LaunchServices、重啟 `TextInputMenuAgent` 並從正式路徑啟動，輸入法已正常使用。此回報未單獨提供 `mrko` 候選內容或簽署驗證結果。

2026-09-12 的 Google Sheets `=` 相容性修正與本機安裝完成以下歷史驗證（該次空閒狀態直接傳遞 `=` 的行為已由目前的四項標點候選流程取代，不代表目前版本的相容性驗證）：

- `InputMethodController.handle` 在 `event.characters == "="` 且沒有任何 active composition 時回傳 `false`，其餘標點及組字中的 `=`／`＝` 候選路徑維持不變。
- `xcrun swiftc -parse HybridIME/InputMethodController.swift` 與 `git diff --check` 通過；修正只新增於 macOS `InputMethodController.swift`。
- universal macOS Release 1.4.0（組建編號 20260912）以 `Developer ID Application: Yan Yin Yu (WX793X49GJ)` archive 成功；嚴格 codesign、arm64／x86_64、套件與 InputMethodKit metadata，以及隨附 SQLite `integrity_check=ok`／schema 2 均通過。

2026-09-13 的引號鍵帽、候選與本機安裝完成以下驗證：

- iOS `123` 頁面的單引號與雙引號鍵帽改為 `‘`、`“`，一般版面與寬版 iPad 同步；寬版向下輕掃仍輸入 `{`、`}`。
- macOS 與 iOS 的 ASCII／彎引號輸入共用候選規則：`'` 或 `‘` 對應 `‘`、`'`、`` ` ``，`"` 或 `“` 對應 `“`、`"`；第一項是立即插入的預設值，候選不加「半／全」標籤。
- `xcrun swiftc -parse HybridIME/InputMethodController.swift HybridIMEKeyboard/PunctuationStrategy.swift` 與 `git diff --check` 通過；沒有執行單元測試、UI 測試或 iOS 裝置／Simulator 驗證。
- universal macOS Release 1.4.0（組建編號 20260913）以 `Developer ID Application: Yan Yin Yu (WX793X49GJ)` archive 並安裝；正式 App 嚴格 codesign、hardened runtime、安全時間戳、arm64／x86_64、套件與 InputMethodKit metadata，以及隨附 SQLite `integrity_check=ok`／schema 2 均通過。正式執行檔 SHA-256 為 `33618c6f15f66dada30dfc4817d1c75f6c287c5f77c7fbed8d70a9fc9201ee30`。
- 舊 App 已備份至 `~/Library/Application Support/HybridIME Installer Backups/HybridIME-1.4.0-20260913-before-ascii-quote-fix-20260913-110532.app`；使用者學習資料未移動。LaunchServices 重新註冊、`TextInputMenuAgent` 重啟、正式路徑程序及 InputMethodKit endpoint 建立均已確認，且沒有新的 HybridIME crash report。
- 上述證據只驗證原始碼解析、建置 artifact、簽署、安裝與啟動；macOS 真實文字欄的候選內容／次序，以及 iOS 重新建置安裝後的鍵帽與候選行為仍需手動確認。
- 正式安裝 app 與 archive 的執行檔 SHA-256 均為 `e95b94fd8c84246b08ce3f04c58c713bb7147ae3741f86865cf1f2968f5f4129`；舊版 1.3.0（組建編號 20260908）已移至 `~/Library/Application Support/HybridIME Installer Backups/`，沒有移動或修改使用者學習資料庫。
- 新版已重新註冊 LaunchServices、重啟 `TextInputMenuAgent` 並由正式路徑啟動；InputMethodKit `setxpcendpoint` 已建立，且沒有新的 HybridIME crash report。當時系統選取的是美式鍵盤，因此這些結果不證明 Google Sheets 的實際公式輸入；仍需切回 HybridIME，單擊儲存格後輸入 `=` 手動確認。

2026-09-10 的 macOS InputMethodKit crash 修正與本機安裝完成以下驗證：

- 已安裝的 1.2.0（組建編號 20260830）曾在系統接管組字狀態時以 `EXC_BREAKPOINT / SIGTRAP` 崩潰；堆疊為 `swift_unknownObjectRetain → composedString(_:) → updateComposition() → resetState → releaseCompositionForSystemTakeover → handle(_:client:)`。
- macOS 直接插字架構已移除所有 `updateComposition()` 呼叫，`resetState` 保留原有 buffer、直接組字範圍、候選、標點、聯想與候選視窗清理，`composedString(_:)` 改為明確回傳 `NSString`。
- 2026-09-10 當時的 universal macOS Release 1.3.0（組建編號 20260908）以 `Developer ID Application: Yan Yin Yu (WX793X49GJ)` archive 成功；`codesign --verify --deep --strict` 通過，包含 arm64 與 x86_64，執行檔 SHA-256 為 `0365529ed25e0f729b0f6c133fdb19d90c26d714ec4fc2ec97e86772a6ebc093`。
- archive 及正式安裝 app 的版本、套件識別碼、`InputMethodConnectionName`、controller class 與執行檔雜湊一致；隨附 SQLite 通過 `integrity_check=ok`、schema 2，且與儲存庫 canonical SQLite 的 SHA-256 相同。
- 修正版已安裝至 `~/Library/Input Methods/HybridIME.app`，重新註冊 LaunchServices、重啟 `TextInputMenuAgent` 並啟動新程序；統一日誌確認 set/get XPC endpoint 連線建立，安裝後沒有產生新的 HybridIME crash report。
- 上述結果證明本次建置、簽署、安裝、註冊及 endpoint 建立成功，不代表真實文字用戶端的按鍵輸入、候選呈現、提交或原崩潰操作序列已完成驗證。

2026-09-12 的 prefix 候選與本機安裝完成以下驗證：

- `StaticLexicon` 的索引 range 查詢在執行中的 macOS 輸入法分別為 `e` 取得 1,693 筆、`eb` 取得 87 筆、`ebc` 取得 8 筆、`ebcn` 取得 1 筆；解碼器改用 eager 迴圈後不再於 Release 路徑遺失結果。
- 經使用者在真實文字欄輸入後，限定診斷版的候選視窗收到 `e → 水、測…`、`eb → 測、深、㳉…`、`ebc → 測、深、瀃、濺、浫、浻、滘、瀴…`、`ebcn → 測…`；這是候選資料送達視窗的證據，不等同於所有宿主應用程式的顯示與提交驗證。
- `good` 空 prefix 不注入 `g → 土`，以及未學習完整碼 `qwlj → 擇` 不注入 `q → 手`，均由 macOS 與鍵盤版 `-O` 排序回歸測試覆蓋；純 descendant 的 `ebc` 仍保留首字根 fallback。
- `test_static_lexicon.swift`、`test_cangjie_decoder.swift`、`test_user_learning_store.swift` 與 `test_keyboard_user_learning_store.swift` 均以 `-O` 通過；`git diff --check`、Swift 語法檢查及診斷字串移除檢查通過。
- 移除診斷碼後的 universal macOS Release 1.3.0（組建編號 20260908）以 Developer ID archive 並安裝成功；archive 與安裝執行檔 SHA-256 均為 `767eb221ea731e7c917e43a38c21723d5e2d53eab0aa75fbd56b5caf4b9f81d2`，簽署嚴格驗證、arm64／x86_64 架構及隨附 SQLite `integrity_check=ok`／schema 2 均通過。安裝後程序成功啟動且沒有新的 HybridIME crash report；乾淨版的 `good`／`qwlj` 畫面仍需使用者手動確認。

本次 schema 2 倉頡遷移已完成以下驗證：

- `verify_static_lexicon.swift` 通過 `integrity_check`、`user_version=2`、`cangjie → association → bilingual` 表次序、固定 33,318 筆倉頡結構，以及雙語／聯想來源完全相等檢查；資料列分別為 33,318、244,887 及 177,594。
- 四個獨立 Swift 測試工具全部通過；靜態詞彙測試涵蓋倉頡大小寫正規化、候選順序與限制。
- 未簽署 macOS Debug 及通用 iOS Simulator Debug 建置通過。兩個建置產品內的 SQLite 均回報 `integrity_check=ok`、schema 2、預期三表次序及 33,319 筆倉頡資料，並且不含 `hybrid-cangjie5.dict.tsv`。
- universal macOS Debug 版本 1.2.0（組建編號 20260821）另以 `Developer ID Application: Yan Yin Yu (WX793X49GJ)` 簽署並安裝至 `~/Library/Input Methods/HybridIME.app`；安裝後 `codesign --verify --deep --strict` 通過，隨附 SQLite 與儲存庫版本的 SHA-256 相同，且回報 33,318 筆倉頡代碼與 36,862 個候選。
- 已安裝 App 重新註冊 LaunchServices、重啟 `TextInputMenuAgent` 並成功啟動 HybridIME 程序；最近的 InputMethodKit 日誌未出現錯誤或 `NO Endpoint`。這只驗證本機註冊與程序啟動，不代表真實文字輸入、候選呈現或提交行為已通過。
- `git diff --check` 通過。

以下另保留遷移前文件工作的歷史驗證背景：

- `xcodebuild -list` 找到全部三個建置目標與 scheme。沙盒執行也回報 CoreSimulator 服務不可用；仍完成 scheme 探索。
- 歷史 SQLite 唯讀檢查回傳 `integrity_check=ok`、`user_version=1`、177,594 個雙語資料列與 244,887 個聯想資料列；這是在倉頡遷移前的結果。
- 遷移前的驗證工具曾通過雙語與聯想來源相等性檢查；目前以 Swift 唯讀驗證器取代。
- 四個獨立測試工具全部通過：`StaticLexicon`、`UserLearningStore`、macOS 詞典整合與 `KeyboardUserLearningStore`。它們的二進位檔與暫存資料庫建立於 `/tmp`；受限制的環境要求將編譯器模組快取重新導向 `/tmp`。
- 未簽署的 macOS Debug 建置曾通過 arm64 與 x86_64；這是 schema 1 的歷史建置證據。
- 未簽署的通用 iOS 模擬器 Debug 建置曾通過 `HybridIMEiOS` 及其 `HybridIMEKeyboard` 相依項目；這是 schema 1 的歷史建置證據。
- 文件編輯後，`git diff --check`、plist／權限設定靜態檢查與 Markdown 程式碼圍欄檢查通過。

在 HEAD `56fcaa7` 的 2026-08-22 文件更新中，未簽署的通用 iOS 模擬器 Debug 建置再次通過 `HybridIMEiOS` 與 `HybridIMEKeyboard`，並編譯 arm64 與 x86_64 切片。這僅是編譯與套件驗證；未執行模擬器鍵盤啟用或手勢互動。

後續在 iOS 26 Simulator 與實體 iPhone 進行有限鍵盤切換診斷：宿主會在轉場期間以 required 高度約束暫時把 extension 根視圖由最終 260 點配置為較高 frame；最小空白鍵盤亦能重現，故不能歸因於 SQLite、解碼器或完整按鍵樹。公開 API 只能以 primary view 的 Auto Layout 約束要求最終高度，不能控制宿主的中途 frame。透明根視圖在 Simulator 的視覺檢查中可與系統底部材質銜接；這不代表跨裝置、外觀與宿主均已驗證。

### 外部未驗證

- macOS 真實文字用戶端的按鍵輸入、候選呈現與提交。
- 第三方 macOS 用戶端間的候選定位與替換。
- iOS 鍵盤的完整跨裝置、方向、外觀、記憶體使用量與宿主相容性矩陣。
- GitHub Release 公開下載、App Store 行為，以及後續變更重新產生的 Developer ID 成品；2026-10-21 的 macOS 發行成品證據僅限上述紀錄，不延伸為安裝後功能驗證。

## 13. 已知限制與技術債

- 驗證必須繫結至受測的確切檢出內容與建置輸入；先前的建置結果不能證明後續檢出內容的行為。
- 沒有將舊 `UserDefaults` 學習資料遷移至結構版本 1 SQLite 的機制。
- macOS 與 iOS 各自重複解碼器、詞典、聯想、排序與標點概念，而非匯入共享核心。
- `HybridIME/InputMethodController.swift`，尤其是 `HybridIMEKeyboard/KeyboardViewController.swift`，集中許多狀態機與 UI 職責。
- 靜態詞彙快取淘汰是 FIFO 而非 LRU，也沒有記憶體壓力回應。
- macOS 資源預載入沒有就緒狀態、進度 UI 或重試。
- iOS 替換依賴宿主上下文與立即插入／刪除行為，而非標記文字組字。
- iOS 緊湊版面依 `needsInputModeSwitchKey` 決定是否建立地球鍵，並將自訂按鈕的切換／長按選取交給 `handleInputModeList(from:with:)`；寬版 iPad 仍固定建立自訂地球鍵，不同寬度、方向與已啟用鍵盤組合下的實際顯示仍需持續驗證。
- iPad 在 700 點邊界的寬版版面切換、11.25 格原生式幾何、Light／Dark 外觀、堆疊符號標籤，以及 12 點替代符號輕掃預覽／提交互動，在模擬器與裝置上的視覺及行為仍未驗證。
- iOS Delete 長按的 0.35 秒啟動門檻與 0.08 秒重複間隔尚未經實機驗證，仍需確認連續刪除速度與放開停止的手感。
- iOS 垂直游標備援會估算每行十個字元，無法得知視覺換行。
- 沒有可清除學習資料的設定 UI；記錄數量沒有全域上限或修剪政策。
- SQLite 執行錯誤大多靜默處理，除初始結構建立外沒有遷移。
- 沒有設定 XCTest、UI 測試、CI、靜態檢查、格式化工具、效能測試或延伸功能記憶體預算測試。
- 當解析後 macOS `HybridIME` scheme 的 Debug 或 Release 設定偏離版本 `1.5.1`、組建編號 `20261021`、部署目標 `26.0`、預期建置目標或套件識別碼時，`Scripts/release.sh` 會硬停止。
- 專案簽署包含特定擁有者的開發團隊；在其他開發者選取自己的團隊前，檢出內容的可攜性會降低。
- 儲存庫沒有全專案的原始碼授權。

## 14. 設計決策

- **離線優先：**隨附資料與本機學習避免網路依賴，讓 iOS 鍵盤不需完整存取權也能運作。
- **大型索引使用 SQLite：**倉頡、雙語與聯想資料內容維持精簡、可查詢，並由小型快取限制大小，避免急切載入 TSV 至物件。
- **固定倉頡 canonical table：**有順序的倉頡資料只保存在版本控制的 SQLite `cangjie` 表；更新工具拒絕修改它，避免意外重排或重建候選。
- **失敗即拒絕的文字替換：**範圍／尾綴防護寧可拒絕替換，也不在狀態過期後刪除宿主內容。
- **平台配接器分離：**InputMethodKit 與 `UITextDocumentProxy` 具有不同的生命週期與文字編輯契約；目前的重複實作讓差異保持明確，但增加維護成本。
- **以頻率及最近使用為基礎的學習：**可預測的次數／時間排序比不透明的統計模型簡單，但不使用周遭語言上下文。
- **啟動時不自動註冊 macOS：**安裝與文字輸入註冊保持外部處理，因此每次啟動都不會嘗試啟用輸入來源。
- **發行預檢在偏移時停止：**版本、識別碼、資源、簽章與公證檢查設計為在發佈不一致成品前先失敗。

## 15. 未來開發

以下是根據目前延伸功能端點推導出的 **計畫中／尚未實作** 建議，不是已承諾的路線圖：

- 將與平台無關的解碼、詞彙、聯想、排序與標點政策抽取至共享 Swift 模組，同時保留分離的 IMK 與鍵盤配接器。
- 在變更 `PRAGMA user_version` 前，加入從舊版 `UserDefaults` 與未來 SQLite 版本的明確結構遷移。
- 將 `KeyboardViewController` 拆分為組字、持久化、候選呈現與按鍵版面元件。
- 圍繞目前的獨立案例加入 XCTest 建置目標與測試資料包，另加入 iOS 延伸功能記憶體／啟動與宿主上下文測試。
- 加入清除學習資料的使用者控制項，以及有上限的保留／修剪政策。
- 在不記錄輸入文字的前提下，公開資源就緒狀態與診斷狀態。
- 實際發行前保留預檢、簽章、公證、資源與公開成品驗證邊界，並為每項外部狀態變更取得個別核准。

任何重構都必須保留離線運作、參數化 SQLite 值、平台容器分離、失敗即拒絕的宿主替換與第三方歸屬檔案。

## 授權與歸屬聲明

找不到全專案 `LICENSE`，因此本文件不對原始碼再散布權作任何聲明。

隨附資料集各自保留獨立條款：

- Rime Cangjie：請參閱 `HybridIME/CangjieData/LICENSE-Rime-Cangjie.txt` 與 `HybridIME/CangjieData/NOTICE.txt`；隨附 SQLite 的副本位於 `HybridIMEKeyboard/LexiconData/`。
- CC-CEDICT：請參閱 `HybridIME/DictionaryData/LICENSE-CC-CEDICT.txt` 與 `HybridIME/DictionaryData/NOTICE-CC-CEDICT.txt`。
- Rime Essay 與 Tatoeba：請參閱 `HybridIME/AssociationData/` 中的聲明與授權。
- iOS 隨附詞彙在 `HybridIMEKeyboard/LexiconData/` 下包含對應副本。
