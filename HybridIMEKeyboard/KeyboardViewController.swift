import UIKit
import SwiftUI
import OSLog
import Darwin
import UniformTypeIdentifiers

enum KeyboardClipboardStorage {
    private static let queue = DispatchQueue(label: "com.sunny.inputmethod.hybridime.keyboard-clipboard", qos: .utility)

    static func perform<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: autoreleasepool(invoking: work)) }
        }
    }
}

@MainActor
final class KeyboardViewController: UIInputViewController {
    private final class ClipboardHistoryButton: UIButton {
        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            let gapBelowButton = CGRect(x: bounds.minX, y: bounds.maxY, width: bounds.width, height: 5)
            return super.point(inside: point, with: event) || gapBelowButton.contains(point)
        }
    }

    private final class KeyboardRootStackView: UIStackView {
        // Only constraints installed by this controller, including its height.
        // Keep them with the root so deinit can transfer one actor-isolated
        // resource to cleanup without retaining the controller or its inputView.
        var attachmentConstraints: [NSLayoutConstraint] = []
        weak var clipboardHistoryButton: ClipboardHistoryButton?

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            let hit = super.hitTest(point, with: event)
            // The gap is outside the candidate row. Keep normal hits on other controls.
            guard hit == nil || hit === self,
                  !isHidden, isUserInteractionEnabled, alpha >= 0.01, bounds.contains(point),
                  let button = clipboardHistoryButton, button.isEnabled,
                  let buttonHit = button.hitTest(button.convert(point, from: self), with: event)
            else { return hit }
            return buttonHit
        }

        func detachFromInputView() {
            NSLayoutConstraint.deactivate(attachmentConstraints)
            attachmentConstraints.removeAll()
            removeFromSuperview()
        }
    }

    private final class KeyboardStackView: UIStackView {
        let swipeTrail = CAShapeLayer()
    }

    private final class KeyPreviewView: UIView {
        private let shapeLayer = CAShapeLayer()
        private let titleLabel = UILabel()
        private let subtitleLabel = UILabel()
        private let labels = UIStackView()

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            layer.shadowColor = UIColor.black.cgColor
            layer.shadowOpacity = 0.22
            layer.shadowRadius = 1.5
            layer.shadowOffset = CGSize(width: 0, height: 1)

            shapeLayer.fillColor = UIColor.systemBackground.cgColor
            layer.insertSublayer(shapeLayer, at: 0)

            titleLabel.textColor = .label
            titleLabel.textAlignment = .center
            subtitleLabel.font = .systemFont(ofSize: 32, weight: .regular)
            subtitleLabel.textColor = .secondaryLabel
            subtitleLabel.textAlignment = .center

            labels.axis = .vertical
            labels.alignment = .center
            labels.spacing = -8
            labels.isUserInteractionEnabled = false
            labels.translatesAutoresizingMaskIntoConstraints = false
            labels.addArrangedSubview(titleLabel)
            labels.addArrangedSubview(subtitleLabel)
            addSubview(labels)
            NSLayoutConstraint.activate([
                labels.centerXAnchor.constraint(equalTo: centerXAnchor),
                labels.centerYAnchor.constraint(equalTo: topAnchor, constant: 33),
                labels.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 4),
                labels.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
            ])
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        func show(
            title: String,
            subtitle: String?,
            sourceSize: CGSize,
            usesHorizontalLabels: Bool
        ) {
            titleLabel.text = title
            subtitleLabel.text = subtitle
            subtitleLabel.isHidden = subtitle == nil
            labels.axis = subtitle != nil && usesHorizontalLabels ? .horizontal : .vertical
            labels.spacing = subtitle != nil && usesHorizontalLabels ? 2 : -8
            titleLabel.font = .systemFont(
                ofSize: subtitle == nil ? 31 : (usesHorizontalLabels ? 22 : 32),
                weight: .regular
            )
            subtitleLabel.font = .systemFont(
                ofSize: usesHorizontalLabels ? 22 : 32,
                weight: .regular
            )
            let stemWidth = min(sourceSize.width, bounds.width - 20)
            let stemLeft = (bounds.width - stemWidth) / 2
            let stemTop = bounds.height - sourceSize.height
            let cornerRadius: CGFloat = 17
            let path = UIBezierPath()
            path.move(to: CGPoint(x: cornerRadius, y: 0))
            path.addLine(to: CGPoint(x: bounds.width - cornerRadius, y: 0))
            path.addQuadCurve(
                to: CGPoint(x: bounds.width, y: cornerRadius),
                controlPoint: CGPoint(x: bounds.width, y: 0)
            )
            path.addLine(to: CGPoint(x: bounds.width, y: stemTop - cornerRadius))
            path.addQuadCurve(
                to: CGPoint(x: bounds.width - cornerRadius, y: stemTop),
                controlPoint: CGPoint(x: bounds.width, y: stemTop)
            )
            path.addLine(to: CGPoint(x: stemLeft + stemWidth, y: stemTop))
            path.addLine(to: CGPoint(x: stemLeft + stemWidth, y: bounds.height - cornerRadius))
            path.addQuadCurve(
                to: CGPoint(x: stemLeft + stemWidth - cornerRadius, y: bounds.height),
                controlPoint: CGPoint(x: stemLeft + stemWidth, y: bounds.height)
            )
            path.addLine(to: CGPoint(x: stemLeft + cornerRadius, y: bounds.height))
            path.addQuadCurve(
                to: CGPoint(x: stemLeft, y: bounds.height - cornerRadius),
                controlPoint: CGPoint(x: stemLeft, y: bounds.height)
            )
            path.addLine(to: CGPoint(x: stemLeft, y: stemTop))
            path.addLine(to: CGPoint(x: cornerRadius, y: stemTop))
            path.addQuadCurve(
                to: CGPoint(x: 0, y: stemTop - cornerRadius),
                controlPoint: CGPoint(x: 0, y: stemTop)
            )
            path.addLine(to: CGPoint(x: 0, y: cornerRadius))
            path.addQuadCurve(
                to: CGPoint(x: cornerRadius, y: 0),
                controlPoint: CGPoint(x: 0, y: 0)
            )
            path.close()
            shapeLayer.path = path.cgPath
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            shapeLayer.frame = bounds
        }
    }

    private enum KeyboardPage {
        case letters
        case numbers
        case symbols
    }

    private enum ShiftState {
        case lowercased
        case uppercased
        case capsLocked
    }

    private enum KeyRole {
        case character
        case control
    }

    private enum KeyboardLayoutMode: Equatable {
        case compact
        case landscapePhone
        case wideIPad
    }

    private struct WideSymbolKey {
        let primary: String
        let alternate: String
    }

    private enum WideSymbolViewTag {
        static let labels = 7_001
        static let alternatePreview = 7_002
    }

    private struct PendingPunctuationSelection {
        let insertedText: String
        let definition: PunctuationDefinition
    }

    private enum CandidateAction {
        case cangjie(String, code: String)
        case raw(String)
        case dictionary(String)
        case translation(String, replacingPrefixCharacterCount: Int)
        case association(KeyboardAssociationDictionary.Suggestion)

        var text: String {
            switch self {
            case .cangjie(let text, _),
                 .raw(let text),
                 .dictionary(let text),
                 .translation(let text, _):
                text
            case .association(let suggestion):
                suggestion.text
            }
        }
    }

    // Only lifecycle and fixed UI metadata belong in these public log messages.
    // Never include document context, key characters, candidates, or host identifiers.
    private static let diagnosticLogger = Logger(
        subsystem: "com.sunny.inputmethod.hybridime.ios.keyboard",
        category: "KeyboardDiagnostic"
    )
    private static let diagnosticProcessSession = UUID().uuidString
    // Weak entries observe loaded controllers without keeping their views alive.
    private static let diagnosticControllers = NSHashTable<KeyboardViewController>.weakObjects()
    private let diagnosticControllerSession = UUID().uuidString
    private var diagnosticSequence = 0
    private var sharesDiagnosticsWithApp = false
    private weak var diagnosticButton: UIButton?
    private var diagnosticButtonVisibility: Bool?
    private var diagnosticPreferenceTask: Task<Void, Never>?
    private var diagnosticOverlay: UIView?
    private var emojiPanel: EmojiPanelView?
    private var diagnosticInsertInFlight = false

    private static func physicalFootprintBytes() -> UInt64? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size
        )
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return info.phys_footprint
    }

    private func recordMemoryTransition(_ event: String, before: UInt64?, after: UInt64?) {
        let beforeValue = before.map { String($0) } ?? "unavailable"
        let afterValue = after.map { String($0) } ?? "unavailable"
        let delta: String
        if let before, let after {
            delta = String(Int64(clamping: after) - Int64(clamping: before))
        } else {
            delta = "unavailable"
        }
        recordDiagnostic(
            event,
            details: "footprintBeforeBytes=\(beforeValue) footprintAfterBytes=\(afterValue) footprintDeltaBytes=\(delta)"
        )
    }

    deinit {
        // UIKit can retain inputView after its controller has gone away.
        // Transfer only app-owned UI and values to the main actor; never capture
        // the dying controller, call its methods, or access UIKit private fields.
        let controllerSession = diagnosticControllerSession
        let releasedAt = Date()
        let shareWithApp = sharesDiagnosticsWithApp
        let root = rootStack
        let keyboard = keyboardStackView
        let candidates = candidateStackView
        let gesture = swipeGesture
        let preview = keyPreview
        let overlay = diagnosticOverlay
        diagnosticPreferenceTask?.cancel()
        clipboardCaptureTask?.cancel()
        clipboardCloudSyncTask?.cancel()
        clipboardCloudRefreshTask?.cancel()
        swipeTask?.cancel()
        Task { @MainActor in
            autoreleasepool {
                overlay?.removeFromSuperview()
                preview?.removeFromSuperview()
                gesture.acceptsStart = nil
                gesture.removeTarget(nil, action: nil)
                keyboard.removeGestureRecognizer(gesture)
                keyboard.swipeTrail.removeFromSuperlayer()
                root.detachFromInputView()
                for stack in [candidates, keyboard, root] {
                    for child in stack.arrangedSubviews {
                        stack.removeArrangedSubview(child)
                        child.removeFromSuperview()
                    }
                }
            }
            KeyboardViewController.recordControllerReleased(controllerSession, at: releasedAt, shareWithApp: shareWithApp)
        }
    }

    private static func recordControllerReleased(_ controllerSession: String, at releasedAt: Date, shareWithApp: Bool) {
        let releaseTime = ISO8601DateFormatter().string(from: releasedAt)
        let liveCount = diagnosticControllers.allObjects.count
        let message = "event=controller.released pid=\(ProcessInfo.processInfo.processIdentifier) processSession=\(diagnosticProcessSession) controller=\(controllerSession) liveLoadedControllers=\(liveCount) releasedAt=\(releaseTime) appInterfaceDetached=true"
        diagnosticLogger.notice("\(message, privacy: .public)")
        KeyboardDiagnosticStore.shared.append(message, shareWithApp: shareWithApp)
    }

    private func recordDiagnostic(_ event: String, details: String = "") {
        diagnosticSequence += 1
        let liveCount = Self.diagnosticControllers.allObjects.count
        let message = "event=\(event) pid=\(ProcessInfo.processInfo.processIdentifier) processSession=\(Self.diagnosticProcessSession) controller=\(diagnosticControllerSession) sequence=\(diagnosticSequence) liveLoadedControllers=\(liveCount) visible=\(isKeyboardVisible) layout=\(layoutMode) page=\(currentPage) globe=\(showsInputModeSwitchKey) \(details)"
        Self.diagnosticLogger.notice("\(message, privacy: .public)")
        KeyboardDiagnosticStore.shared.append(message, shareWithApp: sharesDiagnosticsWithApp)
    }

    private func elapsedMilliseconds(since start: DispatchTime) -> UInt64 {
        (DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000
    }

    private var decoder: CangjieDecoder?
    private var loadedOfflineLexicon: OfflineLexicon?
    private var offlineLexicon: OfflineLexicon {
        if let loadedOfflineLexicon { return loadedOfflineLexicon }
        let lexicon = OfflineLexicon()
        loadedOfflineLexicon = lexicon
        return lexicon
    }
    private lazy var associationDictionary = KeyboardAssociationDictionary(
        lexicon: offlineLexicon
    )
    private let candidateScrollView = UIScrollView()
    private let candidateStackView = UIStackView()
    private struct ClipboardPreview {
        let changeCount: Int
        let text: String
        let title: String

        init(changeCount: Int, text: String) {
            self.changeCount = changeCount
            self.text = text
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let prefix = trimmed.prefix(8).lowercased()
            if (prefix.hasPrefix("https://") || prefix.hasPrefix("http://")),
               !trimmed.contains(where: \.isWhitespace),
               let url = URLComponents(string: trimmed),
               let host = url.host, !host.isEmpty {
                title = host
            } else {
                let excerpt = trimmed.prefix(121)
                let singleLine = excerpt.prefix(120).split(whereSeparator: \.isWhitespace).joined(separator: " ")
                title = excerpt.count > 120 ? singleLine + "…" : singleLine
            }
        }
    }

    private weak var clipboardCandidateControl: UIControl?
    private var clipboardHistoryButton: UIButton? { rootStack.clipboardHistoryButton }
    private var clipboardPanel: UIHostingController<ClipboardHistoryPanel>?
    private var clipboardCloudSyncTask: Task<Void, Never>?
    private var clipboardCloudRefreshTask: Task<Void, Never>?
    private var clipboardCloudSyncNeedsFollowUp = false
    private var clipboardDraft: ClipboardDraft?
    private var clipboardDraftBar: UIStackView?
    private var clipboardDraftLabel: UILabel?
    private static let clipboardImageNoticeText = "請在輸入欄長按，點選貼上。"
    private var clipboardImageNoticeChangeCount: Int?
    private var clipboardImageCopyInProgress = false

    private var typingDocument: any UITextDocumentProxy {
        if let clipboardDraft { return clipboardDraft }
        return textDocumentProxy
    }
    private let clipboardCapture = ClipboardHistoryCapture()
    private var clipboardCaptureTimer: Timer?
    private var clipboardCaptureTask: Task<Void, Never>?
    private var clipboardCaptureChangeCount: Int?
    private var clipboardPreview: ClipboardPreview?
    private var attemptedClipboardChangeCount: Int?
    private var clipboardPreviewTask: Task<Void, Never>?
    private var clipboardPasteRequest: UUID?
    private let compositionLabel = UILabel()
    private let candidateArea = UIStackView()
    private let keyboardStackView = KeyboardStackView()
    private let rootStack = KeyboardRootStackView()
    private var keyPreview: KeyPreviewView?
    private let swipeGesture = SwipeInputGestureRecognizer()
    private var swipeTrail: CAShapeLayer { keyboardStackView.swipeTrail }
    private var swipeLetterButtons: [String: UIButton] = [:]
    private var swipeTask: Task<Void, Never>?
    private var swipeGeneration = 0
    private var swipeIsDecoding = false
    private lazy var englishSwipeChecker = UITextChecker()
    private lazy var englishSwipeLanguage: String? = {
        let languages = UITextChecker.availableLanguages
        return languages.first { $0 == "en_US" } ?? languages.first { $0.hasPrefix("en_") }
    }()
    private var englishSwipeWordCache: [String: Bool] = [:]
    private struct SwipeContext {
        let documentID: UUID
        let before: String?
        let after: String?
        let selectedText: String?
        let shift: ShiftState
        let keyboardSize: CGSize
    }
    private var swipeContext: SwipeContext?
    private struct CompleteSwipeCandidate {
        let text: String
        let code: String
        let score: Double
        let selectionCount: Int
        let lastUsed: Double
        let associationWeight: Double
        let distinctRootCount: Int
    }
    private struct PendingSwipeReplacement {
        let insertedText: String
        let context: SwipeContext
        let snapshot: CompositionCandidates
    }
    private var pendingSwipeReplacement: PendingSwipeReplacement?
    private struct PendingRawSwipe {
        let letters: String
        let insertedText: String
        let context: SwipeContext
    }
    private var pendingRawSwipe: PendingRawSwipe?
    private var pendingSwipeContext: SwipeContext? {
        swipeContext ?? pendingSwipeReplacement?.context ?? pendingRawSwipe?.context
    }
    private struct CompositionCandidates {
        let actions: [CandidateAction]
        let learned: String?
        let precedingChinese: String
        let canonicalMatches: [SwipeCodeMatch]
    }
    private var cachedCompositionKeys: [SwipeKey] = []
    private var compositionPathCache: [String: [SwipeCodeMatch]] = [:]

    private var returnButton: UIButton?
    private weak var spaceButton: UIButton?
    private var keyboardHeightConstraint: NSLayoutConstraint?
    private var keyboardTopConstraint: NSLayoutConstraint?
    private var layoutMode = KeyboardLayoutMode.compact
    private var hasBuiltKeyboard = false
    // Build keys only while preparing to appear. Keep them through exit animation.
    private var keepsKeyboardResources = false
    private var isKeyboardVisible = false
    private var showsInputModeSwitchKey = false
    private var buffer = ""
    private var currentCandidates: [String] = []
    private var currentCandidateActions: [CandidateAction] = []
    private var learnedCandidate: String?
    private var pendingPunctuationSelection: PendingPunctuationSelection?
    private var isSelectingAssociation = false
    private var associationContext = ""
    private var associationLanguage: KeyboardAssociationDictionary.Language?
    private var learnedChineseContext = ""
    private var currentPage = KeyboardPage.letters
    private var shiftState = ShiftState.lowercased
    private var lastShiftTapTime: TimeInterval = 0
    private var isAwaitingSecondSpace = false
    private var isCursorTrackpadAppearanceActive = false
    private var cursorTrackpadLabelVisibility: [ObjectIdentifier: Bool] = [:]
    private var cursorGestureStartPoint = CGPoint.zero
    private var cursorHorizontalGestureStep = 0
    private var cursorVerticalGestureStep = 0
    private var cursorPreferredColumn = 0
    private var deleteRepeatTimer: Timer?
    // 游標每移動一個字元所需的水平滑動距離（pt）；數值越小越靈敏。
    private let cursorMovementThreshold: CGFloat = 10
    // 每觸發一次上一行或下一行移動所需的垂直滑動距離（pt）；數值越小越靈敏。
    private let cursorVerticalMovementThreshold: CGFloat = 15
    // 找不到實際換行時，每次垂直移動所估算的字元數。數值越小則移動較短。
    private let cursorEstimatedCharactersPerLine = 10
    private let cursorFeedbackGenerator = UISelectionFeedbackGenerator()

    private var keyboardHeight: CGFloat {
        baseKeyboardHeight + (clipboardDraft == nil ? 0 : clipboardDraftBarHeight + 5)
    }

    private var clipboardDraftBarHeight: CGFloat {
        if let clipboardDraft, case .item = clipboardDraft.target { return 54 }
        return 34
    }

    private var baseKeyboardHeight: CGFloat {
        switch layoutMode {
        case .compact:
            traitCollection.userInterfaceIdiom == .phone ? 237 : 260
        case .landscapePhone:
            204
        case .wideIPad:
            isLandscapeInterfaceOrientation ? 353 : 265
        }
    }

    private var keyboardTopInset: CGFloat {
        layoutMode == .compact && traitCollection.userInterfaceIdiom == .phone ? 0 : 5
    }

    private var compactShiftDeleteKeyWidth: CGFloat {
        layoutMode == .landscapePhone ? 88 : 46
    }

    private var compactPageKeyWidth: CGFloat {
        layoutMode == .landscapePhone ? 66 : 43
    }

    private var compactReturnKeyWidth: CGFloat {
        layoutMode == .landscapePhone ? 138 : 93
    }

    private let wideIPadKeyHeight: CGFloat = 50

    private var isLandscapePhoneLayout: Bool {
        guard traitCollection.userInterfaceIdiom == .phone else { return false }
        return view.window?.windowScene != nil
            ? isLandscapeInterfaceOrientation
            : traitCollection.verticalSizeClass == .compact
    }

    private var isLandscapeInterfaceOrientation: Bool {
        view.window?.windowScene?.effectiveGeometry.interfaceOrientation.isLandscape ?? false
    }

    private let letterRows: [[String]] = [
        ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"],
        ["a", "s", "d", "f", "g", "h", "j", "k", "l"],
        ["z", "x", "c", "v", "b", "n", "m"],
    ]

    private let numberRows = [
        ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"],
        ["-", "/", ":", ";", "(", ")", "$", "&", "@", "“"],
    ]

    private let symbolRows = [
        ["[", "]", "{", "}", "#", "%", "^", "*", "+", "="],
        ["_", "\\", "|", "~", "<", ">", "€", "£", "¥", "•"],
    ]

    private let punctuationKeys = [".", ",", "?", "!", "‘"]

    private let wideIPadNumberSecondRow: [WideSymbolKey] = [
        .init(primary: "@", alternate: "¥"),
        .init(primary: "#", alternate: "€"),
        .init(primary: "$", alternate: "£"),
        .init(primary: "&", alternate: "_"),
        .init(primary: "*", alternate: "^"),
        .init(primary: "(", alternate: "["),
        .init(primary: ")", alternate: "]"),
        .init(primary: "‘", alternate: "{"),
        .init(primary: "“", alternate: "}"),
    ]

    private let wideIPadNumberThirdRow: [WideSymbolKey] = [
        .init(primary: "%", alternate: "§"),
        .init(primary: "-", alternate: "|"),
        .init(primary: "+", alternate: "~"),
        .init(primary: "=", alternate: "…"),
        .init(primary: "/", alternate: "\\"),
        .init(primary: ";", alternate: "<"),
        .init(primary: ":", alternate: ">"),
        .init(primary: ",", alternate: "!"),
        .init(primary: ".", alternate: "?"),
    ]

    override func viewDidLoad() {
        super.viewDidLoad()
        Self.diagnosticControllers.add(self)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
        sharesDiagnosticsWithApp = hasFullAccess
        recordDiagnostic("view.loaded", details: "version=\(version) build=\(build) diagnosticFormat=11")
        hasDictationKey = false
        layoutMode = initialLayoutMode()
        recordDiagnostic("view.initialization", details: "stage=interface.begin")
        configureInterface()
        recordDiagnostic("view.initialization", details: "stage=interface.ready")
        configureSwipeInput()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.updateAppearance()
        }
        recordDiagnostic("view.initialization", details: "stage=input.ready")
        // A loaded controller may never appear. Its shell is sufficient until
        // viewWillAppear; layout/trait callbacks must not create key rows yet.
        updateAppearance()
        recordDiagnostic("view.ready")
    }

    override func viewWillAppear(_ animated: Bool) {
        sharesDiagnosticsWithApp = hasFullAccess
        recordDiagnostic("view.willAppear")
        super.viewWillAppear(animated)
        refreshDiagnosticButtonVisibility()
        keepsKeyboardResources = true
        restoreKeyboardResourcesIfNeeded()
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        updateLayoutModeIfNeeded()
        updateInputModeSwitchKeyIfNeeded()
    }

    override func viewDidAppear(_ animated: Bool) {
        let start = DispatchTime.now()
        recordDiagnostic("view.didAppearEntered")
        super.viewDidAppear(animated)
        isKeyboardVisible = true
        updateInputModeSwitchKeyIfNeeded()
        clipboardCapture.retryOnNextCheck()
        clipboardCaptureChangeCount = nil
        captureClipboardHistory(logAppearance: true)
        recordDiagnostic("view.appeared", details: "elapsedMs=\(elapsedMilliseconds(since: start))")
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        recordDiagnostic("view.disappeared")
        guard !isKeyboardVisible else { return }
        releaseHiddenKeyboardResources()
    }

    private func restoreKeyboardResourcesIfNeeded() {
        guard !hasBuiltKeyboard else { return }
        let before = Self.physicalFootprintBytes()
        updateLayoutModeIfNeeded()
        let keyboardStart = DispatchTime.now()
        recordDiagnostic("view.initialization", details: "stage=keyboard.begin")
        rebuildKeyboard()
        recordDiagnostic("view.initialization", details: "stage=keyboard.ready elapsedMs=\(elapsedMilliseconds(since: keyboardStart))")
        let compositionStart = DispatchTime.now()
        recordDiagnostic("view.initialization", details: "stage=composition.begin")
        refreshComposition()
        recordDiagnostic("view.initialization", details: "stage=composition.ready elapsedMs=\(elapsedMilliseconds(since: compositionStart))")
        updateAppearance()
        let after = Self.physicalFootprintBytes()
        recordMemoryTransition("memory.resourcesRestored", before: before, after: after)
    }

    private func releaseHiddenKeyboardResources() {
        guard keepsKeyboardResources else { return }
        let before = Self.physicalFootprintBytes()
        keepsKeyboardResources = false
        // Keep temporary UIView arrays and UIKit autoreleased objects inside
        // this pool, then sample memory before constructing the log message.
        autoreleasepool {
            closeDiagnostics()
            stopDeleteRepeat()
            setCursorTrackpadAppearance(active: false)
            resetCompositionState()
            englishSwipeWordCache.removeAll(keepingCapacity: false)
            cachedCompositionKeys.removeAll(keepingCapacity: false)
            compositionPathCache.removeAll(keepingCapacity: false)
            loadedOfflineLexicon?.releaseCaches()
            Task { await SwipeDecodingWorker.shared.releaseCaches() }
            swipeLetterButtons.removeAll(keepingCapacity: false)
            returnButton = nil
            spaceButton = nil
            keyPreview?.removeFromSuperview()
            keyPreview = nil
            for stack in [candidateStackView, keyboardStackView] {
                for child in stack.arrangedSubviews {
                    stack.removeArrangedSubview(child)
                    child.removeFromSuperview()
                }
            }
            compositionLabel.text = ""
            hasBuiltKeyboard = false
        }
        let after = Self.physicalFootprintBytes()
        recordMemoryTransition("memory.resourcesReleased", before: before, after: after)
    }

    private func updateInputModeSwitchKeyIfNeeded() {
        // Initial view construction can precede the host connection. Keep that
        // path independent of needsInputModeSwitchKey and reconcile after appearance.
        guard isKeyboardVisible else { return }
        let shouldShow = needsInputModeSwitchKey
        guard showsInputModeSwitchKey != shouldShow else { return }
        showsInputModeSwitchKey = shouldShow
        recordDiagnostic("globe.visibilityChanged")
        if hasBuiltKeyboard { rebuildKeyboard() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        recordDiagnostic("view.willDisappear")
        diagnosticPreferenceTask?.cancel()
        closeDiagnostics()
        closeEmojiPanel(restoreAccessibilityFocus: false)
        closeClipboardPanel(restoreFocus: false)
        isKeyboardVisible = false
        clipboardCaptureTask?.cancel()
        clipboardCaptureTask = nil
        clipboardCaptureTimer?.invalidate()
        clipboardCaptureTimer = nil
        clipboardPasteRequest = nil
        clipboardPreviewTask?.cancel()
        clipboardPreviewTask = nil
        if clipboardPreview != nil { attemptedClipboardChangeCount = nil }
        clipboardPreview = nil
        cancelSwipeInput()
        stopDeleteRepeat()
        setCursorTrackpadAppearance(active: false)
        resetCompositionState()
        super.viewWillDisappear(animated)
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        recordDiagnostic("memory.warning")
        closeEmojiPanel()
        closeClipboardPanel()
        let hadSwipe = pendingSwipeContext != nil
        cancelSwipeInput()
        englishSwipeWordCache.removeAll(keepingCapacity: false)
        cachedCompositionKeys.removeAll(keepingCapacity: false)
        compositionPathCache.removeAll(keepingCapacity: false)
        // Do not instantiate the lexicon just to clear it, or refresh candidates
        // here: either would reload data while the system is short of memory.
        loadedOfflineLexicon?.releaseCaches()
        Task { await SwipeDecodingWorker.shared.releaseCaches() }
        if hadSwipe {
            currentCandidates.removeAll(keepingCapacity: false)
            currentCandidateActions.removeAll(keepingCapacity: false)
            learnedCandidate = nil
            if isViewLoaded {
                compositionLabel.text = ""
                rebuildCandidateButtons()
            }
        }
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        closeClipboardIfHostChanged()
        updateAppearance()
        updateReturnKeyTitle()
        if let context = pendingSwipeContext, !matchesSwipeContext(context) {
            resetCompositionState()
            refreshComposition()
        }
        refreshClipboardCandidate()
    }

    override func textWillChange(_ textInput: UITextInput?) {
        super.textWillChange(textInput)
        clipboardPasteRequest = nil
        if pendingSwipeContext != nil {
            resetCompositionState()
            refreshComposition()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if let context = pendingSwipeContext,
           context.keyboardSize != keyboardStackView.bounds.size {
            resetCompositionState()
            refreshComposition()
        }
    }

    override func selectionWillChange(_ textInput: UITextInput?) {
        super.selectionWillChange(textInput)
        clipboardPasteRequest = nil
        if pendingSwipeContext != nil {
            resetCompositionState()
            refreshComposition()
        }
    }

    override func selectionDidChange(_ textInput: UITextInput?) {
        super.selectionDidChange(textInput)
        closeClipboardIfHostChanged()
        if swipeContext != nil || pendingSwipeContext.map({ !matchesSwipeContext($0) }) == true {
            resetCompositionState()
            refreshComposition()
        }
        refreshClipboardCandidate()
    }

    private func configureSwipeInput() {
        swipeGesture.addTarget(self, action: #selector(handleSwipeInput(_:)))
        swipeGesture.cancelsTouchesInView = true
        swipeGesture.delaysTouchesBegan = false
        swipeGesture.delaysTouchesEnded = false
        swipeGesture.acceptsStart = { [weak self] point in
            guard let self, self.currentPage == .letters,
                  !UIAccessibility.isVoiceOverRunning,
                  !self.isCursorTrackpadAppearanceActive else { return false }
            return self.swipeLetterButtons.values.contains { button in
                button.convert(button.bounds, to: self.keyboardStackView).contains(point)
            }
        }
        keyboardStackView.addGestureRecognizer(swipeGesture)
        swipeTrail.strokeColor = UIColor.systemBlue.withAlphaComponent(0.65).cgColor
        swipeTrail.fillColor = nil
        swipeTrail.lineWidth = 4
        swipeTrail.lineCap = .round
        swipeTrail.lineJoin = .round
        swipeTrail.zPosition = 100
        keyboardStackView.layer.addSublayer(swipeTrail)
    }

    private func matchesSwipeContext(_ context: SwipeContext) -> Bool {
        context.documentID == typingDocument.documentIdentifier
            && context.before == typingDocument.documentContextBeforeInput
            && context.after == typingDocument.documentContextAfterInput
            && context.selectedText == typingDocument.selectedText
    }

    private func cancelSwipeInput() {
        swipeGeneration += 1
        swipeTask?.cancel()
        swipeTask = nil
        swipeContext = nil
        pendingSwipeReplacement = nil
        pendingRawSwipe = nil
        swipeIsDecoding = false
        swipeTrail.path = nil
        if swipeGesture.state == .began || swipeGesture.state == .changed {
            swipeGesture.isEnabled = false
            swipeGesture.isEnabled = true
        }
    }

    @objc
    private func handleSwipeInput(_ gesture: SwipeInputGestureRecognizer) {
        switch gesture.state {
        case .began:
            finalizeSwipeReplacement(preservingGesture: true)
            // Existing literal text stays in the host. A swipe starts a separate composition.
            // Do not disable this active recognizer while clearing the previous candidates.
            swipeGeneration += 1
            swipeTask?.cancel()
            swipeTask = nil
            swipeContext = nil
            swipeIsDecoding = false
            buffer = ""
            currentCandidates = []
            currentCandidateActions = []
            learnedCandidate = nil
            pendingPunctuationSelection = nil
            isSelectingAssociation = false
            isAwaitingSecondSpace = false
            hideKeyPreview()
            swipeContext = SwipeContext(
                documentID: typingDocument.documentIdentifier,
                before: typingDocument.documentContextBeforeInput,
                after: typingDocument.documentContextAfterInput,
                selectedText: typingDocument.selectedText,
                shift: shiftState,
                keyboardSize: keyboardStackView.bounds.size
            )
            rebuildCandidateButtons()
            drawSwipeTrail(gesture.points)
        case .changed:
            // Leaving the keyboard cancels rather than guessing a word at a remote endpoint.
            if let point = gesture.points.last,
               !keyboardStackView.bounds.insetBy(dx: -24, dy: -24).contains(point) {
                resetCompositionState()
                refreshComposition()
                return
            }
            drawSwipeTrail(gesture.points)
        case .ended:
            swipeTrail.path = nil
            decodeSwipe(gesture.points)
        case .cancelled:
            swipeTrail.path = nil
            if swipeContext != nil {
                resetCompositionState()
                refreshComposition()
            }
        default:
            break
        }
    }

    private func drawSwipeTrail(_ points: [CGPoint]) {
        guard let first = points.first else { return }
        let path = UIBezierPath()
        path.move(to: first)
        for point in points.dropFirst() { path.addLine(to: point) }
        swipeTrail.path = path.cgPath
    }

    private func decodeSwipe(_ points: [CGPoint]) {
        guard let context = swipeContext, matchesSwipeContext(context),
              currentPage == .letters else {
            resetCompositionState()
            refreshComposition()
            return
        }
        // A release on a control key never activates that key and never commits a guess.
        guard let end = points.last, swipeLetterButtons.values.contains(where: {
            $0.convert($0.bounds, to: keyboardStackView).insetBy(dx: -6, dy: -6).contains(end)
        }) else {
            resetCompositionState()
            refreshComposition()
            return
        }
        loadDecoderIfNeeded()
        let keys = swipeLetterButtons.map { letter, button in
            let frame = button.convert(button.bounds, to: keyboardStackView)
            return SwipeKey(letter: letter, x: Double(frame.midX), y: Double(frame.midY))
        }
        let path = points.map { SwipePoint(x: Double($0.x), y: Double($0.y)) }
        swipeIsDecoding = true
        rebuildCandidateButtons()
        let generation = swipeGeneration
        swipeTask = Task(priority: .userInitiated) { [weak self] in
            do {
                let result = try await SwipeDecodingWorker.shared.decode(path: path, keys: keys)
                guard !Task.isCancelled, let self, self.swipeGeneration == generation else { return }
                guard self.canApplySwipe(context) else {
                    self.resetCompositionState()
                    self.refreshComposition()
                    return
                }
                self.swipeIsDecoding = false
                await self.commitDecodedSwipe(
                    english: result.english, chinese: result.chinese,
                    path: path, keys: keys, context: context
                )
                if self.swipeGeneration == generation { self.swipeTask = nil }
            } catch {
                guard !Task.isCancelled, let self, self.swipeGeneration == generation else { return }
                self.resetCompositionState()
                self.refreshComposition()
            }
        }
    }

    private func canApplySwipe(_ context: SwipeContext) -> Bool {
        keepsKeyboardResources && isKeyboardVisible && currentPage == .letters
            && shiftState == context.shift && keyboardStackView.bounds.size == context.keyboardSize
            && matchesSwipeContext(context)
    }

    private func isEnglishSwipeWord(_ word: String) -> Bool {
        if let cached = englishSwipeWordCache[word] { return cached }
        guard let language = englishSwipeLanguage else { return false }
        // Association corpora also contain names and noise; their presence is not a
        // dictionary check. Use the system's offline English spelling vocabulary.
        let range = NSRange(location: 0, length: word.utf16.count)
        let valid = !word.isEmpty && englishSwipeChecker.rangeOfMisspelledWord(
            in: word, range: range, startingAt: 0, wrap: false, language: language
        ).location == NSNotFound
        if englishSwipeWordCache.count >= 512 { englishSwipeWordCache.removeAll() }
        englishSwipeWordCache[word] = valid
        return valid
    }

    private func commitDecodedSwipe(
        english: [SwipeWord], chinese: [SwipeCodeMatch],
        path: [SwipePoint], keys: [SwipeKey], context: SwipeContext
    ) async {
        let rawLetters = SwipePathDecoder.lettersCrossed(path: path, keys: keys)
        let validEnglish = english.filter { isEnglishSwipeWord($0.text) }
        // Shift keeps recognized English capitalized. Only Shift-Space requests the
        // literal letters crossed, which are stored separately from either decoder.
        if context.shift == .lowercased {
            let rankedChinese = rankedCompleteSwipeCandidates(matches: chinese)
            let englishScore = validEnglish.first.flatMap {
                SwipePathDecoder.geometricScore(path: path, keys: keys, text: $0.text)
            }
            // A learned nearby English word must not preempt a clear Chinese root path.
            // Retain the preference only when that English path itself matches as well.
            if let word = validEnglish.first?.text, let preferred = learnedEnglishSwipeWord(for: word),
               let englishScore,
               rankedChinese.first.map({ englishScore <= $0.score + 0.03 }) ?? true {
                await commitSwipeCandidate(preferred, code: nil, rawLetters: rawLetters)
                return
            }
            if let preferred = completeSwipeCandidate(candidates: rankedChinese, englishScore: englishScore) {
                await commitSwipeCandidate(preferred.text, code: preferred.code, rawLetters: rawLetters)
                return
            }
        }

        guard let word = validEnglish.first?.text else {
            // An unrecognized string is available only through explicit Shift-Space.
            swipeContext = nil
            rememberRawSwipe(rawLetters, insertedText: "")
            rebuildCandidateButtons()
            return
        }
        let text: String
        switch context.shift {
        case .lowercased: text = word
        case .uppercased: text = word.prefix(1).uppercased() + word.dropFirst()
        case .capsLocked: text = word.uppercased()
        }
        await commitSwipeCandidate(text, code: nil, rawLetters: rawLetters)
    }

    private func completeSwipeCandidate(
        candidates: [CompleteSwipeCandidate], englishScore: Double?
    ) -> (text: String, code: String)? {
        guard let candidate = candidates.first,
              SwipePathDecoder.prefersCangjie(chineseScore: candidate.score, englishScore: englishScore)
        else { return nil }
        return (candidate.text, candidate.code)
    }

    private func rankedCompleteSwipeCandidates(
        matches: [SwipeCodeMatch], includingNearby: Bool = false
    ) -> [CompleteSwipeCandidate] {
        guard let bestScore = matches.first?.score else { return [] }
        typealias RankedCode = (
            match: SwipeCodeMatch, roots: Int, weight: Double, candidates: [CompleteSwipeCandidate]
        )
        let tolerance = includingNearby ? 0.60 : 0.03
        let groups = matches.filter { $0.score <= bestScore + tolerance }.compactMap { match -> RankedCode? in
            // Exact lookup only; a prefix completion is not a full-code match.
            let exact = offlineLexicon.cangjieCandidates(for: match.code, limit: .max)
            let visible = decoder?.visibleCandidates(
                exact.map { CangjieCandidate(text: $0, code: match.code) }, limit: .max
            ) ?? []
            guard let dictionaryFirst = visible.first else { return nil }
            // Keep code-level ordering independent of which character has been learned.
            // Association weights are a corpus-use proxy for the dictionary's default.
            let weight = offlineLexicon.associationCandidates(language: .chinese, key: dictionaryFirst.text)
                .reduce(0.0) { $0 + Double(max(0, $1.weight)) }
            let roots = match.code.reduce(into: "") { result, letter in
                if result.last != letter { result.append(letter) }
            }
            let learned = Dictionary(uniqueKeysWithValues:
                KeyboardUserLearningStore.shared.smartCandidates(code: match.code).map { ($0.candidate, $0) }
            )
            let ranked = SmartCandidateRanker.shared.rankedCandidates(
                code: match.code, candidates: visible.map(\.text)
            ).map { text in
                CompleteSwipeCandidate(
                    text: text, code: match.code, score: match.score,
                    selectionCount: learned[text]?.selectionCount ?? 0,
                    lastUsed: learned[text]?.lastUsed ?? 0,
                    associationWeight: weight, distinctRootCount: roots.count
                )
            }
            return (match, roots.count, weight, ranked)
        }
        let ordered = groups.sorted { left, right in
            let leftEquivalent = left.match.score <= bestScore + 0.03
            let rightEquivalent = right.match.score <= bestScore + 0.03
            if leftEquivalent != rightEquivalent { return leftEquivalent }
            if !leftEquivalent, left.match.score != right.match.score { return left.match.score < right.match.score }
            if left.roots != right.roots { return left.roots < right.roots }
            if left.match.code.count != right.match.code.count { return left.match.code.count < right.match.code.count }
            if left.weight != right.weight { return left.weight > right.weight }
            if left.match.score != right.match.score { return left.match.score < right.match.score }
            return left.match.code < right.match.code
        }
        guard includingNearby else { return ordered.flatMap(\.candidates) }
        // Give each equivalent code a first option before its remaining characters.
        // Then show nearby paths. No presentation cap silently drops later candidates.
        var result: [CompleteSwipeCandidate] = []
        for equivalent in [true, false] {
            let tier = ordered.filter { ($0.match.score <= bestScore + 0.03) == equivalent }
            for index in 0..<(tier.map { $0.candidates.count }.max() ?? 0) {
                for group in tier where group.candidates.indices.contains(index) {
                    result.append(group.candidates[index])
                }
            }
        }
        return result
    }

    private func learnedEnglishSwipeWord(for word: String) -> String? {
        // This override is only an explicit literal-English preference. Chinese learning
        // stays within the independently selected complete code, never a prefix completion.
        SmartCandidateRanker.shared.prediction(code: word, availableCandidates: [word])?.candidate
    }

    private func commitSwipeCandidate(_ text: String, code: String?, rawLetters: String) async {
        guard let context = swipeContext, matchesSwipeContext(context) else {
            resetCompositionState()
            refreshComposition()
            return
        }
        let needsSpace = code == nil && (context.selectedText?.isEmpty ?? true)
            && context.before?.last.map {
            $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "'")
        } == true
        let generation = swipeGeneration
        let snapshot: CompositionCandidates?
        if let code {
            var matches: [SwipeCodeMatch] = []
            do { matches = try await canonicalCompositionMatches(for: code) }
            catch is CancellationError {
                if !Task.isCancelled, swipeGeneration == generation {
                    resetCompositionState()
                    refreshComposition()
                }
                return
            } catch {
                // A lexicon load failure must not discard the already recognized word.
                // Keep the primary code's candidates without geometric expansion.
            }
            guard !Task.isCancelled, swipeGeneration == generation else { return }
            guard canApplySwipe(context) else {
                resetCompositionState()
                refreshComposition()
                return
            }
            snapshot = compositionCandidates(
                for: code, precedingChinese: trailingChineseText(in: context.before ?? ""),
                canonicalMatches: matches
            )
        } else {
            snapshot = nil
        }
        resetCompositionState()
        typingDocument.insertText((needsSpace ? " " : "") + text)
        // Automatic output is not a new explicit selection and must not reinforce learning.
        if context.shift == .uppercased {
            shiftState = .lowercased
            rebuildKeyboard()
        }
        if let snapshot, showSwipeReplacements(for: text, snapshot: snapshot) {
            rememberRawSwipe(rawLetters, insertedText: text)
            return
        }
        finishCommittedText(text, forcedLanguage: code == nil ? .english : .chinese)
        rememberRawSwipe(rawLetters, insertedText: text)
    }

    private func rememberRawSwipe(_ letters: String, insertedText: String) {
        guard !letters.isEmpty,
              let before = typingDocument.documentContextBeforeInput,
              before.hasSuffix(insertedText), typingDocument.selectedText?.isEmpty ?? true else { return }
        pendingRawSwipe = PendingRawSwipe(
            letters: letters, insertedText: insertedText,
            context: SwipeContext(
                documentID: typingDocument.documentIdentifier,
                before: before, after: typingDocument.documentContextAfterInput,
                selectedText: typingDocument.selectedText, shift: shiftState,
                keyboardSize: keyboardStackView.bounds.size
            )
        )
    }

    /// Consume Shift-Space before finalization can learn or discard the automatic word.
    private func commitRawSwipeIfRequested() -> Bool {
        guard shiftState != .lowercased, let pending = pendingRawSwipe else { return false }
        guard matchesSwipeContext(pending.context),
              let before = typingDocument.documentContextBeforeInput,
              before.hasSuffix(pending.insertedText),
              typingDocument.selectedText?.isEmpty ?? true else {
            resetCompositionState()
            refreshComposition()
            return true
        }
        resetCompositionState()
        for _ in pending.insertedText { typingDocument.deleteBackward() }
        typingDocument.insertText(pending.letters)
        // Raw crossing letters are a one-time request, not a new English dictionary entry.
        if shiftState == .uppercased {
            shiftState = .lowercased
            rebuildKeyboard()
        }
        finishCommittedText(pending.letters, forcedLanguage: .english)
        return true
    }

    @discardableResult
    private func showSwipeReplacements(for text: String, snapshot: CompositionCandidates) -> Bool {
        guard !snapshot.actions.isEmpty,
              let before = typingDocument.documentContextBeforeInput, before.hasSuffix(text),
              typingDocument.selectedText?.isEmpty ?? true else { return false }
        let context = SwipeContext(
            documentID: typingDocument.documentIdentifier,
            before: before, after: typingDocument.documentContextAfterInput,
            selectedText: typingDocument.selectedText, shift: shiftState,
            keyboardSize: keyboardStackView.bounds.size
        )
        pendingSwipeReplacement = PendingSwipeReplacement(insertedText: text, context: context, snapshot: snapshot)
        currentCandidateActions = snapshot.actions
        currentCandidates = currentCandidateActions.map(\.text)
        learnedCandidate = snapshot.learned
        isSelectingAssociation = false
        compositionLabel.text = ""
        rebuildCandidateButtons()
        return true
    }

    private func selectSwipeReplacement(_ text: String) {
        guard let pending = pendingSwipeReplacement,
              matchesSwipeContext(pending.context),
              typingDocument.selectedText?.isEmpty ?? true,
              typingDocument.documentContextBeforeInput?.hasSuffix(pending.insertedText) == true,
              let action = pending.snapshot.actions.first(where: { $0.text == text }) else {
            resetCompositionState()
            refreshComposition()
            return
        }
        if case .association = action { return }
        var prefix = ""
        if case .translation(_, let count) = action {
            prefix = String(pending.snapshot.precedingChinese.suffix(count))
            guard prefix.count == count,
                  typingDocument.documentContextBeforeInput?.hasSuffix(prefix + pending.insertedText) == true else {
                resetCompositionState()
                refreshComposition()
                return
            }
        }
        // The already committed character remains in the shared list. Selecting it is a no-op.
        guard text != pending.insertedText || !prefix.isEmpty else { return }
        let raw = pendingRawSwipe
        resetCompositionState()
        for _ in prefix + pending.insertedText { typingDocument.deleteBackward() }
        typingDocument.insertText(text)
        switch action {
        case .cangjie(_, let code):
            if clipboardDraft == nil { SmartCandidateRanker.shared.record(code: code, candidate: text) }
        case .translation, .raw:
            // A translation can consume the preceding Chinese prefix. Its old snapshot
            // cannot safely be reused for further replacements.
            finishCommittedText(text, forcedLanguage: .english)
            return
        case .dictionary:
            break
        case .association:
            return
        }
        if !showSwipeReplacements(for: text, snapshot: pending.snapshot) {
            finishCommittedText(text, forcedLanguage: .chinese)
        }
        if let raw { rememberRawSwipe(raw.letters, insertedText: text) }
    }

    private func finalizeSwipeReplacement(preservingGesture: Bool = false) {
        pendingRawSwipe = nil
        guard let pending = pendingSwipeReplacement else { return }
        pendingSwipeReplacement = nil
        // Learn the final retained text once, rather than a discarded automatic guess.
        guard matchesSwipeContext(pending.context) else { return }
        if preservingGesture {
            // The caller clears the candidate UI itself. Going through finishCommittedText
            // here would disable the recognizer that has just entered .began.
            learnCommittedText(pending.insertedText)
            associationContext = pending.insertedText
            associationLanguage = .chinese
            return
        }
        finishCommittedText(pending.insertedText, forcedLanguage: .chinese)
    }

    private func refreshDiagnosticButtonVisibility() {
        diagnosticPreferenceTask?.cancel()
        diagnosticPreferenceTask = Task { [weak self] in
            let isVisible = await Task.detached(priority: .utility) {
                try? KeyboardDiagnosticPreference.read()
            }.value
            guard let self, !Task.isCancelled else { return }
            if let isVisible {
                self.diagnosticButtonVisibility = isVisible
            }
            self.diagnosticButton?.isHidden = !(self.diagnosticButtonVisibility ?? KeyboardDiagnosticPreference.defaultVisibility)
        }
    }

    private func makeDiagnosticButton(title: String, action: @escaping () -> Void) -> UIButton {
        var configuration = UIButton.Configuration.tinted()
        configuration.title = title
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 6)
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var result = attributes
            result.font = .systemFont(ofSize: 12)
            return result
        }
        let button = UIButton(configuration: configuration)
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return button
    }

    private func showDiagnostics() {
        guard isKeyboardVisible, diagnosticButton?.isHidden == false, diagnosticOverlay == nil,
              clipboardPanel == nil else { return }
        cancelSwipeInput()
        stopDeleteRepeat()
        hideKeyPreview()
        setCursorTrackpadAppearance(active: false)
        recordDiagnostic("diagnostic.opened")

        let overlay = UIView()
        overlay.backgroundColor = .systemBackground
        overlay.translatesAutoresizingMaskIntoConstraints = false

        let title = UILabel()
        title.text = "鍵盤診斷"
        title.font = .boldSystemFont(ofSize: 14)
        let close = makeDiagnosticButton(title: "關閉") { [weak self] in
            self?.closeDiagnostics()
        }
        let header = UIStackView(arrangedSubviews: [title, close])
        header.spacing = 4
        close.setContentHuggingPriority(.required, for: .horizontal)

        let instructions = UILabel()
        instructions.text = "請先在備忘錄開啟空白筆記。報告會插入目前輸入欄。"
        instructions.font = .systemFont(ofSize: 11)
        instructions.numberOfLines = 0

        let reportView = UITextView()
        reportView.topEdgeEffect.isHidden = true
        reportView.isEditable = false
        reportView.isSelectable = false
        reportView.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
        reportView.text = "載入診斷紀錄中…"
        reportView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        reportView.accessibilityLabel = "本機鍵盤診斷紀錄"

        let mark = makeDiagnosticButton(title: "剛才變成注音") { [weak self, weak reportView] in
            guard let self, let reportView else { return }
            self.recordDiagnostic("diagnostic.problemMarked")
            KeyboardDiagnosticStore.shared.report { [weak reportView] report in
                guard let reportView else { return }
                reportView.text = report
                if !report.isEmpty {
                    reportView.scrollRangeToVisible(NSRange(location: report.utf16.count - 1, length: 1))
                }
            }
        }
        let insert = makeDiagnosticButton(title: "插入診斷報告") { [weak self] in
            self?.insertDiagnosticReport()
        }
        let actions = UIStackView(arrangedSubviews: [mark, insert])
        actions.axis = .horizontal
        actions.distribution = .fillEqually
        actions.spacing = 6

        let stack = UIStackView(arrangedSubviews: [header, instructions, reportView, actions])
        stack.axis = .vertical
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        overlay.addSubview(stack)
        view.addSubview(overlay)
        NSLayoutConstraint.activate([
            overlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            overlay.topAnchor.constraint(equalTo: view.topAnchor),
            overlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: overlay.leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(equalTo: overlay.trailingAnchor, constant: -6),
            stack.topAnchor.constraint(equalTo: overlay.topAnchor, constant: 4),
            stack.bottomAnchor.constraint(equalTo: overlay.bottomAnchor, constant: -4),
        ])
        diagnosticOverlay = overlay
        rootStack.accessibilityElementsHidden = true
        overlay.accessibilityViewIsModal = true
        UIAccessibility.post(notification: .screenChanged, argument: title)
        KeyboardDiagnosticStore.shared.report { [weak reportView] report in
            reportView?.text = report
        }
    }

    private func insertDiagnosticReport() {
        guard let overlay = diagnosticOverlay, isKeyboardVisible, !diagnosticInsertInFlight else { return }
        diagnosticInsertInFlight = true
        let documentID = textDocumentProxy.documentIdentifier
        recordDiagnostic("diagnostic.insertRequested")
        KeyboardDiagnosticStore.shared.report { [weak self, weak overlay] report in
            guard let self, let overlay, self.diagnosticOverlay === overlay else { return }
            self.diagnosticInsertInFlight = false
            guard self.isKeyboardVisible, self.textDocumentProxy.documentIdentifier == documentID else { return }
            self.resetCompositionState()
            self.refreshComposition()
            self.closeDiagnostics()
            self.textDocumentProxy.insertText(report)
        }
    }

    private func closeDiagnostics() {
        guard let diagnosticOverlay else { return }
        diagnosticOverlay.removeFromSuperview()
        self.diagnosticOverlay = nil
        diagnosticInsertInFlight = false
        rootStack.accessibilityElementsHidden = false
    }

    private func configureInterface() {
        view.backgroundColor = .clear
        view.isOpaque = false

        pasteConfiguration = UIPasteConfiguration(
            acceptableTypeIdentifiers: [UTType.plainText.identifier, UTType.url.identifier]
        )
        for name in [UIPasteboard.changedNotification, UIPasteboard.removedNotification] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(clipboardDidChange), name: name, object: nil
            )
        }

        candidateStackView.axis = .horizontal
        candidateStackView.alignment = .fill
        candidateStackView.distribution = .fill
        candidateStackView.spacing = 4
        candidateStackView.translatesAutoresizingMaskIntoConstraints = false

        candidateScrollView.showsHorizontalScrollIndicator = false
        candidateScrollView.alwaysBounceHorizontal = true
        candidateScrollView.topEdgeEffect.isHidden = true
        candidateScrollView.bottomEdgeEffect.isHidden = true
        candidateScrollView.leftEdgeEffect.isHidden = true
        candidateScrollView.rightEdgeEffect.isHidden = true
        candidateScrollView.addSubview(candidateStackView)
        candidateScrollView.heightAnchor.constraint(equalToConstant: 38).isActive = true

        NSLayoutConstraint.activate([
            candidateStackView.leadingAnchor.constraint(equalTo: candidateScrollView.contentLayoutGuide.leadingAnchor),
            candidateStackView.trailingAnchor.constraint(equalTo: candidateScrollView.contentLayoutGuide.trailingAnchor),
            candidateStackView.topAnchor.constraint(equalTo: candidateScrollView.contentLayoutGuide.topAnchor),
            candidateStackView.bottomAnchor.constraint(equalTo: candidateScrollView.contentLayoutGuide.bottomAnchor),
            candidateStackView.heightAnchor.constraint(equalTo: candidateScrollView.frameLayoutGuide.heightAnchor),
        ])

        compositionLabel.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
        compositionLabel.textColor = .secondaryLabel
        compositionLabel.textAlignment = .center
        compositionLabel.adjustsFontSizeToFitWidth = true
        compositionLabel.minimumScaleFactor = 0.75
        compositionLabel.heightAnchor.constraint(equalToConstant: 15).isActive = true

        let button = makeDiagnosticButton(title: "診斷") { [weak self] in
            self?.showDiagnostics()
        }
        button.isHidden = true // Wait for the saved setting on first appearance.
        button.accessibilityLabel = "開啟鍵盤診斷"
        let buttonWidth = button.widthAnchor.constraint(equalToConstant: 44)
        buttonWidth.priority = .defaultHigh
        buttonWidth.isActive = true
        diagnosticButton = button

        let historyButton = makeClipboardHistoryButton()
        historyButton.isHidden = true
        rootStack.clipboardHistoryButton = historyButton

        let candidateHeader = UIStackView(arrangedSubviews: [historyButton, candidateScrollView, button])
        candidateHeader.spacing = 2
        candidateArea.addArrangedSubview(candidateHeader)
        candidateArea.addArrangedSubview(compositionLabel)
        candidateArea.axis = .vertical
        candidateArea.spacing = 1
        candidateArea.setContentCompressionResistancePriority(.required, for: .vertical)

        keyboardStackView.axis = .vertical
        keyboardStackView.distribution = .fill
        keyboardStackView.spacing = 7
        keyboardStackView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)

        rootStack.addArrangedSubview(candidateArea)
        rootStack.addArrangedSubview(keyboardStackView)
        rootStack.axis = .vertical
        rootStack.spacing = 7
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(rootStack)

        let heightConstraint = view.heightAnchor.constraint(equalToConstant: keyboardHeight)
        heightConstraint.priority = .required
        keyboardHeightConstraint = heightConstraint
        let topConstraint = rootStack.topAnchor.constraint(equalTo: view.topAnchor, constant: keyboardTopInset)
        keyboardTopConstraint = topConstraint

        rootStack.attachmentConstraints = [
            heightConstraint,
            rootStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 3),
            rootStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -3),
            topConstraint,
            rootStack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -5),
        ]
        NSLayoutConstraint.activate(rootStack.attachmentConstraints)
    }

    private func rebuildKeyboard() {
        guard keepsKeyboardResources else { return }
        let hadSwipe = pendingSwipeContext != nil
        cancelSwipeInput()
        swipeLetterButtons.removeAll()
        if hadSwipe {
            resetCompositionState()
            refreshComposition()
        }
        stopDeleteRepeat()
        setCursorTrackpadAppearance(active: false)
        hideKeyPreview()
        keyboardStackView.arrangedSubviews.forEach { arrangedView in
            keyboardStackView.removeArrangedSubview(arrangedView)
            arrangedView.removeFromSuperview()
        }

        candidateArea.isHidden = false
        keyboardHeightConstraint?.constant = keyboardHeight
        keyboardStackView.distribution = .fillEqually
        compositionLabel.isHidden = true
        keyboardStackView.spacing = 5
        rootStack.spacing = 5

        switch currentPage {
        case .letters:
            if layoutMode == .wideIPad {
                buildWideIPadLetterRows()
            } else {
                keyboardStackView.addArrangedSubview(
                    makeCharacterRow(letterRows[0], horizontalInset: 0, usesShift: true)
                )
                keyboardStackView.addArrangedSubview(
                    makeCharacterRow(letterRows[1], horizontalInset: 17, usesShift: true)
                )
                keyboardStackView.addArrangedSubview(makeLetterControlRow())
            }
        case .numbers:
            if layoutMode == .wideIPad {
                buildWideIPadNumberRows()
            } else {
                numberRows.forEach {
                    keyboardStackView.addArrangedSubview(
                        makeCharacterRow($0, horizontalInset: 0, usesShift: false)
                    )
                }
                keyboardStackView.addArrangedSubview(
                    makePunctuationRow(pageTitle: "#+=", destination: .symbols)
                )
            }
        case .symbols:
            if layoutMode == .wideIPad {
                buildWideIPadNumberAlternateRows()
            } else {
                symbolRows.forEach {
                    keyboardStackView.addArrangedSubview(
                        makeCharacterRow($0, horizontalInset: 0, usesShift: false)
                    )
                }
                keyboardStackView.addArrangedSubview(
                    makePunctuationRow(pageTitle: "123", destination: .numbers)
                )
            }
        }

        keyboardStackView.addArrangedSubview(makeBottomRow())
        hasBuiltKeyboard = true
    }

    private func updateLayoutModeIfNeeded() {
        let nextMode: KeyboardLayoutMode
        if isLandscapePhoneLayout {
            nextMode = .landscapePhone
        } else if traitCollection.userInterfaceIdiom == .pad,
           traitCollection.horizontalSizeClass == .regular,
           view.bounds.width >= 700
        {
            nextMode = .wideIPad
        } else {
            nextMode = .compact
        }

        let layoutChanged = layoutMode != nextMode
        layoutMode = nextMode

        let nextHeight = keyboardHeight
        if keyboardHeightConstraint?.constant != nextHeight {
            keyboardHeightConstraint?.constant = nextHeight
        }
        let nextTopInset = keyboardTopInset
        if keyboardTopConstraint?.constant != nextTopInset {
            keyboardTopConstraint?.constant = nextTopInset
        }

        guard layoutChanged else { return }
        recordDiagnostic("layout.changed")
        guard hasBuiltKeyboard else { return }
        rebuildKeyboard()
    }

    private func initialLayoutMode() -> KeyboardLayoutMode {
        if isLandscapePhoneLayout {
            return .landscapePhone
        }

        return traitCollection.userInterfaceIdiom == .pad
            && traitCollection.horizontalSizeClass != .compact
            ? .wideIPad
            : .compact
    }

    private func loadDecoderIfNeeded() {
        guard decoder == nil else { return }
        decoder = CangjieDecoder(lexicon: offlineLexicon)
    }

    private func buildWideIPadLetterRows() {
        let deleteButton = makeDeleteButton(height: wideIPadKeyHeight)
        keyboardStackView.addArrangedSubview(
            makeWideIPadLetterRow(
                letterRows[0],
                trailingControls: [deleteButton],
                trailingControlWidthMultipliers: [1.25]
            )
        )

        let returnButton = makeReturnButton()
        keyboardStackView.addArrangedSubview(
            makeWideIPadLetterRow(
                letterRows[1],
                trailingControls: [returnButton],
                leadingSpacerCount: 1,
                trailingInsetInKeyWidths: 0.55,
                trailingControlWidthMultipliers: [1.25]
            )
        )

        let leftShiftButton = makeShiftButton()
        let rightShiftButton = makeShiftButton()
        let commaButton = makeWidePunctuationButton(",", alternateKey: "!")
        let emojiOrQuestionButton: UIButton
        if shiftState == .lowercased {
            emojiOrQuestionButton = makeEmojiButton(height: wideIPadKeyHeight)
            installAlternateFlick(on: emojiOrQuestionButton, alternate: "?")
        } else {
            emojiOrQuestionButton = makeWidePunctuationButton(".", alternateKey: "?")
        }
        keyboardStackView.addArrangedSubview(
            makeWideIPadLetterRow(
                letterRows[2],
                leadingControls: [leftShiftButton],
                trailingControls: [rightShiftButton],
                trailingKeyButtons: [commaButton, emojiOrQuestionButton],
                leadingControlWidthMultipliers: [1],
                trailingControlWidthMultipliers: [1.25]
            )
        )
    }

    private func buildWideIPadSymbolRows(
        rows: [[String]],
        pageTitle: String,
        destination: KeyboardPage
    ) {
        guard let firstRow = rows.first, let secondRow = rows.dropFirst().first else { return }

        let deleteButton = makeDeleteButton()
        keyboardStackView.addArrangedSubview(
            makeWideIPadCharacterRow(firstRow, trailingControls: [deleteButton])
        )

        let returnButton = makeReturnButton()
        keyboardStackView.addArrangedSubview(
            makeWideIPadCharacterRow(secondRow, trailingControls: [returnButton])
        )

        keyboardStackView.addArrangedSubview(
            makeWideIPadPunctuationRow(pageTitle: pageTitle, destination: destination)
        )
    }

    private func buildWideIPadNumberRows() {
        let deleteButton = makeDeleteButton()
        keyboardStackView.addArrangedSubview(
            makeWideIPadCharacterRow(numberRows[0], trailingControls: [deleteButton])
        )

        let returnButton = makeReturnButton()
        keyboardStackView.addArrangedSubview(
            makeWideIPadSymbolRow(
                wideIPadNumberSecondRow,
                trailingControls: [returnButton],
                leadingSpacerCount: 1,
                trailingInsetInKeyWidths: 0.55
            )
        )

        let pageButton = makePageButton(title: "#+=", destination: .symbols)
        let numberButtons = wideIPadNumberThirdRow.map { makeWideIPadSymbolButton($0) }
        let trailingPageButton = makePageButton(title: "#+=", destination: .symbols)
        keyboardStackView.addArrangedSubview(
            makeWideIPadRow(keyButtons: [pageButton] + numberButtons + [trailingPageButton])
        )
    }

    private func buildWideIPadNumberAlternateRows() {
        let deleteButton = makeDeleteButton()
        keyboardStackView.addArrangedSubview(
            makeWideIPadCharacterRow(numberRows[0], trailingControls: [deleteButton])
        )

        let alternateSecondRow = wideIPadNumberSecondRow.map(\.alternate)
        let returnButton = makeReturnButton()
        keyboardStackView.addArrangedSubview(
            makeWideIPadCharacterRow(
                alternateSecondRow,
                trailingControls: [returnButton],
                leadingSpacerCount: 1,
                trailingInsetInKeyWidths: 0.55
            )
        )

        let leadingPageButton = makePageButton(title: "123", destination: .numbers)
        let alternateThirdRow = wideIPadNumberThirdRow.map(\.alternate)
        let alternateButtons = alternateThirdRow.map { key in
            let button = makeKey(title: key, role: .character)
            button.addAction(
                UIAction { [weak self] _ in self?.enterSymbol(key) },
                for: .touchUpInside
            )
            installKeyPreview(on: button, title: key)
            return button
        }
        let trailingPageButton = makePageButton(title: "123", destination: .numbers)
        keyboardStackView.addArrangedSubview(
            makeWideIPadRow(
                keyButtons: [leadingPageButton] + alternateButtons + [trailingPageButton]
            )
        )
    }

    private func makeWideIPadLetterRow(
        _ keys: [String],
        leadingControls: [UIButton] = [],
        trailingControls: [UIButton] = [],
        trailingKeyButtons: [UIButton] = [],
        leadingSpacerCount: Int = 0,
        trailingInsetInKeyWidths: CGFloat = 0,
        leadingControlWidthMultipliers: [CGFloat] = [],
        trailingControlWidthMultipliers: [CGFloat] = []
    ) -> UIView {
        let keyButtons = keys.map { key in
            let displayedKey = shiftState == .lowercased ? key : key.uppercased()
            let button = makeLetterKey(letter: key, displayedLetter: displayedKey)
            button.addAction(
                UIAction { [weak self] _ in self?.enterLetter(key) },
                for: .touchUpInside
            )
            return button
        }
        return makeWideIPadRow(
            keyButtons: keyButtons + trailingKeyButtons,
            leadingControls: leadingControls,
            trailingControls: trailingControls,
            leadingInsetInKeyWidths: CGFloat(leadingSpacerCount) * 0.45,
            trailingInsetInKeyWidths: trailingInsetInKeyWidths,
            leadingControlWidthMultipliers: leadingControlWidthMultipliers,
            trailingControlWidthMultipliers: trailingControlWidthMultipliers
        )
    }

    private func makeWideIPadCharacterRow(
        _ keys: [String],
        trailingControls: [UIButton],
        leadingSpacerCount: Int = 0,
        trailingInsetInKeyWidths: CGFloat = 0
    ) -> UIView {
        let keyButtons = keys.map { key in
            let button = makeKey(title: key, role: .character)
            button.addAction(
                UIAction { [weak self] _ in self?.enterSymbol(key) },
                for: .touchUpInside
            )
            installKeyPreview(on: button, title: key)
            return button
        }
        return makeWideIPadRow(
            keyButtons: keyButtons,
            trailingControls: trailingControls,
            leadingInsetInKeyWidths: CGFloat(leadingSpacerCount) * 0.45,
            trailingInsetInKeyWidths: trailingInsetInKeyWidths,
            trailingControlWidthMultipliers: [1.25]
        )
    }

    private func makeWideIPadSymbolRow(
        _ keys: [WideSymbolKey],
        trailingControls: [UIButton],
        leadingSpacerCount: Int = 0,
        trailingInsetInKeyWidths: CGFloat = 0
    ) -> UIView {
        let keyButtons = keys.map { makeWideIPadSymbolButton($0) }
        return makeWideIPadRow(
            keyButtons: keyButtons,
            trailingControls: trailingControls,
            leadingInsetInKeyWidths: CGFloat(leadingSpacerCount) * 0.45,
            trailingInsetInKeyWidths: trailingInsetInKeyWidths,
            trailingControlWidthMultipliers: [1.25]
        )
    }

    private func makeWideIPadPunctuationRow(
        pageTitle: String,
        destination: KeyboardPage
    ) -> UIView {
        let pageButton = makePageButton(title: pageTitle, destination: destination)
        let punctuationButtons = punctuationKeys.map { makeWidePunctuationButton($0) }
        return makeWideIPadRow(
            keyButtons: [pageButton] + punctuationButtons,
            leadingInsetInKeyWidths: 2,
            trailingInsetInKeyWidths: 3
        )
    }

    private func makeWideIPadRow(
        keyButtons: [UIButton],
        leadingControls: [UIButton] = [],
        trailingControls: [UIButton] = [],
        leadingInsetInKeyWidths: CGFloat = 0,
        trailingInsetInKeyWidths: CGFloat = 0,
        leadingControlWidthMultipliers: [CGFloat] = [],
        trailingControlWidthMultipliers: [CGFloat] = []
    ) -> UIView {
        let row = UIStackView()
        row.axis = .horizontal
        row.spacing = 5
        row.distribution = .fill

        // iPadOS keeps letter keys uniform, but gives Shift, Delete and Return
        // about 1.25 key widths.  Its home row starts at a half-key inset rather
        // than at a full invisible key slot.
        guard let referenceKey = keyButtons.first else {
            return wrap(row, horizontalInset: 0)
        }

        let leadingInset = leadingInsetInKeyWidths > 0 ? UIView() : nil
        let trailingInset = trailingInsetInKeyWidths > 0 ? UIView() : nil
        if let leadingInset {
            row.addArrangedSubview(leadingInset)
        }
        leadingControls.forEach { row.addArrangedSubview($0) }
        keyButtons.forEach { row.addArrangedSubview($0) }
        trailingControls.forEach { row.addArrangedSubview($0) }
        if let trailingInset {
            row.addArrangedSubview(trailingInset)
        }

        // Activating cross-view constraints is safe only after every view has
        // joined this stack view; otherwise UIKit terminates the extension.
        if let leadingInset {
            leadingInset.widthAnchor.constraint(
                equalTo: referenceKey.widthAnchor,
                multiplier: leadingInsetInKeyWidths
            ).isActive = true
        }
        for keyButton in keyButtons.dropFirst() {
            keyButton.widthAnchor.constraint(equalTo: referenceKey.widthAnchor).isActive = true
        }
        let resolvedLeadingMultipliers = leadingControlWidthMultipliers.count == leadingControls.count
            ? leadingControlWidthMultipliers
            : Array(repeating: 1, count: leadingControls.count)
        let resolvedTrailingMultipliers = trailingControlWidthMultipliers.count == trailingControls.count
            ? trailingControlWidthMultipliers
            : Array(repeating: 1, count: trailingControls.count)
        for (control, multiplier) in zip(leadingControls, resolvedLeadingMultipliers) {
            control.widthAnchor.constraint(
                equalTo: referenceKey.widthAnchor,
                multiplier: multiplier
            ).isActive = true
        }
        for (control, multiplier) in zip(trailingControls, resolvedTrailingMultipliers) {
            control.widthAnchor.constraint(
                equalTo: referenceKey.widthAnchor,
                multiplier: multiplier
            ).isActive = true
        }
        if let trailingInset {
            trailingInset.widthAnchor.constraint(
                equalTo: referenceKey.widthAnchor,
                multiplier: trailingInsetInKeyWidths
            ).isActive = true
        }
        return wrap(row, horizontalInset: 0)
    }

    private func makeShiftButton() -> UIButton {
        let shiftButton = makeIconKey(
            systemName: shiftSymbolName,
            accessibilityLabel: "Shift",
            role: .control,
            height: 50
        )
        shiftButton.addAction(
            UIAction { [weak self] _ in self?.toggleShift() },
            for: .touchUpInside
        )
        return shiftButton
    }

    private func makeWideIPadSymbolButton(_ key: WideSymbolKey) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.contentInsets = .zero
        configuration.background.backgroundColor = characterKeyColor
        configuration.background.cornerRadius = 5

        let button = configuredButton(
            configuration: configuration,
            normalColor: characterKeyColor,
            accessibilityLabel: "\(key.primary)，向下滑動輸入\(key.alternate)",
            height: wideIPadKeyHeight
        )
        button.addAction(
            UIAction { [weak self] _ in self?.enterSymbol(key.primary) },
            for: .touchUpInside
        )

        let alternateLabel = UILabel()
        alternateLabel.text = key.alternate
        alternateLabel.font = .systemFont(ofSize: 14, weight: .regular)
        alternateLabel.textColor = .secondaryLabel
        alternateLabel.textAlignment = .center

        let primaryLabel = UILabel()
        primaryLabel.text = key.primary
        primaryLabel.font = .systemFont(ofSize: 21, weight: .regular)
        primaryLabel.textColor = .label
        primaryLabel.textAlignment = .center

        let usesLooserLabelSpacing = ["@", "#", "$", "&", "(", ")", "‘", "“", "/"]
            .contains(key.primary)
        let labelEdgeInset: CGFloat = usesLooserLabelSpacing ? 0 : 2
        let labels = UIStackView(arrangedSubviews: [alternateLabel, primaryLabel])
        labels.axis = .vertical
        labels.alignment = .center
        labels.spacing = usesLooserLabelSpacing ? 0 : -5
        labels.isUserInteractionEnabled = false
        labels.translatesAutoresizingMaskIntoConstraints = false
        labels.tag = WideSymbolViewTag.labels
        button.addSubview(labels)
        NSLayoutConstraint.activate([
            labels.centerXAnchor.constraint(equalTo: button.centerXAnchor),
            labels.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            labels.topAnchor.constraint(
                greaterThanOrEqualTo: button.topAnchor,
                constant: labelEdgeInset
            ),
            labels.bottomAnchor.constraint(
                lessThanOrEqualTo: button.bottomAnchor,
                constant: -labelEdgeInset
            ),
        ])

        installKeyPreview(on: button, title: key.primary)

        installAlternateFlick(
            on: button,
            alternate: key.alternate
        )
        return button
    }

    private func installAlternateFlick(
        on button: UIButton,
        alternate: String
    ) {
        let previewLabel = UILabel()
        previewLabel.text = alternate
        previewLabel.font = .systemFont(ofSize: 21, weight: .regular)
        previewLabel.textColor = .label
        previewLabel.textAlignment = .center
        previewLabel.isHidden = true
        previewLabel.isUserInteractionEnabled = false
        previewLabel.translatesAutoresizingMaskIntoConstraints = false
        previewLabel.tag = WideSymbolViewTag.alternatePreview
        button.addSubview(previewLabel)
        NSLayoutConstraint.activate([
            previewLabel.centerXAnchor.constraint(equalTo: button.centerXAnchor),
            previewLabel.centerYAnchor.constraint(equalTo: button.centerYAnchor),
        ])

        let alternatePan = UIPanGestureRecognizer(
            target: self,
            action: #selector(handleWideSymbolAlternatePan(_:))
        )
        alternatePan.maximumNumberOfTouches = 1
        alternatePan.cancelsTouchesInView = true
        alternatePan.name = alternate
        button.addGestureRecognizer(alternatePan)
    }

    @objc
    private func handleWideSymbolAlternatePan(_ gesture: UIPanGestureRecognizer) {
        guard let button = gesture.view as? UIButton,
              let alternate = gesture.name
        else { return }

        let translation = gesture.translation(in: button)
        let selectsAlternate = translation.y >= 12
            && abs(translation.y) > abs(translation.x)

        switch gesture.state {
        case .began, .changed:
            setAlternateFlickPreview(selectsAlternate, on: button)
        case .ended:
            setAlternateFlickPreview(false, on: button)
            if selectsAlternate {
                enterSymbol(alternate)
            }
        case .cancelled, .failed:
            setAlternateFlickPreview(false, on: button)
        default:
            break
        }
    }

    private func setAlternateFlickPreview(
        _ isActive: Bool,
        on button: UIButton
    ) {
        button.viewWithTag(WideSymbolViewTag.labels)?.isHidden = isActive
        button.viewWithTag(WideSymbolViewTag.alternatePreview)?.isHidden = !isActive
        button.imageView?.alpha = isActive ? 0 : 1
        button.isHighlighted = isActive
    }

    private func makeWidePunctuationButton(
        _ key: String,
        alternateKey: String? = nil
    ) -> UIButton {
        guard let alternateKey else {
            let button = makeKey(title: key, role: .character)
            button.addAction(
                UIAction { [weak self] _ in self?.enterSymbol(key) },
                for: .touchUpInside
            )
            installKeyPreview(on: button, title: key)
            return button
        }

        let usesAlternatePrimary = shiftState != .lowercased
        if usesAlternatePrimary {
            let button = makeKey(title: alternateKey, role: .character)
            button.addAction(
                UIAction { [weak self] _ in self?.enterWidePunctuation(alternateKey) },
                for: .touchUpInside
            )
            installKeyPreview(on: button, title: alternateKey)
            return button
        }

        var configuration = UIButton.Configuration.plain()
        configuration.contentInsets = .zero
        configuration.background.backgroundColor = characterKeyColor
        configuration.background.cornerRadius = 5

        let button = configuredButton(
            configuration: configuration,
            normalColor: characterKeyColor,
            accessibilityLabel: "\(key)，向下滑動或 Shift 輸入\(alternateKey)",
            height: wideIPadKeyHeight
        )
        button.addAction(
            UIAction { [weak self] _ in self?.enterWidePunctuation(key) },
            for: .touchUpInside
        )

        let alternateLabel = UILabel()
        alternateLabel.text = alternateKey
        alternateLabel.font = .systemFont(ofSize: 14, weight: .regular)
        alternateLabel.textColor = .secondaryLabel
        alternateLabel.textAlignment = .center

        let primaryLabel = UILabel()
        primaryLabel.text = key
        primaryLabel.font = .systemFont(ofSize: 21, weight: .regular)
        primaryLabel.textColor = .label
        primaryLabel.textAlignment = .center

        let labels = UIStackView(arrangedSubviews: [alternateLabel, primaryLabel])
        labels.axis = .vertical
        labels.alignment = .center
        labels.spacing = -5
        labels.isUserInteractionEnabled = false
        labels.translatesAutoresizingMaskIntoConstraints = false
        labels.tag = WideSymbolViewTag.labels
        button.addSubview(labels)
        NSLayoutConstraint.activate([
            labels.centerXAnchor.constraint(equalTo: button.centerXAnchor),
            labels.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            labels.topAnchor.constraint(greaterThanOrEqualTo: button.topAnchor, constant: 2),
            labels.bottomAnchor.constraint(lessThanOrEqualTo: button.bottomAnchor, constant: -2),
        ])

        installKeyPreview(on: button, title: key)

        installAlternateFlick(
            on: button,
            alternate: alternateKey
        )
        return button
    }

    private func enterWidePunctuation(_ symbol: String) {
        enterSymbol(symbol)
        if shiftState == .uppercased {
            shiftState = .lowercased
            rebuildKeyboard()
        }
    }

    private func makeCharacterRow(
        _ keys: [String],
        horizontalInset: CGFloat,
        usesShift: Bool
    ) -> UIView {
        let row = UIStackView()
        row.axis = .horizontal
        row.distribution = .fillEqually
        row.spacing = 5

        for key in keys {
            let displayedKey = usesShift && shiftState != .lowercased
                ? key.uppercased()
                : key
            let button = usesShift
                ? makeLetterKey(letter: key, displayedLetter: displayedKey)
                : makeKey(title: displayedKey, role: .character)
            if !usesShift {
                installKeyPreview(on: button, title: displayedKey)
            }
            button.addAction(
                UIAction { [weak self] _ in
                    if usesShift {
                        self?.enterLetter(key)
                    } else {
                        self?.enterSymbol(key)
                    }
                },
                for: .touchUpInside
            )
            row.addArrangedSubview(button)
        }

        return wrap(row, horizontalInset: horizontalInset)
    }

    private func makeLetterControlRow() -> UIView {
        let row = UIStackView()
        row.axis = .horizontal
        row.spacing = 5
        row.distribution = .fill

        let shiftButton = makeIconKey(
            systemName: shiftSymbolName,
            accessibilityLabel: "Shift",
            role: .control,
            height: 50
        )
        shiftButton.addAction(
            UIAction { [weak self] _ in self?.toggleShift() },
            for: .touchUpInside
        )
        shiftButton.widthAnchor.constraint(
            equalToConstant: compactShiftDeleteKeyWidth
        ).isActive = true
        row.addArrangedSubview(shiftButton)

        var letterButtons: [UIButton] = []
        for key in letterRows[2] {
            let displayedKey = shiftState == .lowercased ? key : key.uppercased()
            let button = makeLetterKey(letter: key, displayedLetter: displayedKey)
            button.addAction(
                UIAction { [weak self] _ in self?.enterLetter(key) },
                for: .touchUpInside
            )
            row.addArrangedSubview(button)
            letterButtons.append(button)
        }
        equalizeWidths(letterButtons)

        let deleteButton = makeDeleteButton(height: 50)
        deleteButton.widthAnchor.constraint(
            equalToConstant: compactShiftDeleteKeyWidth
        ).isActive = true
        row.addArrangedSubview(deleteButton)
        return wrap(row, horizontalInset: 0)
    }

    private func makePunctuationRow(
        pageTitle: String,
        destination: KeyboardPage
    ) -> UIView {
        let row = UIStackView()
        row.axis = .horizontal
        row.spacing = 5
        row.distribution = .fill

        let pageButton = makeKey(title: pageTitle, role: .control, fontSize: 14)
        pageButton.addAction(
            UIAction { [weak self] _ in self?.switchPage(to: destination) },
            for: .touchUpInside
        )
        pageButton.widthAnchor.constraint(equalToConstant: compactPageKeyWidth).isActive = true
        row.addArrangedSubview(pageButton)

        var punctuationButtons: [UIButton] = []
        for key in punctuationKeys {
            let button = makeKey(title: key, role: .character)
            button.addAction(
                UIAction { [weak self] _ in self?.enterSymbol(key) },
                for: .touchUpInside
            )
            installKeyPreview(on: button, title: key)
            row.addArrangedSubview(button)
            punctuationButtons.append(button)
        }
        equalizeWidths(punctuationButtons)

        let deleteButton = makeDeleteButton()
        deleteButton.widthAnchor.constraint(
            equalToConstant: compactShiftDeleteKeyWidth
        ).isActive = true
        row.addArrangedSubview(deleteButton)
        return wrap(row, horizontalInset: 0)
    }

    private func makeBottomRow() -> UIView {
        if layoutMode == .wideIPad {
            return makeWideIPadBottomRow()
        }

        if !showsInputModeSwitchKey {
            return makeCenteredCompactBottomRow()
        }

        let row = UIStackView()
        row.axis = .horizontal
        row.spacing = 5
        row.distribution = .fill

        let pageTitle = currentPage == .letters ? "123" : "ABC"
        let pageDestination = currentPage == .letters
            ? KeyboardPage.numbers
            : KeyboardPage.letters
        let pageButton = makePageButton(title: pageTitle, destination: pageDestination)
        pageButton.widthAnchor.constraint(equalToConstant: compactPageKeyWidth).isActive = true
        row.addArrangedSubview(pageButton)

        if showsInputModeSwitchKey {
            let inputModeButton = makeInputModeButton()
            inputModeButton.widthAnchor.constraint(equalToConstant: 44).isActive = true
            row.addArrangedSubview(inputModeButton)
        }

        let spaceButton = makeSpaceButton()
        row.addArrangedSubview(spaceButton)

        for button in [makePunctuationButton(","), makeEmojiButton()] {
            button.widthAnchor.constraint(
                equalToConstant: compactPageKeyWidth
            ).isActive = true
            row.addArrangedSubview(button)
        }

        let returnButton = makeReturnButton()
        returnButton.widthAnchor.constraint(equalToConstant: compactReturnKeyWidth).isActive = true
        row.addArrangedSubview(returnButton)

        return wrap(row, horizontalInset: 0)
    }

    private func makeCenteredCompactBottomRow() -> UIView {
        let row = UIView()

        let pageTitle = currentPage == .letters ? "123" : "ABC"
        let pageDestination = currentPage == .letters
            ? KeyboardPage.numbers
            : KeyboardPage.letters
        let pageButton = makePageButton(title: pageTitle, destination: pageDestination)

        let commaButton = makePunctuationButton(",")
        let spaceButton = makeSpaceButton(minimumWidth: 44)
        let emojiButton = makeEmojiButton()
        let returnButton = makeReturnButton()

        let buttons = [pageButton, commaButton, spaceButton, emojiButton, returnButton]
        buttons.forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview($0)
        }

        NSLayoutConstraint.activate([
            pageButton.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            pageButton.topAnchor.constraint(equalTo: row.topAnchor),
            pageButton.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            pageButton.widthAnchor.constraint(equalToConstant: compactPageKeyWidth),

            commaButton.leadingAnchor.constraint(equalTo: pageButton.trailingAnchor, constant: 5),
            commaButton.topAnchor.constraint(equalTo: row.topAnchor),
            commaButton.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            commaButton.widthAnchor.constraint(equalToConstant: compactPageKeyWidth),

            spaceButton.leadingAnchor.constraint(equalTo: commaButton.trailingAnchor, constant: 5),
            spaceButton.trailingAnchor.constraint(equalTo: emojiButton.leadingAnchor, constant: -5),
            spaceButton.topAnchor.constraint(equalTo: row.topAnchor),
            spaceButton.bottomAnchor.constraint(equalTo: row.bottomAnchor),

            returnButton.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            returnButton.topAnchor.constraint(equalTo: row.topAnchor),
            returnButton.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            returnButton.widthAnchor.constraint(equalToConstant: compactPageKeyWidth),

            emojiButton.trailingAnchor.constraint(equalTo: returnButton.leadingAnchor, constant: -5),
            emojiButton.topAnchor.constraint(equalTo: row.topAnchor),
            emojiButton.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            emojiButton.widthAnchor.constraint(equalToConstant: compactPageKeyWidth),
        ])

        return row
    }

    private func makePunctuationButton(_ punctuation: String) -> UIButton {
        let button = makeKey(title: punctuation, role: .character)
        button.addAction(
            UIAction { [weak self] _ in self?.enterSymbol(punctuation) },
            for: .touchUpInside
        )
        installKeyPreview(on: button, title: punctuation)
        return button
    }

    private func makeEmojiButton(height: CGFloat? = nil) -> UIButton {
        let button = makeIconKey(
            systemName: "face.smiling",
            accessibilityLabel: "表情符號",
            role: .character,
            height: height
        )
        button.addAction(UIAction { [weak self] _ in self?.showEmojiPanel() }, for: .touchUpInside)
        return button
    }

    private func showEmojiPanel() {
        guard isKeyboardVisible, emojiPanel == nil, diagnosticOverlay == nil, clipboardPanel == nil,
              let panel = EmojiPanelView(
                onSelect: { [weak self] emoji in self?.enterSymbol(emoji) },
                onClose: { [weak self] in self?.closeEmojiPanel() }
              )
        else { return }

        stopDeleteRepeat()
        hideKeyPreview()
        setCursorTrackpadAppearance(active: false)
        emojiPanel = panel
        rootStack.isHidden = true
        panel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(panel)
        NSLayoutConstraint.activate([
            panel.topAnchor.constraint(equalTo: view.topAnchor),
            panel.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            panel.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            panel.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        panel.focusCloseButton()
    }

    private func closeEmojiPanel(restoreAccessibilityFocus: Bool = true) {
        guard let emojiPanel else { return }
        emojiPanel.removeFromSuperview()
        self.emojiPanel = nil
        rootStack.isHidden = false
        if restoreAccessibilityFocus {
            UIAccessibility.post(notification: .screenChanged, argument: nil)
        }
    }

    private func makeWideIPadBottomRow() -> UIView {
        let row = UIStackView()
        row.axis = .horizontal
        row.spacing = 5
        row.distribution = .fill

        let inputModeButton = makeInputModeButton()
        row.addArrangedSubview(inputModeButton)
        inputModeButton.widthAnchor.constraint(
            equalTo: row.widthAnchor,
            multiplier: 0.085
        ).isActive = true

        let pageTitle = currentPage == .letters ? "123" : "ABC"
        let pageDestination = currentPage == .letters
            ? KeyboardPage.numbers
            : KeyboardPage.letters
        let leadingPageButton = makePageButton(title: pageTitle, destination: pageDestination)
        row.addArrangedSubview(leadingPageButton)
        leadingPageButton.widthAnchor.constraint(
            equalTo: row.widthAnchor,
            multiplier: 0.09
        ).isActive = true

        row.addArrangedSubview(makeSpaceButton())

        let trailingPageButton = makePageButton(title: pageTitle, destination: pageDestination)
        row.addArrangedSubview(trailingPageButton)
        trailingPageButton.widthAnchor.constraint(
            equalTo: row.widthAnchor,
            multiplier: 0.125
        ).isActive = true

        let dismissButton = makeIconKey(
            systemName: "keyboard.chevron.compact.down",
            accessibilityLabel: "收起鍵盤",
            role: .control
        )
        dismissButton.addAction(
            UIAction { [weak self] _ in self?.dismissKeyboard() },
            for: .touchUpInside
        )
        row.addArrangedSubview(dismissButton)
        dismissButton.widthAnchor.constraint(
            equalTo: row.widthAnchor,
            multiplier: 0.125
        ).isActive = true

        return wrap(row, horizontalInset: 0)
    }

    private func makePageButton(title: String, destination: KeyboardPage) -> UIButton {
        let pageButton = makeKey(
            title: title,
            role: .control,
            fontSize: layoutMode == .wideIPad ? 22 : 14
        )
        pageButton.addAction(
            UIAction { [weak self] _ in self?.switchPage(to: destination) },
            for: .touchUpInside
        )
        return pageButton
    }

    @objc private func handleDiagnosticInputModeList(from view: UIView, with event: UIEvent) {
        // Keep forwarding every event, including moves, to preserve UIKit's menu handling.
        // Only log boundaries so a long press/drag does not flood the log.
        if let touches = event.allTouches {
            let phases = Set(touches.map { $0.phase.rawValue })
            for phase in phases.sorted() where phase == UITouch.Phase.began.rawValue
                || phase == UITouch.Phase.ended.rawValue
                || phase == UITouch.Phase.cancelled.rawValue {
                recordDiagnostic("globe.touch", details: "phase=\(phase)")
            }
        }
        handleInputModeList(from: view, with: event)
    }

    private func makeInputModeButton() -> UIButton {
        let inputModeButton = makeIconKey(
            systemName: "globe",
            accessibilityLabel: "切換鍵盤",
            role: .control
        )
        inputModeButton.addTarget(
            self,
            action: #selector(handleDiagnosticInputModeList(from:with:)),
            for: .allTouchEvents
        )
        return inputModeButton
    }

    private func makeSpaceButton(minimumWidth: CGFloat = 105) -> UIButton {
        let spaceButton = makeKey(title: "HybridIME", role: .character, fontSize: 16)
        spaceButton.accessibilityLabel = "空格"
        spaceButton.addAction(
            UIAction { [weak self] _ in self?.commitSpace() },
            for: .touchUpInside
        )
        let cursorGesture = UILongPressGestureRecognizer(
            target: self,
            action: #selector(handleSpaceCursorGesture(_:))
        )
        cursorGesture.minimumPressDuration = 0.35
        cursorGesture.allowableMovement = 24
        cursorGesture.cancelsTouchesInView = true
        spaceButton.addGestureRecognizer(cursorGesture)
        spaceButton.widthAnchor.constraint(
            greaterThanOrEqualToConstant: minimumWidth
        ).isActive = true
        self.spaceButton = spaceButton
        return spaceButton
    }

    private func makeReturnButton() -> UIButton {
        let returnButton = makeIconKey(
            systemName: "arrow.turn.down.left",
            accessibilityLabel: "Return",
            role: .control
        )
        returnButton.addAction(
            UIAction { [weak self] _ in self?.commitReturn() },
            for: .touchUpInside
        )
        self.returnButton = returnButton
        return returnButton
    }

    private func makeDeleteButton(height: CGFloat? = nil) -> UIButton {
        let button = makeIconKey(
            systemName: "delete.left",
            accessibilityLabel: "刪除",
            role: .control,
            height: height
        )
        button.addAction(
            UIAction { [weak self] _ in self?.deleteBackward() },
            for: .touchUpInside
        )
        let deleteGesture = UILongPressGestureRecognizer(
            target: self,
            action: #selector(handleDeleteLongPress(_:))
        )
        deleteGesture.minimumPressDuration = 0.35
        deleteGesture.allowableMovement = 24
        deleteGesture.cancelsTouchesInView = true
        button.addGestureRecognizer(deleteGesture)
        return button
    }

    private func makeKey(
        title: String,
        role: KeyRole,
        fontSize: CGFloat = 21,
        height: CGFloat? = nil
    ) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.title = title
        configuration.contentInsets = .zero
        configuration.baseForegroundColor = .label
        configuration.background.backgroundColor = keyColor(for: role)
        configuration   .background.cornerRadius = controlKeyCornerRadius(for: role)
        // The button retains this transformer. Capture the computed font rather
        // than self, which owns the button through the keyboard view hierarchy.
        let titleFont = UIFont.systemFont(
            ofSize: controlKeyFontSize(fontSize, for: role),
            weight: .regular
        )
        configuration.titleTextAttributesTransformer =
            UIConfigurationTextAttributesTransformer { attributes in
                var attributes = attributes
                attributes.font = titleFont
                return attributes
            }

        return configuredButton(
            configuration: configuration,
            normalColor: keyColor(for: role),
            accessibilityLabel: title,
            height: height ?? defaultKeyHeight
        )
    }

    private func makeLetterKey(
        letter: String,
        displayedLetter: String
    ) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.contentInsets = .zero
        configuration.background.backgroundColor = characterKeyColor
        configuration.background.cornerRadius = 5

        let root = cangjieRoots(for: letter)
        let button = configuredButton(
            configuration: configuration,
            normalColor: characterKeyColor,
            accessibilityLabel: "\(displayedLetter)，倉頡字根\(root)",
            height: 50
        )

        let isLandscapePhone = layoutMode == .landscapePhone

        let rootLabel = UILabel()
        rootLabel.text = root
        rootLabel.font = .systemFont(
            ofSize: isLandscapePhone ? 17 : 21,
            weight: .regular
        )
        rootLabel.textColor = .label
        rootLabel.textAlignment = .center

        let letterLabel = UILabel()
        letterLabel.text = displayedLetter
        letterLabel.font = .systemFont(
            ofSize: isLandscapePhone ? 16 : 21,
            weight: .regular
        )
        letterLabel.textColor = .secondaryLabel
        letterLabel.textAlignment = .center

        let labels = UIStackView(arrangedSubviews: [rootLabel, letterLabel])
        labels.axis = isLandscapePhone ? .horizontal : .vertical
        labels.alignment = .center
        labels.spacing = isLandscapePhone ? 2 : -6
        labels.isUserInteractionEnabled = false
        labels.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(labels)
        NSLayoutConstraint.activate([
            labels.centerXAnchor.constraint(equalTo: button.centerXAnchor),
            labels.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            labels.topAnchor.constraint(greaterThanOrEqualTo: button.topAnchor, constant: 2),
            labels.bottomAnchor.constraint(lessThanOrEqualTo: button.bottomAnchor, constant: -2),
        ])
        installKeyPreview(on: button, title: root, subtitle: displayedLetter)
        swipeLetterButtons[letter.lowercased()] = button
        return button
    }

    private func installKeyPreview(
        on button: UIButton,
        title: String,
        subtitle: String? = nil
    ) {
        button.addAction(
            UIAction { [weak self, weak button] _ in
                guard let button else { return }
                self?.showKeyPreview(for: button, title: title, subtitle: subtitle)
            },
            for: .touchDown
        )
        button.addTarget(
            self,
            action: #selector(hideKeyPreview),
            for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit]
        )
    }

    private func showKeyPreview(for button: UIButton, title: String, subtitle: String?) {
        guard keepsKeyboardResources, hasBuiltKeyboard else { return }
        let keyPreview: KeyPreviewView
        if let existing = self.keyPreview {
            keyPreview = existing
        } else {
            keyPreview = KeyPreviewView()
            self.keyPreview = keyPreview
            view.addSubview(keyPreview)
        }
        let sourceFrame = button.convert(button.bounds, to: view)
        let previewWidth: CGFloat
        if layoutMode == .landscapePhone {
            previewWidth = min(max(sourceFrame.width * 1.45, 46), 78)
        } else {
            previewWidth = min(max(sourceFrame.width * 1.55, 60), 102)
        }
        let previewHeight = sourceFrame.height + 66
        let previewX = min(
            max(sourceFrame.midX - previewWidth / 2, 3),
            view.bounds.width - previewWidth - 3
        )
        keyPreview.frame = CGRect(
            x: previewX,
            y: max(0, sourceFrame.maxY - previewHeight),
            width: previewWidth,
            height: previewHeight
        )
        keyPreview.show(
            title: title,
            subtitle: subtitle,
            sourceSize: sourceFrame.size,
            usesHorizontalLabels: layoutMode == .landscapePhone
        )
        keyPreview.isHidden = false
        view.bringSubviewToFront(keyPreview)
    }

    @objc
    private func hideKeyPreview() {
        keyPreview?.isHidden = true
    }

    private func makeIconKey(
        systemName: String,
        accessibilityLabel: String,
        role: KeyRole,
        height: CGFloat? = nil
    ) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: systemName)
        configuration.contentInsets = .zero
        configuration.preferredSymbolConfigurationForImage = controlKeySymbolConfiguration(for: role)
        configuration.baseForegroundColor = .label
        configuration.background.backgroundColor = keyColor(for: role)
        configuration.background.cornerRadius = controlKeyCornerRadius(for: role)

        return configuredButton(
            configuration: configuration,
            normalColor: keyColor(for: role),
            accessibilityLabel: accessibilityLabel,
            height: height ?? defaultKeyHeight
        )
    }

    private func configuredButton(
        configuration: UIButton.Configuration,
        normalColor: UIColor,
        accessibilityLabel: String,
        height: CGFloat
    ) -> UIButton {
        let normalForegroundColor = configuration.baseForegroundColor
        let button = UIButton(configuration: configuration)
        button.accessibilityLabel = accessibilityLabel
        button.layer.shadowColor = UIColor.black.cgColor
        button.layer.shadowOpacity = 0.22
        button.layer.shadowRadius = 0.5
        button.layer.shadowOffset = CGSize(width: 0, height: 1)
        let heightConstraint = button.heightAnchor.constraint(equalToConstant: height)
        heightConstraint.priority = UILayoutPriority(749)
        button.setContentCompressionResistancePriority(
            UILayoutPriority(748),
            for: .vertical
        )
        heightConstraint.isActive = true
        button.configurationUpdateHandler = { [weak self] button in
            guard var configuration = button.configuration else { return }
            if let self, self.isCursorTrackpadAppearanceActive {
                configuration.baseForegroundColor = .clear
                configuration.background.backgroundColor = self.cursorTrackpadKeyColor
            } else {
                configuration.baseForegroundColor = normalForegroundColor
                configuration.background.backgroundColor = button.isHighlighted
                    ? UIColor.systemGray2
                    : normalColor
            }
            button.configuration = configuration
        }
        return button
    }

    private var defaultKeyHeight: CGFloat {
        layoutMode == .wideIPad ? wideIPadKeyHeight : 42
    }

    private func wrap(
        _ row: UIView,
        horizontalInset: CGFloat
    ) -> UIView {
        let container = UIView()
        row.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: horizontalInset),
            row.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -horizontalInset),
            row.topAnchor.constraint(equalTo: container.topAnchor),
            row.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        return container
    }

    private func equalizeWidths(_ buttons: [UIButton]) {
        guard let first = buttons.first else { return }
        buttons.dropFirst().forEach {
            $0.widthAnchor.constraint(equalTo: first.widthAnchor).isActive = true
        }
    }

    private func switchPage(to page: KeyboardPage) {
        if page != currentPage {
            resetCompositionState()
        }
        let pageChanged = currentPage != page
        currentPage = page
        if pageChanged { recordDiagnostic("page.changed") }
        if page != .letters {
            shiftState = .lowercased
        }
        rebuildKeyboard()
        refreshComposition()
    }

    private func toggleShift() {
        // Keep a valid swipe list available for Shift-tap forgetting or replacement.
        let replacement = pendingSwipeReplacement.flatMap {
            matchesSwipeContext($0.context) ? $0 : nil
        }
        let raw = pendingRawSwipe.flatMap {
            matchesSwipeContext($0.context) ? $0 : nil
        }
        if replacement != nil || raw != nil {
            pendingRawSwipe = nil
            pendingSwipeReplacement = nil
            swipeContext = nil
        } else {
            finalizeSwipeReplacement()
        }
        let now = ProcessInfo.processInfo.systemUptime
        let isDoubleTap = now - lastShiftTapTime < 0.4
        lastShiftTapTime = now

        switch shiftState {
        case .lowercased:
            shiftState = .uppercased
        case .uppercased:
            shiftState = isDoubleTap ? .capsLocked : .lowercased
        case .capsLocked:
            shiftState = .lowercased
        }
        rebuildKeyboard()
        if let replacement {
            _ = showSwipeReplacements(for: replacement.insertedText, snapshot: replacement.snapshot)
        }
        if let raw { rememberRawSwipe(raw.letters, insertedText: raw.insertedText) }
    }

    private func enterLetter(_ key: String) {
        finalizeSwipeReplacement()
        if swipeContext != nil { resetCompositionState() }
        loadDecoderIfNeeded()
        if pendingPunctuationSelection != nil {
            resetCompositionState()
        }
        if isSelectingAssociation {
            dismissAssociation(clearContext: false)
        }
        let text = shiftState == .lowercased ? key : key.uppercased()
        typingDocument.insertText(text)
        buffer.append(text)
        refreshComposition()

        if shiftState == .uppercased {
            shiftState = .lowercased
            rebuildKeyboard()
        }
    }

    private func enterSymbol(_ symbol: String) {
        finalizeSwipeReplacement()
        if let punctuation = PunctuationStrategy.definition(for: symbol) {
            beginPunctuationSelection(punctuation)
            return
        }
        resetCompositionState()
        typingDocument.insertText(symbol)
        refreshComposition()
    }

    private func beginPunctuationSelection(_ punctuation: PunctuationDefinition) {
        let forceFullWidth = punctuationFullWidthPreferenceForCurrentComposition()

        if !buffer.isEmpty,
           forceFullWidth == true,
           let learnedCandidate
        {
            _ = replaceTypedCode(with: learnedCandidate)
        } else {
            resetCompositionState()
        }

        let useFullWidth = forceFullWidth
            ?? PunctuationStrategy.usesFullWidth(
                before: typingDocument.documentContextBeforeInput
            )
            ?? false
        let defaultCandidate = PunctuationStrategy.defaultCandidate(
            for: punctuation,
            useFullWidth: useFullWidth
        )

        resetCompositionState()
        typingDocument.insertText(defaultCandidate)
        showPunctuationCandidates(punctuation, insertedText: defaultCandidate)
    }

    private func showPunctuationCandidates(
        _ punctuation: PunctuationDefinition,
        insertedText: String
    ) {
        currentCandidates = PunctuationStrategy.orderedCandidates(
            for: punctuation,
            defaultCandidate: insertedText
        )
        pendingPunctuationSelection = PendingPunctuationSelection(
            insertedText: insertedText,
            definition: punctuation
        )
        rebuildCandidateButtons()
    }

    private func punctuationFullWidthPreferenceForCurrentComposition() -> Bool? {
        guard !buffer.isEmpty else { return nil }
        guard let learnedCandidate,
              learnedCandidate != buffer,
              PunctuationStrategy.isChinese(learnedCandidate)
        else { return false }
        return true
    }

    private func deleteBackward() {
        if pendingSwipeReplacement != nil || pendingRawSwipe != nil { resetCompositionState() }
        if swipeContext != nil {
            resetCompositionState()
            refreshComposition()
            return
        }
        if !buffer.isEmpty,
           typingDocument.documentContextBeforeInput?.hasSuffix(buffer) == true
        {
            buffer.removeLast()
        } else {
            resetCompositionState()
        }
        typingDocument.deleteBackward()
        refreshComposition()
    }

    @objc
    private func handleDeleteLongPress(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began:
            stopDeleteRepeat()
            deleteBackward()

            let timer = Timer(
                timeInterval: 0.08,
                target: self,
                selector: #selector(repeatDeleteBackward),
                userInfo: nil,
                repeats: true
            )
            deleteRepeatTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        case .ended, .cancelled, .failed:
            stopDeleteRepeat()
        default:
            break
        }
    }

    @objc
    private func repeatDeleteBackward() {
        deleteBackward()
    }

    private func stopDeleteRepeat() {
        deleteRepeatTimer?.invalidate()
        deleteRepeatTimer = nil
    }

    private func commitSpace() {
        if commitRawSwipeIfRequested() { return }
        finalizeSwipeReplacement()
        if swipeContext != nil { resetCompositionState() }
        if shiftState == .lowercased,
           buffer.isEmpty,
           pendingPunctuationSelection == nil,
           isAwaitingSecondSpace,
           typingDocument.documentContextBeforeInput?.hasSuffix(" ") == true
        {
            let useFullWidth = PunctuationStrategy.usesFullWidth(
                before: typingDocument.documentContextBeforeInput
            ) ?? false
            typingDocument.deleteBackward()
            resetCompositionState()
            typingDocument.insertText(useFullWidth ? "。" : ".")
            refreshComposition()
            return
        }

        isAwaitingSecondSpace = false
        if shiftState != .lowercased {
            let typedCode = buffer
            if !typedCode.isEmpty {
                SmartCandidateRanker.shared.replaceLearning(
                    code: typedCode,
                    candidate: typedCode
                )
            }
            resetCompositionState()
            if shiftState == .uppercased {
                shiftState = .lowercased
                rebuildKeyboard()
            }
            refreshComposition()
            return
        }

        if isSelectingAssociation {
            if case .association(let suggestion) = currentCandidateActions.first,
               suggestion.isMostRecentSelection
            {
                commitAssociation(suggestion)
            } else {
                resetCompositionState()
                typingDocument.insertText(" ")
                isAwaitingSecondSpace = true
                refreshComposition()
            }
            return
        }

        if learnedCandidate == buffer, !buffer.isEmpty {
            let typedCode = buffer
            typingDocument.insertText(" ")
            finishCommittedText(typedCode)
            isAwaitingSecondSpace = true
            return
        }
        if let learnedCandidate,
           replaceTypedCode(with: learnedCandidate, showingAssociations: true)
        {
            return
        }

        let typedCode = buffer
        if !typedCode.isEmpty {
            typingDocument.insertText(" ")
            finishCommittedText(typedCode)
            isAwaitingSecondSpace = true
            return
        }
        resetCompositionState()
        typingDocument.insertText(" ")
        isAwaitingSecondSpace = true
        refreshComposition()
    }

    @objc
    private func handleSpaceCursorGesture(_ gesture: UILongPressGestureRecognizer) {
        guard let spaceButton = gesture.view as? UIButton else { return }

        switch gesture.state {
        case .began:
            cursorGestureStartPoint = gesture.location(in: view)
            cursorHorizontalGestureStep = 0
            cursorVerticalGestureStep = 0
            cursorPreferredColumn = currentCursorColumn
            resetCompositionState()
            refreshComposition()
            setCursorTrackpadAppearance(active: true)
            updateSpaceButtonTitle("移動游標", accessibilityLabel: "移動游標")
            cursorFeedbackGenerator.prepare()
        case .changed:
            let location = gesture.location(in: view)
            let horizontalDistance = location.x - cursorGestureStartPoint.x
            let verticalDistance = location.y - cursorGestureStartPoint.y

            var didMove = false
            let horizontalStep = Int(horizontalDistance / cursorMovementThreshold)
            let horizontalOffset = horizontalStep - cursorHorizontalGestureStep
            if horizontalOffset != 0 {
                typingDocument.adjustTextPosition(
                    byCharacterOffset: horizontalOffset
                )
                cursorHorizontalGestureStep = horizontalStep
                cursorPreferredColumn = currentCursorColumn
                didMove = true
            }

            let verticalStep = Int(verticalDistance / cursorVerticalMovementThreshold)
            let lineOffset = verticalStep - cursorVerticalGestureStep
            if lineOffset != 0 {
                if moveCursorByLogicalLines(lineOffset) {
                    didMove = true
                }
                cursorVerticalGestureStep = verticalStep
            }

            if didMove {
                cursorFeedbackGenerator.selectionChanged()
                cursorFeedbackGenerator.prepare()
            }
        case .ended, .cancelled, .failed:
            cursorGestureStartPoint = .zero
            cursorHorizontalGestureStep = 0
            cursorVerticalGestureStep = 0
            cursorPreferredColumn = 0
            updateSpaceButtonTitle("HybridIME", accessibilityLabel: "空格")
            setCursorTrackpadAppearance(active: false)
        default:
            break
        }

        spaceButton.isHighlighted = gesture.state == .began || gesture.state == .changed
    }

    private func setCursorTrackpadAppearance(active: Bool) {
        guard isCursorTrackpadAppearanceActive != active else { return }

        isCursorTrackpadAppearanceActive = active
        if active {
            hideKeyPreview()
        }
        updateCursorTrackpadLabelVisibility(in: keyboardStackView, hidden: active)
        if !active {
            cursorTrackpadLabelVisibility.removeAll()
        }
        refreshButtonAppearance(in: keyboardStackView)
    }

    private func updateCursorTrackpadLabelVisibility(
        in view: UIView,
        hidden: Bool
    ) {
        if let label = view as? UILabel {
            let identifier = ObjectIdentifier(label)
            if hidden {
                cursorTrackpadLabelVisibility[identifier] = label.isHidden
                label.isHidden = true
            } else if let wasHidden = cursorTrackpadLabelVisibility[identifier] {
                label.isHidden = wasHidden
            }
        }
        view.subviews.forEach {
            updateCursorTrackpadLabelVisibility(in: $0, hidden: hidden)
        }
    }

    private var currentCursorColumn: Int {
        let beforeCursor = typingDocument.documentContextBeforeInput ?? ""
        guard let newline = beforeCursor.lastIndex(of: "\n") else {
            return beforeCursor.count
        }
        return beforeCursor[beforeCursor.index(after: newline)...].count
    }

    private func moveCursorByLogicalLines(_ lineOffset: Int) -> Bool {
        let direction = lineOffset > 0 ? 1 : -1
        var didMove = false
        for _ in 0..<abs(lineOffset) {
            let movedToLogicalLine = direction > 0
                ? moveCursorToNextLogicalLine()
                : moveCursorToPreviousLogicalLine()
            let moved = movedToLogicalLine || moveCursorByEstimatedLine(direction)
            guard moved else { break }
            didMove = true
        }
        return didMove
    }

    private func moveCursorByEstimatedLine(_ direction: Int) -> Bool {
        typingDocument.adjustTextPosition(
            byCharacterOffset: direction * cursorEstimatedCharactersPerLine
        )
        return true
    }

    private func moveCursorToPreviousLogicalLine() -> Bool {
        guard let beforeCursor = typingDocument.documentContextBeforeInput,
              let newline = beforeCursor.lastIndex(of: "\n")
        else { return false }

        let currentLineStart = beforeCursor.index(after: newline)
        let currentColumn = beforeCursor[currentLineStart...].count
        let previousText = beforeCursor[..<newline]
        let previousLineStart = previousText.lastIndex(of: "\n").map {
            previousText.index(after: $0)
        } ?? previousText.startIndex
        let previousLineLength = previousText[previousLineStart...].count
        let targetColumn = min(cursorPreferredColumn, previousLineLength)
        let offset = -(currentColumn + 1 + previousLineLength - targetColumn)
        typingDocument.adjustTextPosition(byCharacterOffset: offset)
        return true
    }

    private func moveCursorToNextLogicalLine() -> Bool {
        guard let afterCursor = typingDocument.documentContextAfterInput,
              let newline = afterCursor.firstIndex(of: "\n")
        else { return false }

        let currentLineRemainder = afterCursor[..<newline].count
        let nextLineStart = afterCursor.index(after: newline)
        let remainingText = afterCursor[nextLineStart...]
        let nextLineEnd = remainingText.firstIndex(of: "\n") ?? remainingText.endIndex
        let nextLineLength = remainingText[..<nextLineEnd].count
        let targetColumn = min(cursorPreferredColumn, nextLineLength)
        let offset = currentLineRemainder + 1 + targetColumn
        typingDocument.adjustTextPosition(byCharacterOffset: offset)
        return true
    }

    private func updateSpaceButtonTitle(
        _ title: String,
        accessibilityLabel: String
    ) {
        guard let spaceButton, var configuration = spaceButton.configuration else { return }
        configuration.title = title
        spaceButton.configuration = configuration
        spaceButton.accessibilityLabel = accessibilityLabel
    }

    private func commitReturn() {
        if let clipboardDraft, case .category = clipboardDraft.target {
            saveClipboardDraft()
            return
        }
        finalizeSwipeReplacement()
        resetCompositionState()
        typingDocument.insertText("\n")
        refreshComposition()
    }

    private func forgetLearnedCandidate(_ candidate: String) -> Bool {
        guard clipboardDraft == nil, shiftState != .lowercased,
              pendingPunctuationSelection == nil,
              candidate == learnedCandidate,
              let index = currentCandidates.firstIndex(of: candidate),
              currentCandidateActions.indices.contains(index) else { return false }
        let pending = pendingSwipeReplacement
        let raw = pendingRawSwipe
        if let raw, !matchesSwipeContext(raw.context) { return false }
        if let pending, !matchesSwipeContext(pending.context) { return false }

        let code: String
        switch currentCandidateActions[index] {
        case .cangjie(let text, let candidateCode):
            code = candidateCode
            SmartCandidateRanker.shared.forget(code: code, candidate: text)
        case .raw(let text):
            guard !buffer.isEmpty else { return false }
            code = buffer
            SmartCandidateRanker.shared.forget(code: code, candidate: text)
        case .association(let suggestion):
            guard isSelectingAssociation, suggestion.isMostRecentSelection,
                  let language = associationLanguage else { return false }
            associationDictionary.forgetSelection(suggestion)
            pendingRawSwipe = nil
            if shiftState == .uppercased {
                shiftState = .lowercased
                rebuildKeyboard()
            }
            showAssociations(context: associationContext, language: language)
            if let raw { rememberRawSwipe(raw.letters, insertedText: raw.insertedText) }
            return true
        case .dictionary, .translation:
            return false
        }

        // Rebuilding Shift must not discard the already committed swipe or its context.
        pendingRawSwipe = nil
        if pending != nil {
            pendingSwipeReplacement = nil
            swipeContext = nil
        }
        if shiftState == .uppercased {
            shiftState = .lowercased
            rebuildKeyboard()
        }
        if let pending {
            let keys = compositionKeys()
            if keys == cachedCompositionKeys, let matches = compositionPathCache[code.lowercased()] {
                let snapshot = compositionCandidates(
                    for: code, precedingChinese: pending.snapshot.precedingChinese,
                    canonicalMatches: matches
                )
                _ = showSwipeReplacements(for: pending.insertedText, snapshot: snapshot)
            } else {
                let fallback = compositionCandidates(
                    for: code, precedingChinese: pending.snapshot.precedingChinese,
                    canonicalMatches: pending.snapshot.canonicalMatches
                )
                _ = showSwipeReplacements(for: pending.insertedText, snapshot: fallback)
                refreshForgottenSwipeCandidates(code: code)
            }
        } else {
            refreshComposition()
        }
        if let raw { rememberRawSwipe(raw.letters, insertedText: raw.insertedText) }
        return true
    }

    private func selectCandidate(_ candidate: String) {
        if forgetLearnedCandidate(candidate) { return }
        if pendingSwipeReplacement != nil {
            selectSwipeReplacement(candidate)
            return
        }
        if pendingPunctuationSelection != nil {
            selectPunctuationCandidate(candidate)
            return
        }

        guard let index = currentCandidates.firstIndex(of: candidate),
              currentCandidateActions.indices.contains(index)
        else { return }

        switch currentCandidateActions[index] {
        case .cangjie(let text, let code):
            if clipboardDraft == nil {
                SmartCandidateRanker.shared.record(code: code, candidate: text)
            }
            _ = replaceTypedCode(with: text, showingAssociations: true)
        case .raw(let text):
            finishCommittedText(text)
        case .dictionary(let text):
            _ = replaceTypedCode(with: text, showingAssociations: true)
        case .translation(let text, let prefixCharacterCount):
            commitTranslation(
                text,
                replacingPrefixCharacterCount: prefixCharacterCount
            )
        case .association(let suggestion):
            commitAssociation(suggestion)
        }
    }

    private func selectPunctuationCandidate(_ candidate: String) {
        guard let pendingPunctuationSelection,
              currentCandidates.contains(candidate)
        else { return }

        let insertedText = pendingPunctuationSelection.insertedText
        if candidate != insertedText,
           typingDocument.documentContextBeforeInput?.hasSuffix(insertedText) == true
        {
            for _ in insertedText {
                typingDocument.deleteBackward()
            }
            typingDocument.insertText(candidate)

            if candidate == "`", let punctuation = PunctuationStrategy.definition(for: candidate) {
                showPunctuationCandidates(punctuation, insertedText: candidate)
                return
            }
        }

        resetCompositionState()
        refreshComposition()
    }

    private func replaceTypedCode(
        with replacement: String,
        showingAssociations: Bool = false
    ) -> Bool {
        guard !buffer.isEmpty,
              typingDocument.documentContextBeforeInput?.hasSuffix(buffer) == true
        else { return false }

        for _ in buffer {
            typingDocument.deleteBackward()
        }
        typingDocument.insertText(replacement)
        if showingAssociations {
            finishCommittedText(replacement)
        } else {
            resetCompositionState()
            refreshComposition()
        }
        return true
    }

    private func resetCompositionState() {
        cancelSwipeInput()
        isAwaitingSecondSpace = false
        buffer = ""
        currentCandidates = []
        currentCandidateActions = []
        learnedCandidate = nil
        pendingPunctuationSelection = nil
        isSelectingAssociation = false
        associationContext = ""
        associationLanguage = nil
        learnedChineseContext = ""
    }

    private func refreshComposition() {
        guard !buffer.isEmpty else {
            currentCandidateActions = []
            currentCandidates = []
            learnedCandidate = nil
            compositionLabel.text = ""
            rebuildCandidateButtons()
            return
        }

        let snapshot = compositionCandidates(
            for: buffer, precedingChinese: chineseTextBeforeComposition()
        )
        currentCandidateActions = snapshot.actions
        currentCandidates = snapshot.actions.map(\.text)
        learnedCandidate = snapshot.learned
        isSelectingAssociation = false
        let roots = cangjieRoots(for: buffer)
        compositionLabel.text = "\(roots)  ·  \(buffer)"
        rebuildCandidateButtons()
    }

    private func compositionKeys() -> [SwipeKey] {
        swipeLetterButtons.keys.sorted().compactMap { letter -> SwipeKey? in
            guard let button = swipeLetterButtons[letter] else { return nil }
            let frame = button.convert(button.bounds, to: keyboardStackView)
            guard frame.width > 0, frame.height > 0 else { return nil }
            return SwipeKey(letter: letter, x: Double(frame.midX), y: Double(frame.midY))
        }
    }

    private func canonicalCompositionMatches(for code: String) async throws -> [SwipeCodeMatch] {
        try Task.checkCancellation()
        guard (2...5).contains(code.count) else { return [] }
        let keys = compositionKeys()
        if keys != cachedCompositionKeys {
            cachedCompositionKeys = keys
            compositionPathCache.removeAll()
        }
        if let cached = compositionPathCache[code.lowercased()] { return cached }
        let generation = swipeGeneration
        let matches = try await SwipeDecodingWorker.shared.canonicalMatches(for: code, keys: keys)
        try Task.checkCancellation()
        guard swipeGeneration == generation, keepsKeyboardResources,
              compositionKeys() == keys else { throw CancellationError() }
        if compositionPathCache.count >= 16 { compositionPathCache.removeAll() }
        compositionPathCache[code.lowercased()] = matches
        return matches
    }

    /// Refresh only the candidate UI after forgetting; never replace host text asynchronously.
    private func refreshForgottenSwipeCandidates(code: String) {
        guard let pending = pendingSwipeReplacement else { return }
        swipeTask?.cancel()
        swipeGeneration += 1
        let generation = swipeGeneration
        swipeTask = Task { [weak self] in
            defer {
                if let self, self.swipeGeneration == generation { self.swipeTask = nil }
            }
            do {
                let keys = self?.compositionKeys() ?? []
                let matches = try await SwipeDecodingWorker.shared.canonicalMatches(for: code, keys: keys)
                guard !Task.isCancelled, let self, self.swipeGeneration == generation,
                      self.canApplySwipe(pending.context), self.compositionKeys() == keys,
                      self.pendingSwipeReplacement?.insertedText == pending.insertedText else { return }
                if self.cachedCompositionKeys != keys {
                    self.compositionPathCache.removeAll()
                    self.cachedCompositionKeys = keys
                }
                if self.compositionPathCache.count >= 16 { self.compositionPathCache.removeAll() }
                self.compositionPathCache[code.lowercased()] = matches
                let snapshot = self.compositionCandidates(
                    for: code, precedingChinese: pending.snapshot.precedingChinese,
                    canonicalMatches: matches
                )
                _ = self.showSwipeReplacements(for: pending.insertedText, snapshot: snapshot)
            } catch {
                // The fresh learning snapshot remains usable if geometric refresh fails.
            }
        }
    }

    /// Typed input follows decoder order; swipes also offer repeated-root and nearby codes.
    private func compositionCandidates(
        for code: String, precedingChinese: String, canonicalMatches: [SwipeCodeMatch] = []
    ) -> CompositionCandidates {
        let hasCangjieCode = code.count <= 5
        let staticCangjieCandidates = hasCangjieCode
            ? decoder?.candidates(for: code, limit: .max) ?? []
            : []
        let rankedCangjieCandidates = SmartCandidateRanker.shared.rankedCandidates(
            code: code,
            candidates: staticCangjieCandidates,
            rootCandidate: hasCangjieCode
                ? decoder?.rootCandidate(for: code)
                : nil,
            limit: .max
        )
        let prefixCandidates = decoder?.visibleCandidates(
            rankedCangjieCandidates,
            limit: 10
        ) ?? []
        let matches = canonicalMatches
        let expanded = rankedCompleteSwipeCandidates(matches: matches, includingNearby: true)
        // Preserve the primary code's first character, including the committed character,
        // before alternatives such as mks → 功 and mmks → 勁.
        let cangjieCandidates = expanded.map { CangjieCandidate(text: $0.text, code: $0.code) } + prefixCandidates
        let dictionaryCandidates = offlineLexicon.chineseCandidates(
            for: code,
            limit: 10
        )
        var actions = candidateActions(
            code: code,
            dictionaryCandidates: dictionaryCandidates,
            cangjieCandidates: cangjieCandidates,
            precedingChinese: precedingChinese,
            limit: matches.isEmpty ? 10 : .max
        )
        // The input code, not a geometric neighbour's default, identifies its learned
        // preference. Only currently visible candidates with that exact code qualify.
        let learnedEligible = actions.compactMap { action -> String? in
            guard case .cangjie(let text, let candidateCode) = action,
                  candidateCode.lowercased() == code.lowercased() else { return nil }
            return text
        }
        let prediction = SmartCandidateRanker.shared.prediction(
            code: code,
            availableCandidates: learnedEligible + [code]
        )
        var learned = prediction?.candidate
        if let preferred = learned {
            if preferred == code {
                actions.removeAll { $0.text == code }
                actions.insert(.raw(code), at: 0)
            } else if let index = actions.firstIndex(where: { action in
                if case .cangjie(let text, _) = action {
                    return text == preferred
                }
                return false
            }) {
                if dictionaryCandidates.isEmpty {
                    let action = actions.remove(at: index)
                    actions.insert(action, at: 0)
                }
            } else {
                learned = nil
            }
        }
        return CompositionCandidates(
            actions: actions, learned: learned, precedingChinese: precedingChinese,
            canonicalMatches: canonicalMatches
        )
    }

    private func candidateActions(
        code: String,
        dictionaryCandidates: [String],
        cangjieCandidates: [CangjieCandidate],
        precedingChinese: String,
        limit: Int
    ) -> [CandidateAction] {
        var result: [CandidateAction] = []
        var translations: [CandidateAction] = []
        var seen: Set<String> = []

        func append(_ action: CandidateAction) {
            guard result.count < limit, seen.insert(action.text).inserted else {
                return
            }
            result.append(action)
        }

        func appendCangjie(_ candidate: CangjieCandidate) {
            guard result.count < limit, !seen.contains(candidate.text) else { return }
            append(.cangjie(candidate.text, code: candidate.code))
            let lookup = longestTranslationLookup(
                precedingChinese: precedingChinese,
                candidate: candidate.text
            )
            for translation in lookup.translations.prefix(2) {
                translations.append(
                    .translation(
                        translation,
                        replacingPrefixCharacterCount: lookup.prefix.count
                    )
                )
            }
        }

        // Exact Cangjie codes precede English translations; prefix and geometric
        // alternatives follow them. Preserve the ranker's order within each group.
        let normalizedCode = code.lowercased()
        for candidate in cangjieCandidates where candidate.code.lowercased() == normalizedCode {
            appendCangjie(candidate)
        }
        for candidate in dictionaryCandidates {
            append(.dictionary(candidate))
        }
        for candidate in cangjieCandidates where candidate.code.lowercased() != normalizedCode {
            appendCangjie(candidate)
        }
        translations.forEach { append($0) }
        return result
    }

    private func longestTranslationLookup(
        precedingChinese: String,
        candidate: String
    ) -> (prefix: String, translations: [String]) {
        let characters = Array(precedingChinese)
        for length in stride(from: characters.count, through: 0, by: -1) {
            let prefix = String(characters.suffix(length))
            let translations = offlineLexicon.englishCandidates(
                for: prefix + candidate,
                limit: 2
            )
            if !translations.isEmpty {
                return (prefix, translations)
            }
        }
        return ("", [])
    }

    private func chineseTextBeforeComposition() -> String {
        guard !buffer.isEmpty,
              let text = typingDocument.documentContextBeforeInput,
              text.hasSuffix(buffer)
        else { return "" }

        let end = text.index(text.endIndex, offsetBy: -buffer.count)
        let preceding = text[..<end]
        return trailingChineseText(in: String(preceding))
    }

    private func trailingChineseText(in text: String) -> String {
        let trailingChinese = String(
            text.reversed()
                .prefix {
                    PunctuationStrategy.isChinese(String($0))
                }
                .reversed()
        )
        return String(trailingChinese.suffix(16))
    }

    private func commitTranslation(
        _ text: String,
        replacingPrefixCharacterCount prefixCharacterCount: Int
    ) {
        let prefix = String(chineseTextBeforeComposition().suffix(prefixCharacterCount))
        let expectedSuffix = prefix + buffer
        guard !buffer.isEmpty,
              typingDocument.documentContextBeforeInput?.hasSuffix(expectedSuffix) == true
        else { return }

        for _ in expectedSuffix {
            typingDocument.deleteBackward()
        }
        typingDocument.insertText(text)
        finishCommittedText(text, forcedLanguage: .english)
    }

    private func commitAssociation(
        _ suggestion: KeyboardAssociationDictionary.Suggestion
    ) {
        if clipboardDraft == nil { associationDictionary.recordSelection(suggestion) }
        let insertedText = suggestion.language == .english
            ? suggestion.text + " "
            : suggestion.text
        typingDocument.insertText(insertedText)
        learnCommittedText(suggestion.text)

        let context = suggestion.language == .chinese
            ? associationContext + suggestion.text
            : suggestion.text
        clearActiveComposition()
        showAssociations(context: context, language: suggestion.language)
    }

    private func finishCommittedText(
        _ text: String,
        forcedLanguage: KeyboardAssociationDictionary.Language? = nil
    ) {
        let cleanText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanText.isEmpty else {
            resetCompositionState()
            refreshComposition()
            return
        }

        let language = forcedLanguage ?? associationLanguage(for: cleanText)
        let previousContext = associationContext
        let previousLanguage = associationLanguage
        learnCommittedText(cleanText)
        clearActiveComposition()

        guard let language else {
            associationContext = ""
            associationLanguage = nil
            rebuildCandidateButtons()
            return
        }
        let context = language == .chinese && previousLanguage == language
            && !previousContext.isEmpty
            ? previousContext + cleanText
            : cleanText
        showAssociations(context: context, language: language)
    }

    private func showAssociations(
        context: String,
        language: KeyboardAssociationDictionary.Language
    ) {
        let suggestions = associationDictionary.suggestions(
            for: context,
            language: language,
            limit: 10
        )
        guard !suggestions.isEmpty else {
            dismissAssociation(clearContext: true)
            compositionLabel.text = ""
            rebuildCandidateButtons()
            return
        }

        associationContext = context
        associationLanguage = language
        currentCandidateActions = suggestions.map(CandidateAction.association)
        currentCandidates = suggestions.map(\.text)
        learnedCandidate = suggestions.first(where: \.isMostRecentSelection)?.text
        isSelectingAssociation = true
        compositionLabel.text = ""
        rebuildCandidateButtons()
    }

    private func dismissAssociation(clearContext: Bool) {
        if isSelectingAssociation {
            clearActiveComposition()
        }
        if clearContext {
            associationContext = ""
            associationLanguage = nil
        }
    }

    private func clearActiveComposition() {
        cancelSwipeInput()
        isAwaitingSecondSpace = false
        buffer = ""
        currentCandidates = []
        currentCandidateActions = []
        learnedCandidate = nil
        pendingPunctuationSelection = nil
        isSelectingAssociation = false
    }

    private func associationLanguage(
        for text: String
    ) -> KeyboardAssociationDictionary.Language? {
        guard !text.isEmpty else { return nil }
        if text.allSatisfy({
            PunctuationStrategy.isChinese(String($0))
        }) {
            return .chinese
        }
        if text.allSatisfy({
            $0.isASCII && ($0.isLetter || $0 == "'" || $0.isWhitespace)
        }) {
            return .english
        }
        return nil
    }

    private func learnCommittedText(_ text: String) {
        guard clipboardDraft == nil else { return }
        guard !text.isEmpty, text.allSatisfy({
            PunctuationStrategy.isChinese(String($0))
        }) else {
            learnedChineseContext = ""
            return
        }

        for character in text {
            let continuation = String(character)
            if !learnedChineseContext.isEmpty {
                associationDictionary.recordChineseSequence(
                    context: learnedChineseContext,
                    continuation: continuation
                )
            }
            learnedChineseContext.append(character)
            if learnedChineseContext.count > 8 {
                learnedChineseContext.removeFirst(
                    learnedChineseContext.count - 8
                )
            }
        }
    }

    private var canShowClipboardCandidate: Bool {
        guard isKeyboardVisible, keepsKeyboardResources, clipboardDraft == nil, currentCandidates.isEmpty,
              buffer.isEmpty, pendingPunctuationSelection == nil, !isSelectingAssociation,
              !swipeIsDecoding, pendingSwipeContext == nil else { return false }
        return hasFullAccess
    }

    @objc private nonisolated func clipboardDidChange() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.captureClipboardHistory()
            self.refreshClipboardCandidate()
        }
    }

    private func captureClipboardHistory(logAppearance: Bool = false) {
        guard isKeyboardVisible, hasFullAccess, !clipboardImageCopyInProgress,
              clipboardCaptureTask == nil else { return }

        clipboardCaptureTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled else { return }
            let start = DispatchTime.now()
            if logAppearance { self?.recordDiagnostic("clipboard.appearance.begin") }
            guard let (documentID, changeCount) = self?.beginClipboardCapture() else {
                self?.clipboardCaptureTask = nil
                if logAppearance { self?.recordDiagnostic("clipboard.appearance.end", details: "result=skipped") }
                return
            }
            let settings = await KeyboardClipboardStorage.perform {
                guard let snapshot = try? ClipboardHistory.snapshot() else {
                    return nil as (canCapture: Bool, autoSave: Bool)?
                }
                return (snapshot.canCapture(changeCount: changeCount), snapshot.automaticallySaves)
            }
            guard !Task.isCancelled else { return }
            var status = settings == nil ? "historyUnavailable" : "completed"
            defer {
                if !Task.isCancelled {
                    self?.finishClipboardCapture(documentID: documentID, changeCount: changeCount,
                                                 appearanceStart: logAppearance ? start : nil, status: status)
                }
            }
            guard let result = self?.prepareClipboardCapture(settings: settings, documentID: documentID,
                                                             changeCount: changeCount) else { return }
            if let capture = result.capture {
                let saved = await KeyboardClipboardStorage.perform {
                    do {
                        try capture.save()
                        return true
                    } catch {
                        return false
                    }
                }
                guard !Task.isCancelled, let self else { return }
                if !saved {
                    status = "saveFailed"
                    self.clipboardCapture.retryOnNextCheck()
                    self.clipboardCaptureChangeCount = nil
                }
                guard self.matchesClipboardCapture(documentID: documentID, changeCount: changeCount) else { return }
            }
            self?.applyClipboardCapturePreview(result.preview)
        }
    }

    private func beginClipboardCapture() -> (UUID, Int)? {
        guard isKeyboardVisible, hasFullAccess, !clipboardImageCopyInProgress else { return nil }
        let changeCount = UIPasteboard.general.changeCount
        guard clipboardCaptureChangeCount != changeCount else { return nil }
        clipboardCaptureChangeCount = changeCount
        return (textDocumentProxy.documentIdentifier, changeCount)
    }

    private func prepareClipboardCapture(
        settings: (canCapture: Bool, autoSave: Bool)?, documentID: UUID, changeCount: Int
    ) -> (capture: ClipboardHistoryCapture.PendingCapture?, preview: ClipboardHistoryCapture.Preview?)? {
        guard isKeyboardVisible, hasFullAccess else { return nil }
        guard let settings else {
            clipboardCaptureChangeCount = nil
            return nil
        }
        updateClipboardCaptureTimer(automaticallySaves: settings.autoSave)
        guard matchesClipboardCapture(documentID: documentID, changeCount: changeCount) else { return nil }
        guard settings.canCapture else { return nil }
        return clipboardCapture.prepare(changeCount: changeCount) {
            self.matchesClipboardCapture(documentID: documentID, changeCount: changeCount)
        }
    }

    private func finishClipboardCapture(
        documentID: UUID, changeCount: Int, appearanceStart: DispatchTime?, status: String
    ) {
        clipboardCaptureTask = nil
        guard isKeyboardVisible, hasFullAccess else { return }
        let matches = matchesClipboardCapture(documentID: documentID, changeCount: changeCount)
        if let appearanceStart {
            let result = matches ? status : "contextChanged"
            recordDiagnostic("clipboard.appearance.end",
                             details: "elapsedMs=\(elapsedMilliseconds(since: appearanceStart)) result=\(result)")
        }
        if !matches {
            clipboardCaptureChangeCount = nil
            captureClipboardHistory()
        } else if clipboardPanel != nil {
            NotificationCenter.default.post(name: .clipboardHistoryDidCapture, object: nil)
        }
        refreshClipboardCandidate()
    }

    private func matchesClipboardCapture(documentID: UUID, changeCount: Int) -> Bool {
        isKeyboardVisible && hasFullAccess && !clipboardImageCopyInProgress
            && textDocumentProxy.documentIdentifier == documentID
            && UIPasteboard.general.changeCount == changeCount
    }

    private func updateClipboardCaptureTimer(automaticallySaves: Bool) {
        guard automaticallySaves else {
            clipboardCaptureTimer?.invalidate()
            clipboardCaptureTimer = nil
            return
        }
        guard clipboardCaptureTimer == nil else { return }
        let timer = Timer(timeInterval: 0.75, repeats: true) { [weak self] timer in
            guard self != nil else {
                timer.invalidate()
                return
            }
            Task { @MainActor [weak self] in
                self?.captureClipboardHistory()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        clipboardCaptureTimer = timer
    }

    private func applyClipboardCapturePreview(_ preview: ClipboardHistoryCapture.Preview?) {
        if let preview {
            attemptedClipboardChangeCount = preview.changeCount
            if let text = preview.text, !text.isEmpty {
                clipboardPreview = ClipboardPreview(changeCount: preview.changeCount, text: text)
            }
        }
        if preview?.text?.isEmpty == false, canShowClipboardCandidate {
            rebuildCandidateButtons()
        }
    }

    private func refreshClipboardCandidate() {
        let noticeWasCleared = clearInvalidClipboardImageNotice()
        let hadPreview = clipboardPreview != nil
        let shouldShowPaste = updateClipboardPreview()
        let shouldShowRow = canShowClipboardCandidate
        if noticeWasCleared || shouldShowRow != (clipboardHistoryButton?.isHidden == false)
            || shouldShowPaste != (clipboardCandidateControl?.superview != nil)
            || (hadPreview && clipboardPreview == nil) {
            rebuildCandidateButtons()
        }
    }

    private func updateClipboardPreview() -> Bool {
        guard canShowClipboardCandidate else { return false }
        let clipboard = UIPasteboard.general
        let changeCount = clipboard.changeCount
        if clipboardPreview?.changeCount != changeCount { clipboardPreview = nil }
        guard clipboard.hasStrings || clipboard.hasURLs else {
            clipboardPreview = nil
            return false
        }
        guard attemptedClipboardChangeCount != changeCount, clipboardPreviewTask == nil,
              clipboardCaptureTask == nil else { return true }

        // Reading the data can trigger an iOS permission alert. Do it outside the candidate rebuild.
        let documentID = textDocumentProxy.documentIdentifier
        clipboardPreviewTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled, let self else { return }
            self.clipboardPreviewTask = nil
            guard self.canShowClipboardCandidate, self.attemptedClipboardChangeCount != changeCount else { return }
            guard clipboard.changeCount == changeCount, self.textDocumentProxy.documentIdentifier == documentID else {
                self.refreshClipboardCandidate()
                return
            }
            self.attemptedClipboardChangeCount = changeCount
            let text = clipboard.hasURLs ? clipboard.url?.absoluteString : clipboard.string
            guard let text, !text.isEmpty, self.canShowClipboardCandidate,
                  self.textDocumentProxy.documentIdentifier == documentID,
                  clipboard.changeCount == changeCount else { return }
            self.clipboardPreview = ClipboardPreview(changeCount: changeCount, text: text)
            self.rebuildCandidateButtons()
        }
        return true
    }

    private func makeClipboardCandidate() -> UIControl {
        if let preview = clipboardPreview, !preview.title.isEmpty {
            let changeCount = preview.changeCount
            var configuration = UIButton.Configuration.plain()
            configuration.title = preview.title
            configuration.titleLineBreakMode = .byTruncatingTail
            let button = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in
                guard let self, self.canShowClipboardCandidate,
                      let preview = self.clipboardPreview else { return }
                let clipboard = UIPasteboard.general
                guard preview.changeCount == changeCount,
                      clipboard.changeCount == changeCount else {
                    self.refreshClipboardCandidate()
                    return
                }
                self.insertClipboardText(preview.text)
            })
            button.accessibilityHint = "貼上剪貼簿內容"
            return button
        }

        let configuration = UIPasteControl.Configuration()
        configuration.displayMode = .labelOnly
        let control = UIPasteControl(configuration: configuration)
        control.target = self
        return control
    }

    private func makeClipboardHistoryButton() -> ClipboardHistoryButton {
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: "clipboard")
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8)
        let button = ClipboardHistoryButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in
            self?.showClipboardPanel()
        })
        button.accessibilityLabel = "開啟剪貼簿紀錄"
        let width = button.widthAnchor.constraint(equalToConstant: 44)
        width.priority = .defaultHigh
        width.isActive = true
        return button
    }

    private func showClipboardPanel() {
        let start = DispatchTime.now()
        recordDiagnostic("clipboard.button.activated")
        guard canShowClipboardCandidate, clipboardPanel == nil,
              emojiPanel == nil, diagnosticOverlay == nil else {
            recordDiagnostic("clipboard.panel.openSkipped",
                             details: "eligible=\(canShowClipboardCandidate) panelOpen=\(clipboardPanel != nil) emojiOpen=\(emojiPanel != nil) diagnosticsOpen=\(diagnosticOverlay != nil)")
            return
        }
        let documentID = textDocumentProxy.documentIdentifier
        let panel = UIHostingController(rootView: ClipboardHistoryPanel(
            onSelect: { [weak self] clip in
                guard let self, self.isKeyboardVisible, self.hasFullAccess,
                      let panel = self.clipboardPanel else { throw ClipboardHistory.StoreError.unavailable }
                if clip.kind == .image {
                    try await self.copyClipboardImage(clip)
                    if self.clipboardPanel === panel {
                        self.closeClipboardPanel()
                        self.showClipboardImageNotice()
                    }
                } else if let text = clip.text {
                    guard self.textDocumentProxy.documentIdentifier == documentID
                    else { throw ClipboardHistory.StoreError.unavailable }
                    self.closeClipboardPanel()
                    self.insertClipboardText(text)
                }
            },
            onEditCategory: { [weak self] id, name in self?.editClipboard(.category(id), text: name) },
            onEditItem: { [weak self] item, categoryID in
                self?.editClipboard(.item(item, categoryID: categoryID), text: item?.text ?? "")
            },
            canImportImage: { [weak self] in
                guard let self else { return false }
                return self.isKeyboardVisible && self.hasFullAccess && self.clipboardPanel != nil
                    && self.textDocumentProxy.documentIdentifier == documentID
            },
            onHistoryChanged: { [weak self] in self?.requestClipboardSync(afterLocalChange: true) },
            onClose: { [weak self] in self?.closeClipboardPanel(initiatedByButton: true) },
            onRead: { [weak self] elapsedMs, succeeded in
                self?.recordDiagnostic("clipboard.panel.read",
                                       details: "elapsedMs=\(elapsedMs) succeeded=\(succeeded)")
            }
        ))
        clipboardPasteRequest = nil
        stopDeleteRepeat()
        hideKeyPreview()
        setCursorTrackpadAppearance(active: false)
        panel.safeAreaRegions = .container
        addChild(panel)
        let panelView = panel.view!
        panelView.translatesAutoresizingMaskIntoConstraints = false
        panelView.accessibilityViewIsModal = true
        rootStack.isHidden = true
        view.addSubview(panelView)
        NSLayoutConstraint.activate([
            panelView.topAnchor.constraint(equalTo: view.topAnchor),
            panelView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            panelView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            panelView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        panel.didMove(toParent: self)
        clipboardPanel = panel
        UIAccessibility.post(notification: .screenChanged, argument: panelView)
        recordDiagnostic("clipboard.panel.opened", details: "elapsedMs=\(elapsedMilliseconds(since: start))")
        startClipboardCloudRefresh()
    }

    private func startClipboardCloudRefresh() {
        clipboardCloudRefreshTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled else { return }
            let enabled = await KeyboardClipboardStorage.perform {
                (try? ClipboardHistory.cloudSettings().enabled) == true
            }
            guard enabled, !Task.isCancelled else { return }
            while !Task.isCancelled {
                guard self?.isKeyboardVisible == true, self?.clipboardPanel != nil else { return }
                self?.requestClipboardSync()
                do { try await Task.sleep(for: .seconds(5)) }
                catch { return }
            }
        }
    }

    private func requestClipboardSync(afterLocalChange: Bool = false) {
        guard hasFullAccess else { return }
        guard clipboardCloudSyncTask == nil else {
            if afterLocalChange { clipboardCloudSyncNeedsFollowUp = true }
            return
        }
        clipboardCloudSyncTask = Task { @MainActor [weak self] in
            defer { self?.finishClipboardSync() }
            let enabled = await KeyboardClipboardStorage.perform {
                (try? ClipboardHistory.cloudSettings().enabled) == true
            }
            guard enabled, !Task.isCancelled, self?.hasFullAccess == true else { return }
            do {
                try await ClipboardCloudSession().synchronize()
                guard !Task.isCancelled, let self, self.isKeyboardVisible, self.hasFullAccess else { return }
                if self.clipboardPanel != nil {
                    NotificationCenter.default.post(name: .clipboardHistoryDidCapture, object: nil)
                }
            } catch {
                // Keep the local clipboard usable if the keyboard cannot reach iCloud.
            }
        }
    }

    private func finishClipboardSync() {
        clipboardCloudSyncTask = nil
        guard clipboardCloudSyncNeedsFollowUp else { return }
        clipboardCloudSyncNeedsFollowUp = false
        requestClipboardSync()
    }

    private func closeClipboardPanel(restoreFocus: Bool = true, initiatedByButton: Bool = false) {
        let start = DispatchTime.now()
        if initiatedByButton { recordDiagnostic("clipboard.closeButton.activated") }
        guard let clipboardPanel else { return }
        clipboardCloudRefreshTask?.cancel()
        clipboardCloudRefreshTask = nil
        if clipboardDraft != nil { endClipboardEditing(returnToPanel: false) }
        clipboardPanel.willMove(toParent: nil)
        clipboardPanel.view.removeFromSuperview()
        clipboardPanel.removeFromParent()
        self.clipboardPanel = nil
        rootStack.isHidden = false
        if restoreFocus {
            UIAccessibility.post(notification: .screenChanged, argument: clipboardHistoryButton?.isHidden == false ? clipboardHistoryButton : nil)
            refreshClipboardCandidate()
        }
        recordDiagnostic("clipboard.panel.closed", details: "elapsedMs=\(elapsedMilliseconds(since: start))")
    }

    private func copyClipboardImage(_ clip: ClipboardHistory.Clip) async throws {
        guard !clipboardImageCopyInProgress else { throw ClipboardHistory.StoreError.unavailable }
        clipboardImageCopyInProgress = true
        defer {
            clipboardImageCopyInProgress = false
            captureClipboardHistory()
        }
        try await ClipboardHistory.copyImage(clip, to: .general)
    }

    private func showClipboardImageNotice() {
        clipboardImageNoticeChangeCount = UIPasteboard.general.changeCount
        rebuildCandidateButtons()
        UIAccessibility.post(notification: .announcement, argument: Self.clipboardImageNoticeText)
    }

    private func clearInvalidClipboardImageNotice() -> Bool {
        guard let changeCount = clipboardImageNoticeChangeCount else { return false }
        let clipboardWasReplaced = isKeyboardVisible && hasFullAccess
            && UIPasteboard.general.changeCount != changeCount
        guard !currentCandidates.isEmpty || clipboardWasReplaced else { return false }
        clipboardImageNoticeChangeCount = nil
        return true
    }

    private func editClipboard(_ target: ClipboardDraft.Target, text: String) {
        guard let clipboardPanel, clipboardDraft == nil, isKeyboardVisible, hasFullAccess else { return }
        resetCompositionState()
        let draft = ClipboardDraft(target: target, hostDocumentID: textDocumentProxy.documentIdentifier, text: text)
        let isItem: Bool
        switch target {
        case .category: isItem = false
        case .item: isItem = true
        }
        let fieldName = isItem ? "文字" : "分類名稱"
        let label = UILabel()
        label.font = .systemFont(ofSize: 15)
        label.numberOfLines = isItem ? 2 : 1
        label.lineBreakMode = .byTruncatingHead
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.accessibilityLabel = fieldName
        let save = makeClipboardDraftButton(symbol: "checkmark", label: "儲存") { [weak self] in
            self?.saveClipboardDraft()
        }
        let cancel = makeClipboardDraftButton(symbol: "xmark", label: "取消") { [weak self] in
            self?.endClipboardEditing(returnToPanel: true)
        }
        draft.onChange = { [weak draft, weak label, weak save] text in
            label?.text = text.isEmpty ? "輸入\(fieldName)" : (isItem ? draft?.itemPreview : text)
            label?.textColor = text.isEmpty ? .secondaryLabel : .label
            label?.accessibilityValue = text
            save?.isEnabled = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        draft.onChange?(text)

        let bar = UIStackView(arrangedSubviews: [cancel, label, save])
        bar.spacing = 6
        rootStack.insertArrangedSubview(bar, at: 0)
        clipboardDraft = draft
        bar.heightAnchor.constraint(equalToConstant: clipboardDraftBarHeight).isActive = true
        clipboardDraftBar = bar
        clipboardDraftLabel = label
        clipboardPanel.view.isHidden = true
        rootStack.isHidden = false
        keyboardHeightConstraint?.constant = keyboardHeight
        refreshComposition()
        UIAccessibility.post(notification: .screenChanged, argument: label)
    }

    private func makeClipboardDraftButton(symbol: String, label: String, action: @escaping () -> Void) -> UIButton {
        var configuration = UIButton.Configuration.tinted()
        configuration.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold))
        configuration.contentInsets = .zero
        let button = UIButton(configuration: configuration, primaryAction: UIAction { _ in action() })
        button.accessibilityLabel = label
        button.widthAnchor.constraint(equalToConstant: 38).isActive = true
        return button
    }

    private func saveClipboardDraft() {
        guard let draft = clipboardDraft, hasFullAccess,
              draft.hostDocumentID == textDocumentProxy.documentIdentifier,
              !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        do {
            switch draft.target {
            case .category(let id):
                try ClipboardHistory.saveCategory(id: id, name: draft.text)
            case .item(let item, let categoryID):
                try ClipboardHistory.saveItem(.text(draft.text), replacing: item, in: categoryID)
            }
            endClipboardEditing(returnToPanel: true)
            NotificationCenter.default.post(name: .clipboardHistoryDidCapture, object: nil)
            requestClipboardSync(afterLocalChange: true)
        } catch {
            let message: String
            switch error {
            case ClipboardHistory.StoreError.duplicateCategoryName: message = "已有同名分類"
            case ClipboardHistory.StoreError.duplicateClip: message = "這項內容已儲存"
            case ClipboardHistory.StoreError.clipChanged: message = "項目或分類已變更，請返回清單再試"
            default: message = "無法儲存變更"
            }
            clipboardDraftLabel?.text = message
            clipboardDraftLabel?.textColor = .systemRed
            UIAccessibility.post(notification: .announcement, argument: message)
        }
    }

    private func closeClipboardIfHostChanged() {
        if let draft = clipboardDraft, draft.hostDocumentID != textDocumentProxy.documentIdentifier {
            closeClipboardPanel()
        }
    }

    private func endClipboardEditing(returnToPanel: Bool) {
        guard let bar = clipboardDraftBar else { return }
        // End pending edits before restoring the host as the typing destination.
        stopDeleteRepeat()
        setCursorTrackpadAppearance(active: false)
        hideKeyPreview()
        resetCompositionState()
        clipboardDraft = nil
        rootStack.removeArrangedSubview(bar)
        bar.removeFromSuperview()
        clipboardDraftBar = nil
        clipboardDraftLabel = nil
        keyboardHeightConstraint?.constant = keyboardHeight
        refreshComposition()
        if returnToPanel, let clipboardPanel {
            rootStack.isHidden = true
            clipboardPanel.view.isHidden = false
            UIAccessibility.post(notification: .screenChanged, argument: clipboardPanel.view)
        }
    }

    private func insertClipboardText(_ text: String) {
        clipboardPasteRequest = nil
        resetCompositionState()
        textDocumentProxy.insertText(text)
        refreshComposition()
    }

    override func paste(itemProviders: [NSItemProvider]) {
        guard let control = clipboardCandidateControl as? UIPasteControl,
              control.superview != nil, clipboardPanel == nil, canShowClipboardCandidate,
              let provider = itemProviders.first(where: {
                  $0.canLoadObject(ofClass: NSURL.self) || $0.canLoadObject(ofClass: NSString.self)
              }) else { return }

        let request = UUID()
        clipboardPasteRequest = request
        let documentID = textDocumentProxy.documentIdentifier
        let changeCount = UIPasteboard.general.changeCount
        let kind: ClipboardHistory.Clip.Kind = provider.canLoadObject(ofClass: NSURL.self) ? .url : .text
        let finishPaste: @MainActor @Sendable (String?) -> Void = { [weak self] text in
            guard let self, self.clipboardPasteRequest == request else { return }
            self.clipboardPasteRequest = nil
            guard let text, !text.isEmpty, self.canShowClipboardCandidate,
                  self.textDocumentProxy.documentIdentifier == documentID else { return }
            let clipboard = UIPasteboard.general
            if clipboard.changeCount == changeCount, !clipboard.hasImages,
               ClipboardHistory.shouldCapture(clipboard.types) {
                _ = try? ClipboardHistory.capture(changeCount: changeCount, kind: kind, text: text)
            }
            self.insertClipboardText(text)
        }
        let insert: @Sendable (String?) -> Void = { text in
            Task { @MainActor in finishPaste(text) }
        }

        if kind == .url {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in insert(url?.absoluteString) }
        } else {
            _ = provider.loadObject(ofClass: String.self) { text, _ in insert(text) }
        }
    }

    private func rebuildCandidateButtons() {
        guard keepsKeyboardResources else { return }
        _ = clearInvalidClipboardImageNotice()
        let canShowClipboard = canShowClipboardCandidate
        let showsPaste = canShowClipboard && updateClipboardPreview()
        let showsHistory = canShowClipboard
        if clipboardHistoryButton?.isHidden == showsHistory {
            clipboardHistoryButton?.isHidden = !showsHistory
        }
        if !canShowClipboard { clipboardPasteRequest = nil }
        clipboardCandidateControl = nil
        candidateStackView.arrangedSubviews.forEach { arrangedView in
            candidateStackView.removeArrangedSubview(arrangedView)
            arrangedView.removeFromSuperview()
        }

        guard !currentCandidates.isEmpty else {
            if showsHistory && (showsPaste || clipboardImageNoticeChangeCount != nil) {
                let row = UIStackView()
                if showsPaste {
                    let control = makeClipboardCandidate()
                    clipboardCandidateControl = control
                    control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                    row.addArrangedSubview(control)
                } else if clipboardImageNoticeChangeCount != nil {
                    let notice = UILabel()
                    notice.text = Self.clipboardImageNoticeText
                    notice.font = .systemFont(ofSize: 13)
                    notice.textColor = .systemBlue
                    notice.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                    notice.adjustsFontSizeToFitWidth = true
                    notice.minimumScaleFactor = 0.8
                    row.addArrangedSubview(notice)
                }
                candidateStackView.addArrangedSubview(row)
                row.widthAnchor.constraint(
                    lessThanOrEqualTo: candidateScrollView.frameLayoutGuide.widthAnchor
                ).isActive = true
                candidateScrollView.setContentOffset(.zero, animated: false)
                return
            }
            let placeholder = UILabel()
            if swipeIsDecoding {
                placeholder.text = "滑動辨識中…"
            } else if let raw = pendingRawSwipe {
                placeholder.text = raw.insertedText.isEmpty
                    ? "未辨識字詞 · Shift＋Space 輸出滑過字母"
                    : "Shift＋Space 輸出滑過字母"
            } else if swipeContext != nil {
                let isDrawing = swipeGesture.state == .began || swipeGesture.state == .changed
                placeholder.text = isDrawing ? "滑動選字 · 倉頡／英文" : "沒有滑動候選，請重新滑動"
            } else {
                placeholder.text = buffer.isEmpty ? "倉頡／字典候選 · 可滑動輸入" : "沒有候選"
            }
            placeholder.textColor = .secondaryLabel
            placeholder.font = .systemFont(ofSize: 16)
            candidateStackView.addArrangedSubview(placeholder)
            return
        }

        for (index, candidate) in currentCandidates.enumerated() {
            var configuration = UIButton.Configuration.plain()
            if let pendingPunctuationSelection {
                configuration.title = PunctuationStrategy.displayTitle(
                    for: candidate,
                    punctuation: pendingPunctuationSelection.definition
                )
            } else {
                configuration.title = candidate
            }
            let isTranslation = currentCandidateActions.indices.contains(index) && {
                if case .translation = currentCandidateActions[index] {
                    return true
                }
                return false
            }()
            configuration.baseForegroundColor = pendingPunctuationSelection == nil
                && candidate == learnedCandidate
                ? .systemBlue
                : isTranslation ? .secondaryLabel : .label
            configuration.contentInsets = NSDirectionalEdgeInsets(
                top: 5,
                leading: 6,
                bottom: 5,
                trailing: 6
            )
            configuration.background.backgroundColor = characterKeyColor
            configuration.background.cornerRadius = 5
            configuration.titleTextAttributesTransformer =
                UIConfigurationTextAttributesTransformer { attributes in
                    var attributes = attributes
                    attributes.font = .systemFont(ofSize: 18)
                    return attributes
                }

            let button = UIButton(configuration: configuration)
            button.titleLabel?.numberOfLines = 1
            // Preserve each title's intrinsic width inside the horizontally scrolling row.
            button.setContentHuggingPriority(.required, for: .horizontal)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            button.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
            button.addAction(
                UIAction { [weak self] _ in self?.selectCandidate(candidate) },
                for: .touchUpInside
            )
            candidateStackView.addArrangedSubview(button)
        }
        candidateScrollView.setContentOffset(.zero, animated: false)
    }

    private func updateAppearance() {
        view.overrideUserInterfaceStyle = .unspecified
        view.backgroundColor = .clear
        refreshButtonAppearance(in: rootStack)
    }

    private func refreshButtonAppearance(in view: UIView) {
        if let button = view as? UIButton {
            button.setNeedsUpdateConfiguration()
        }
        view.subviews.forEach { self.refreshButtonAppearance(in: $0) }
    }

    private func updateReturnKeyTitle() {
        guard var configuration = returnButton?.configuration else { return }
        configuration.title = nil
        configuration.image = UIImage(systemName: "arrow.turn.down.left")
        configuration.preferredSymbolConfigurationForImage =
            controlKeySymbolConfiguration(for: .control)
        returnButton?.accessibilityLabel = "Return"
        returnButton?.configuration = configuration
    }

    private var shiftSymbolName: String {
        switch shiftState {
        case .lowercased:
            "shift"
        case .uppercased:
            "shift.fill"
        case .capsLocked:
            "capslock.fill"
        }
    }

    private func controlKeyCornerRadius(for role: KeyRole) -> CGFloat {
        layoutMode == .wideIPad && role == .control ? 9 : 5
    }

    private func controlKeyFontSize(_ fontSize: CGFloat, for role: KeyRole) -> CGFloat {
        layoutMode == .wideIPad && role == .control ? max(fontSize, 22) : fontSize
    }

    private func controlKeySymbolConfiguration(for role: KeyRole) -> UIImage.SymbolConfiguration {
        UIImage.SymbolConfiguration(
            pointSize: layoutMode == .wideIPad && role == .control ? 22 : 18,
            weight: .regular
        )
    }

    private var keyboardBackgroundColor: UIColor {
        UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.08, green: 0.08, blue: 0.09, alpha: 1)
                : UIColor(red: 0.82, green: 0.83, blue: 0.86, alpha: 1)
        }
    }

    private var cursorTrackpadKeyColor: UIColor {
        UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.18, green: 0.18, blue: 0.19, alpha: 1)
                : UIColor(red: 0.94, green: 0.94, blue: 0.95, alpha: 1)
        }
    }

    private var characterKeyColor: UIColor {
        UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.23, green: 0.23, blue: 0.24, alpha: 1)
                : .white
        }
    }

    private var controlKeyColor: UIColor {
        UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.23, green: 0.23, blue: 0.24, alpha: 1)
                : UIColor(red: 0.67, green: 0.69, blue: 0.72, alpha: 1)
        }
    }

    private func keyColor(for role: KeyRole) -> UIColor {
        switch role {
        case .character:
            characterKeyColor
        case .control:
            controlKeyColor
        }
    }

    private func cangjieRoots(for code: String) -> String {
        let roots: [Character: Character] = [
            "a": "日", "b": "月", "c": "金", "d": "木",
            "e": "水", "f": "火", "g": "土", "h": "竹",
            "i": "戈", "j": "十", "k": "大", "l": "中",
            "m": "一", "n": "弓", "o": "人", "p": "心",
            "q": "手", "r": "口", "s": "尸", "t": "廿",
            "u": "山", "v": "女", "w": "田", "x": "難",
            "y": "卜", "z": "重",
        ]
        return String(code.lowercased().compactMap { roots[$0] })
    }
}
