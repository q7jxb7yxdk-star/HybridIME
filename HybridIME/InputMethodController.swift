import AppKit
import InputMethodKit
import OSLog

@objc(HybridIMEInputController)
@MainActor
final class InputMethodController: IMKInputController {
    private struct PendingPunctuationReplacement {
        let text: String
        let range: NSRange
    }

    private struct DirectComposition {
        let range: NSRange
    }

    private struct PendingBrowserInput {
        let id = UUID()
        let text: String
        let clientID: ObjectIdentifier
        let applicationPID: pid_t
        let isPunctuation: Bool
    }

    private enum CandidateAction {
        case cangjie(String, code: String)
        case commit(String)
        case rawCommit(String)
        case dictionaryCommit(String)
        case translate(String, replacingPrefixUTF16Length: Int)
        case associate(AssociationDictionary.Suggestion)

        var text: String {
            switch self {
            case .cangjie(let text, _),
                 .commit(let text),
                 .rawCommit(let text),
                 .dictionaryCommit(let text),
                 .translate(let text, _):
                text
            case .associate(let suggestion):
                suggestion.text
            }
        }

        var isTranslation: Bool {
            if case .translate = self {
                return true
            }
            return false
        }
    }

    private var buffer = ""
    private var directComposition: DirectComposition?
    private var pendingBrowserInput: PendingBrowserInput?
    private var currentCandidates: [String] = []
    private var currentCandidateActions: [CandidateAction] = []
    private var smartPredictionIndex: Int?
    private var isSelectingPunctuation = false
    private var pendingPunctuationReplacement: PendingPunctuationReplacement?
    private var isSelectingAssociation = false
    private var associationContext = ""
    private var associationLanguage: AssociationDictionary.Language?
    private var lastCommittedCharacter: Character?
    private var nextPunctuationUsesFullWidth: Bool?
    private var lastPassthroughPunctuationUsesFullWidth: Bool?
    private var learnedChineseContext = ""
    private var suppressAssociationsUntilNextInput = false
    private var hasRegisteredLifecycleObservers = false
    private static let inputSourceLogger = Logger(
        subsystem: "com.sunny.inputmethod.hybridime",
        category: "InputSourceDiagnostic"
    )
    private static let cangjieLogger = Logger(
        subsystem: "com.sunny.inputmethod.hybridime",
        category: "CangjieDiagnostic"
    )
    private static var detailedDiagnosticsEnabled = false
    // Temporary diagnostics for the Obsidian delete-and-retype issue.
    private static let obsidianLogger = Logger(
        subsystem: "com.sunny.inputmethod.hybridime",
        category: "ObsidianDiagnostic"
    )
    private var diagnosticEventSequence = 0

    override func menu() -> NSMenu! {
        let menu = NSMenu()
        let item = menu.addItem(
            withTitle: "詳細倉頡診斷（記錄字根及候選）",
            action: #selector(toggleDetailedDiagnostics(_:)),
            keyEquivalent: ""
        )
        item.state = Self.detailedDiagnosticsEnabled ? .on : .off
        return menu
    }

    @objc private func toggleDetailedDiagnostics(_ sender: Any?) {
        Self.detailedDiagnosticsEnabled.toggle()
        Self.cangjieLogger.notice("detailed enabled=\(Self.detailedDiagnosticsEnabled)")
    }

    private func traceCangjie(_ message: @autoclosure () -> String) {
        guard Self.detailedDiagnosticsEnabled else { return }
        let appID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "unknown"
        let controller = String(describing: ObjectIdentifier(self))
        let detail = message()
        Self.cangjieLogger.notice(
            "app=\(appID, privacy: .public) controller=\(controller, privacy: .public) event=\(self.diagnosticEventSequence) \(detail, privacy: .public)"
        )
    }

    private func traceInputClient(_ stage: String) {
        let appID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "unknown"
        let controller = String(describing: ObjectIdentifier(self))
        Self.inputSourceLogger.notice(
            "client \(stage, privacy: .public) app=\(appID, privacy: .public) controller=\(controller, privacy: .public)"
        )
    }

    private func traceObsidian(_ stage: String, client sender: Any? = nil) {
        guard Self.detailedDiagnosticsEnabled,
              NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "md.obsidian"
        else { return }
        let inputClient = sender as? IMKTextInput
        let selection = inputClient.map { NSStringFromRange($0.selectedRange()) } ?? "unavailable"
        let range = directComposition.map { NSStringFromRange($0.range) } ?? "none"
        let message = "controller=\(ObjectIdentifier(self)) event=\(diagnosticEventSequence) \(stage) selection=\(selection) composition=\(range) bufferUTF16=\(buffer.utf16.count)"
        // Log ranges, lengths, and match results only; never log document text.
        Self.obsidianLogger.notice("\(message, privacy: .public)")
    }

    deinit {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    override func recognizedEvents(_ sender: Any!) -> Int {
        Int(NSEvent.EventTypeMask([
            .keyDown,
            .flagsChanged,
            .leftMouseDown,
            .leftMouseUp,
            .leftMouseDragged,
            .mouseCancelled,
        ]).rawValue)
    }

    override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        guard let event else {
            resetState()
            return false
        }

        registerLifecycleObserversIfNeeded()
        diagnosticEventSequence += 1
        traceObsidian(
            "event.begin type=\(event.type.rawValue) modifiers=\(event.modifierFlags.rawValue)",
            client: sender
        )
        defer { traceObsidian("event.end", client: sender) }

        let diagnosticRoot: String?
        if Self.detailedDiagnosticsEnabled,
           event.type == .keyDown,
           event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           let characters = event.characters,
           characters.utf8.count == 1,
           let ascii = characters.utf8.first,
           (65...90).contains(ascii) || (97...122).contains(ascii)
        {
            diagnosticRoot = characters
            traceCangjie("key received=\(characters) before=\(buffer.debugDescription)")
        } else {
            diagnosticRoot = nil
        }
        defer {
            if let diagnosticRoot {
                traceCangjie("key finished=\(diagnosticRoot) after=\(buffer.debugDescription)")
            }
        }

        let clipboard = MacClipboardWindowController.shared
        defer { clipboard.track(controller: self, sender: sender) }

        if event.type == .leftMouseDown {
            clipboard.textClientDidClick(controller: self)
        }
        if event.type == .keyDown {
            adoptPendingBrowserInput(from: sender)
            // Never adopt an older key after a subsequent edit or navigation.
            if let pendingBrowserInput, !pendingBrowserInput.isPunctuation {
                traceCangjie("browser adoption discarded: insertion was not verified before the next key")
            }
            pendingBrowserInput = nil
            if clipboard.handleKey(event, controller: self) { return true }
        }

        if event.type == .flagsChanged {
            if shouldReleaseCompositionForModifierChange(event) {
                releaseCompositionForSystemTakeover()
            }
            return false
        }

        guard event.type == .keyDown else {
            if hasActiveComposition {
                releaseCompositionForSystemTakeover()
            }
            return false
        }

        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if !modifiers.intersection([.command, .control, .option]).isEmpty {
            learnedChineseContext = ""
            if hasActiveComposition {
                releaseCompositionForSystemTakeover()
            }
            return false
        }

        if isSpaceEvent(event) {
            return handleSpace(
                event: event,
                client: sender
            )
        }

        if isShiftModified(event),
           let index = candidateIndex(for: event),
           forgetLearnedCandidate(at: index, client: sender)
        {
            return true
        }

        switch event.keyCode {
        case 36, 76:
            if isSelectingPunctuation {
                dismissPunctuationSelection()
                return false
            }
            if !buffer.isEmpty {
                commitWithoutAssociations(buffer, to: sender)
            } else if isSelectingAssociation {
                dismissAssociation(clearContext: true)
            }
            return false
        case 51:
            if isSelectingPunctuation {
                dismissPunctuationSelection()
                return false
            }
            if isSelectingAssociation {
                dismissAssociation(clearContext: true)
                return false
            }
            guard !buffer.isEmpty else { return false }
            return deleteLastDirectCharacter(from: sender)
        case 53:
            if isSelectingAssociation {
                dismissAssociation(clearContext: true)
                return true
            }
            guard !buffer.isEmpty || CandidateWindowController.shared.isVisible else {
                return false
            }
            if shouldCommitEnglishOnEscape {
                commitWithoutAssociations(
                    buffer,
                    to: sender,
                    suppressingFollowingAssociations: true
                )
                return true
            }
            cancelCompositionPreservingFocus()
            return true
        default:
            break
        }

        if shouldReleaseCompositionForSystemKey(event) {
            releaseCompositionForSystemTakeover()
            return false
        }

        if
            let index = candidateIndex(for: event),
            currentCandidateActions.indices.contains(index),
            !isNewPunctuationInput(event),
            !isInvalidPunctuationCandidateIndex(index),
            !buffer.isEmpty || isSelectingPunctuation || isSelectingAssociation
        {
            commitCandidate(at: index, to: sender)
            return true
        }
        if
            let index = candidateIndex(for: event),
            !isSelectingPunctuation,
            !currentCandidateActions.indices.contains(index),
            !buffer.isEmpty || isSelectingAssociation
        {
            if !buffer.isEmpty {
                commitWithoutAssociations(buffer, to: sender)
            } else {
                dismissAssociation(clearContext: true)
            }
            return false
        }

        if
            let character = event.characters?.first,
            let punctuation = punctuationPair(for: character)
        {
            if buffer.isEmpty {
                if !isSelectingPunctuation,
                   !isSelectingAssociation,
                   beginBrowserInputIfNeeded(
                       String(character),
                       isPunctuation: true,
                       client: sender
                   )
                {
                    learnedChineseContext = ""
                    return false
                }
                guard
                    let textClient = sender as? IMKTextInput,
                    textClient.selectedRange().location != NSNotFound
                else {
                    return false
                }
            }
            let forceFullWidth: Bool? = buffer.isEmpty ? nil : false
            learnedChineseContext = ""
            dismissAssociation(clearContext: true)
            if !buffer.isEmpty {
                commitBeforePunctuation(to: sender)
            }
            beginPunctuationSelection(
                punctuation,
                forceFullWidth: forceFullWidth,
                client: sender as? IMKTextInput
            )
            return true
        }

        if isSelectingPunctuation {
            suppressAssociationsUntilNextInput = false
            dismissPunctuationSelection()
        }

        suppressAssociationsUntilNextInput = false
        guard
            let characters = event.characters,
            characters.count == 1,
            characters.unicodeScalars.allSatisfy({
                CharacterSet.letters.contains($0) && $0.isASCII
            })
        else {
            dismissAssociation(clearContext: true)
            if buffer.isEmpty {
                lastPassthroughPunctuationUsesFullWidth =
                    punctuationUsesFullWidthForPassthroughInput(event)
            }
            if !buffer.isEmpty {
                commitDefault(to: sender)
            }
            return false
        }

        dismissAssociation(clearContext: false)
        isSelectingPunctuation = false
        lastPassthroughPunctuationUsesFullWidth = nil
        if beginBrowserInputIfNeeded(characters, client: sender) {
            traceCangjie("key passed to browser root=\(characters)")
            return false
        }
        guard insertDirectCharacter(characters, into: sender) else {
            traceCangjie("key insertion unavailable root=\(characters)")
            return false
        }
        buffer.append(characters)
        refreshComposition(client: sender)
        return true
    }

    private func beginBrowserInputIfNeeded(
        _ text: String,
        isPunctuation: Bool = false,
        client sender: Any?
    ) -> Bool {
        guard buffer.isEmpty else {
            return false
        }
        guard let inputClient = sender as? IMKTextInput,
              let application = NSWorkspace.shared.frontmostApplication,
              let identifier = application.bundleIdentifier,
              [
                  "com.apple.Safari", "com.apple.SafariTechnologyPreview",
                  "com.google.Chrome", "com.google.Chrome.beta",
                  "com.google.Chrome.dev", "com.google.Chrome.canary",
                  "com.microsoft.edgemac", "org.mozilla.firefox",
                  "com.brave.Browser", "company.thebrowser.Browser",
              ].contains(identifier)
        else {
            return false
        }

        let selection = inputClient.selectedRange()
        // Safari's inactive Sheets editor can report (0, 1).
        // Its native key handler must receive the first character to enter editing.
        let needsSafariSelectionPassthrough =
            (identifier == "com.apple.Safari" ||
                identifier == "com.apple.SafariTechnologyPreview") &&
            selection == NSRange(location: 0, length: 1)
        guard needsSafariSelectionPassthrough ||
                selection == NSRange(location: 0, length: 0) ||
                selection.location == NSNotFound
        else {
            return false
        }
        if !needsSafariSelectionPassthrough {
            // A browser's inactive grid editor and an empty text field can both
            // report (0, 0). Keep the existing empty-text check for this path.
            let initialText = inputClient.attributedSubstring(
                from: NSRange(location: 0, length: 1)
            )?.string
            guard initialText == nil || initialText == "" else {
                return false
            }
        }

        let pending = PendingBrowserInput(
            text: text,
            clientID: ObjectIdentifier(inputClient as AnyObject),
            applicationPID: application.processIdentifier,
            isPunctuation: isPunctuation
        )
        pendingBrowserInput = pending
        // The browser processes the unhandled key asynchronously. A later key
        // also attempts adoption if the browser has not replied by this time.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, self.pendingBrowserInput?.id == pending.id else {
                return
            }
            self.adoptPendingBrowserInput(from: self.client())
        }
        return true
    }

    private func adoptPendingBrowserInput(from sender: Any?) {
        guard let pending = pendingBrowserInput else { return }
        guard let inputClient = sender as? IMKTextInput,
              ObjectIdentifier(inputClient as AnyObject) == pending.clientID,
              let application = NSWorkspace.shared.frontmostApplication,
              application.processIdentifier == pending.applicationPID
        else {
            if !pending.isPunctuation {
                traceCangjie("browser adoption cancelled: input client or app changed")
            }
            pendingBrowserInput = nil
            return
        }
        let range = NSRange(location: 0, length: pending.text.utf16.count)
        let selection = inputClient.selectedRange()
        // Safari can select a URL autocomplete suffix after the first letter.
        // Adopt the verified prefix using the same selection boundary as an
        // ongoing direct composition, so the next letter replaces that suffix.
        let allowsAutocompleteSelection = !pending.isPunctuation &&
            (application.bundleIdentifier == "com.apple.Safari" ||
                application.bundleIdentifier == "com.apple.SafariTechnologyPreview")
        guard selection.location == NSMaxRange(range),
              selection.length == 0 || allowsAutocompleteSelection
        else {
            return
        }
        guard inputClient.attributedSubstring(from: range)?.string == pending.text
        else {
            return
        }

        pendingBrowserInput = nil
        if pending.isPunctuation {
            guard let character = pending.text.first,
                  let punctuation = punctuationPair(for: character)
            else {
                return
            }
            beginPunctuationSelection(
                punctuation,
                client: inputClient,
                existingInsertion: PendingPunctuationReplacement(
                    text: pending.text,
                    range: range
                )
            )
            return
        }
        buffer = pending.text
        traceCangjie("browser adopted root=\(pending.text)")
        directComposition = DirectComposition(range: range)
        refreshComposition(client: sender)
    }

    private func insertDirectCharacter(
        _ text: String,
        into sender: Any?
    ) -> Bool {
        traceObsidian("insert.begin textUTF16=\(text.utf16.count)", client: sender)
        guard let inputClient = sender as? IMKTextInput else {
            traceObsidian("insert.skip missingClient", client: sender)
            return false
        }

        if !buffer.isEmpty, !directCompositionMatches(in: inputClient) {
            resetState(reason: "host composition no longer matches")
        }

        let selection = inputClient.selectedRange()
        guard selection.location != NSNotFound else {
            traceObsidian("insert.skip selectionNotFound", client: sender)
            return false
        }

        inputClient.insertText(
            text,
            replacementRange: NSRange(location: NSNotFound, length: NSNotFound)
        )
        traceObsidian("insert.afterHostInsertion", client: sender)
        let insertedLength = text.utf16.count
        if let directComposition {
            self.directComposition = DirectComposition(
                range: NSRange(
                    location: directComposition.range.location,
                    length: directComposition.range.length + insertedLength
                )
            )
        } else {
            directComposition = DirectComposition(
                range: NSRange(
                    location: selection.location,
                    length: insertedLength
                )
            )
        }
        return true
    }

    private func deleteLastDirectCharacter(from sender: Any?) -> Bool {
        traceObsidian("delete.begin", client: sender)
        guard
            let inputClient = sender as? IMKTextInput,
            let directComposition,
            directCompositionMatches(in: inputClient),
            let lastCharacter = buffer.last
        else {
            resetState()
            return false
        }

        let removedLength = String(lastCharacter).utf16.count
        let deletionRange = NSRange(
            location: NSMaxRange(directComposition.range) - removedLength,
            length: removedLength + inputClient.selectedRange().length
        )
        traceObsidian("delete.beforeHostDeletion range=\(NSStringFromRange(deletionRange))", client: sender)
        inputClient.insertText("", replacementRange: deletionRange)
        traceObsidian("delete.afterHostDeletion", client: sender)
        buffer.removeLast()

        if buffer.isEmpty {
            resetState()
        } else {
            self.directComposition = DirectComposition(
                range: NSRange(
                    location: directComposition.range.location,
                    length: directComposition.range.length - removedLength
                )
            )
            refreshComposition(client: sender)
        }
        return true
    }

    private func isSpaceEvent(_ event: NSEvent) -> Bool {
        event.keyCode == 49 ||
            event.characters == " " ||
            event.characters == "\u{00A0}" ||
            event.charactersIgnoringModifiers == " " ||
            event.charactersIgnoringModifiers == "\u{00A0}"
    }

    private func handleSpace(
        event: NSEvent,
        client sender: Any?
    ) -> Bool {
        let isShiftSpace =
            event.modifierFlags.contains(.shift) ||
            event.cgEvent?.flags.contains(.maskShift) == true ||
            event.characters == "\u{00A0}" ||
            event.charactersIgnoringModifiers == "\u{00A0}"
        if !isShiftSpace {
            suppressAssociationsUntilNextInput = false
        }
        if isSelectingAssociation {
            if smartPredictionIndex == 0 {
                commitCandidate(at: 0, to: sender)
                return true
            }
            dismissAssociation(clearContext: true)
            return false
        }
        if isSelectingPunctuation {
            dismissPunctuationSelection()
            return false
        }
        guard !buffer.isEmpty else { return false }
        if
            !isShiftSpace,
            shouldCommitSmartPredictionOnSpace
        {
            commitCandidate(at: 0, to: sender)
        } else if isShiftSpace {
            recordRawSmartSelection()
            commitWithoutAssociations(
                buffer,
                to: sender,
                suppressingFollowingAssociations: true
            )
        } else {
            commitEnglish(
                to: sender,
                appendingSpace: true
            )
        }
        return true
    }

    private var shouldCommitSmartPredictionOnSpace: Bool {
        guard smartPredictionIndex == 0 else { return false }
        guard currentCandidateActions.indices.contains(0) else { return false }
        switch currentCandidateActions[0] {
        case .cangjie(let text, _), .commit(let text):
            return text.allSatisfy(isChinese)
        default:
            return false
        }
    }

    private var shouldCommitEnglishOnEscape: Bool {
        guard !isSelectingPunctuation else { return false }
        guard !buffer.isEmpty else { return false }
        return !currentCandidateActions.contains { action in
            if case .cangjie(let text, _) = action {
                return text.allSatisfy(isChinese)
            }
            return false
        }
    }

    override func candidates(_ sender: Any!) -> [Any]! {
        currentCandidates
    }

    override func candidateSelected(_ candidateString: NSAttributedString!) {
        guard let candidateString else { return }
        if let index = currentCandidates.firstIndex(of: candidateString.string) {
            commitCandidate(at: index, to: client())
        } else {
            commit(candidateString.string, to: client())
        }
    }

    override func commitComposition(_ sender: Any!) {
        commitDefault(to: sender, showingAssociations: false)
    }

    override func activateServer(_ sender: Any!) {
        super.activateServer(sender)
        traceInputClient("activated")
        MacClipboardWindowController.shared.track(controller: self, sender: sender)
    }

    override func deactivateServer(_ sender: Any!) {
        traceInputClient("deactivated")
        MacClipboardWindowController.shared.stopTracking(controller: self)
        resetState()
        super.deactivateServer(sender)
    }

    func insertClipboardHistoryText(_ text: String, into client: IMKTextInput) {
        commitDefault(to: client, showingAssociations: false)
        client.insertText(text, replacementRange: NSRange(location: NSNotFound, length: NSNotFound))
        lastCommittedCharacter = text.last
        setNextPunctuationContext(from: text)
    }

    override func composedString(_ sender: Any!) -> Any! {
        buffer as NSString
    }

    override func originalString(_ sender: Any!) -> NSAttributedString! {
        NSAttributedString(string: buffer)
    }

    private func refreshComposition(client sender: Any?) {
        isSelectingAssociation = false
        isSelectingPunctuation = false
        pendingPunctuationReplacement = nil
        let dictionaryCandidates = bilingualDictionary?.chineseCandidates(
            for: buffer,
            limit: 10
        ) ?? []
        let hasCangjieCode = buffer.count <= 5
        let staticCangjieCandidates = hasCangjieCode
            ? cangjieDecoder?.candidates(
                for: buffer.lowercased(),
                limit: .max
            ) ?? []
            : []
        let rankedCangjieCandidates = smartCandidateRanker.rankedCandidates(
            code: buffer,
            candidates: staticCangjieCandidates,
            rootCandidate: hasCangjieCode
                ? cangjieDecoder?.rootCandidate(for: buffer)
                : nil,
            limit: .max
        )
        let cangjieCandidates = cangjieDecoder?.visibleCandidates(
            rankedCangjieCandidates,
            limit: 10
        ) ?? []
        currentCandidateActions = candidateActions(
            dictionaryCandidates: dictionaryCandidates,
            cangjieCandidates: cangjieCandidates,
            client: sender as? IMKTextInput,
            limit: 10
        )
        currentCandidates = currentCandidateActions.map(\.text)
        let prediction = smartCandidateRanker.prediction(
            code: buffer,
            availableCandidates: cangjieCandidates.first.map { [$0.text] } ?? [buffer]
        )
        applySmartPrediction(prediction)
        if hasCangjieCode, !buffer.isEmpty {
            traceCangjie(
                "decode code=\(buffer.lowercased()) firstMatch=\(staticCangjieCandidates.first?.text ?? "-") firstVisibleCangjie=\(cangjieCandidates.first?.text ?? "-") firstShown=\(currentCandidates.first ?? "-")"
            )
        }

        if buffer.isEmpty {
            CandidateWindowController.shared.hide()
        } else {
            CandidateWindowController.shared.show(
                code: buffer,
                candidates: currentCandidates,
                translationIndices: Set(
                    currentCandidateActions.indices.filter {
                        currentCandidateActions[$0].isTranslation
                    }
                ),
                smartPredictionIndex: smartPredictionIndex,
                client: sender as? IMKTextInput
            )
        }
    }

    private func applySmartPrediction(_ prediction: SmartCandidateRanker.Prediction?) {
        guard let prediction else {
            smartPredictionIndex = nil
            return
        }

        if prediction.candidate == buffer {
            currentCandidateActions.removeAll { $0.text == buffer }
            currentCandidateActions.insert(.rawCommit(buffer), at: 0)
            if currentCandidateActions.count > 10 {
                currentCandidateActions.removeLast(
                    currentCandidateActions.count - 10
                )
            }
        } else if let index = currentCandidateActions.firstIndex(
            where: { $0.text == prediction.candidate }
        ) {
            let action = currentCandidateActions.remove(at: index)
            currentCandidateActions.insert(action, at: 0)
        } else {
            smartPredictionIndex = nil
            return
        }

        currentCandidates = currentCandidateActions.map(\.text)
        smartPredictionIndex = 0
    }

    private func candidateActions(
        dictionaryCandidates: [String],
        cangjieCandidates: [CangjieCandidate],
        client: IMKTextInput?,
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

        let precedingChinese = chineseTextBeforeComposition(in: client)
        for candidate in cangjieCandidates where result.count < limit {
            append(.cangjie(candidate.text, code: candidate.code))

            let lookup = longestTranslationLookup(
                precedingChinese: precedingChinese,
                candidate: candidate.text
            )
            for translation in lookup.translations.prefix(2) {
                translations.append(
                    .translate(
                        translation,
                        replacingPrefixUTF16Length: lookup.prefix.utf16.count
                    )
                )
            }
        }
        translations.forEach { append($0) }
        for candidate in dictionaryCandidates {
            append(.dictionaryCommit(candidate))
        }
        return result
    }

    private func longestTranslationLookup(
        precedingChinese: String,
        candidate: String
    ) -> (prefix: String, translations: [String]) {
        let characters = Array(precedingChinese)
        let maximumPrefixLength = min(characters.count, 11)
        let prefixes = stride(
            from: maximumPrefixLength,
            through: 0,
            by: -1
        ).map { length in
            String(characters.suffix(length))
        }
        let keys = prefixes.map { $0 + candidate }
        guard let match = bilingualDictionary?.longestEnglishMatch(
            forChineseKeys: keys,
            limit: 2
        ) else { return ("", []) }
        let prefixLength = max(0, match.key.count - candidate.count)
        return (
            String(match.key.prefix(prefixLength)),
            match.candidates
        )
    }

    private func chineseTextBeforeComposition(
        in client: IMKTextInput?
    ) -> String {
        guard let textClient = client as? NSTextInputClient else {
            return ""
        }

        let markedRange = textClient.markedRange()
        let selection = textClient.selectedRange()
        let compositionLocation = directComposition?.range.location
            ?? (markedRange.location != NSNotFound
                ? markedRange.location
                : selection.location)
        guard compositionLocation != NSNotFound, compositionLocation > 0 else {
            return ""
        }

        let maximumUTF16Length = 24
        let start = max(0, compositionLocation - maximumUTF16Length)
        guard let text = textClient.attributedSubstring(
            forProposedRange: NSRange(
                location: start,
                length: compositionLocation - start
            ),
            actualRange: nil
        )?.string else {
            return ""
        }

        return String(text.reversed().prefix(while: isChinese).reversed())
    }

    private func clearComposition() {
        resetState()
    }

    private func cancelCompositionPreservingFocus() {
        resetState()
    }

    private func shouldReleaseCompositionForSystemKey(_ event: NSEvent) -> Bool {
        guard hasActiveComposition else { return false }
        let characters = event.characters ?? ""
        let charactersIgnoringModifiers = event.charactersIgnoringModifiers ?? ""
        return characters.isEmpty && charactersIgnoringModifiers.isEmpty
    }

    private func shouldReleaseCompositionForModifierChange(_ event: NSEvent) -> Bool {
        guard hasActiveComposition else { return false }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        return modifiers.contains(.function)
    }

    private var hasActiveComposition: Bool {
        pendingBrowserInput != nil ||
            !buffer.isEmpty ||
            isSelectingPunctuation ||
            isSelectingAssociation ||
            CandidateWindowController.shared.isVisible
    }

    private func releaseCompositionForSystemTakeover() {
        resetState()
    }

    private func registerLifecycleObserversIfNeeded() {
        guard !hasRegisteredLifecycleObservers else { return }
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(workspaceDidDeactivateApplication(_:)),
            name: NSWorkspace.didDeactivateApplicationNotification,
            object: nil
        )
        hasRegisteredLifecycleObservers = true
    }

    @objc nonisolated private func workspaceDidDeactivateApplication(
        _ notification: Notification
    ) {
        Task { @MainActor [weak self] in
            self?.releaseCompositionForExternalSessionChange()
        }
    }

    private func releaseCompositionForExternalSessionChange() {
        guard hasActiveComposition else { return }
        resetState()
    }

    private func resetState(reason: String = #function, line: Int = #line) {
        traceObsidian("reset caller=\(reason):\(line)")
        if !buffer.isEmpty {
            traceCangjie("composition cleared reason=\(reason):\(line) code=\(buffer)")
        }
        buffer = ""
        directComposition = nil
        pendingBrowserInput = nil
        currentCandidates = []
        currentCandidateActions = []
        smartPredictionIndex = nil
        isSelectingPunctuation = false
        pendingPunctuationReplacement = nil
        isSelectingAssociation = false
        associationContext = ""
        associationLanguage = nil
        learnedChineseContext = ""
        CandidateWindowController.shared.hide()
    }

    private func commitEnglish(to sender: Any?, appendingSpace: Bool = false) {
        guard !buffer.isEmpty else { return }
        commit(buffer + (appendingSpace ? " " : ""), to: sender)
    }

    private func commitDefault(
        to sender: Any?,
        showingAssociations: Bool = true
    ) {
        if isSelectingPunctuation {
            dismissPunctuationSelection()
        } else {
            if showingAssociations {
                commitEnglish(to: sender)
            } else {
                commitWithoutAssociations(buffer, to: sender)
            }
        }
    }

    private func commitBeforePunctuation(to sender: Any?) {
        commitWithoutAssociations(buffer, to: sender)
    }

    /// Consume the shortcut before shifted digits can become punctuation or commit text.
    private func forgetLearnedCandidate(at index: Int, client sender: Any?) -> Bool {
        guard !isSelectingPunctuation,
              smartPredictionIndex == index,
              currentCandidateActions.indices.contains(index) else { return false }
        switch currentCandidateActions[index] {
        case .cangjie(let text, let code):
            traceCangjie("candidate selected code=\(buffer) candidate=\(text)")
            smartCandidateRanker.forget(code: code, candidate: text)
            refreshComposition(client: sender)
        case .rawCommit(let text), .commit(let text):
            guard !buffer.isEmpty else { return false }
            smartCandidateRanker.forget(code: buffer, candidate: text)
            refreshComposition(client: sender)
        case .associate(let suggestion):
            guard isSelectingAssociation, suggestion.isMostRecentSelection,
                  let language = associationLanguage else { return false }
            associationDictionary?.forgetSelection(suggestion)
            showAssociations(
                context: associationContext, language: language, client: sender as? IMKTextInput
            )
        case .dictionaryCommit, .translate:
            return false
        }
        return true
    }

    private func commitCandidate(
        at index: Int,
        to sender: Any?,
        showingAssociations: Bool = true
    ) {
        guard currentCandidateActions.indices.contains(index) else {
            if showingAssociations {
                commitEnglish(to: sender)
            } else {
                commitWithoutAssociations(buffer, to: sender)
            }
            return
        }
        if isSelectingPunctuation {
            replacePendingPunctuation(
                with: currentCandidateActions[index].text,
                to: sender
            )
            return
        }
        switch currentCandidateActions[index] {
        case .cangjie(let text, let code):
            recordSmartSelection(text, code: code)
            if showingAssociations {
                commit(text, to: sender)
            } else {
                commitWithoutAssociations(text, to: sender)
            }
        case .commit(let text):
            recordSmartSelection(text)
            if showingAssociations {
                commit(text, to: sender)
            } else {
                commitWithoutAssociations(text, to: sender)
            }
        case .rawCommit(let text):
            recordRawSmartSelection()
            if showingAssociations {
                commit(text, to: sender)
            } else {
                commitWithoutAssociations(text, to: sender)
            }
        case .dictionaryCommit(let text):
            if showingAssociations {
                commit(text, to: sender)
            } else {
                commitWithoutAssociations(text, to: sender)
            }
        case .translate(let text, let prefixLength):
            recordSmartSelection(text)
            commitTranslation(
                text,
                replacingPrefixUTF16Length: prefixLength,
                to: sender
            )
        case .associate(let suggestion):
            commitAssociation(suggestion, to: sender)
        }
    }

    private func recordSmartSelection(_ candidate: String) {
        recordSmartSelection(candidate, code: buffer)
    }

    private func recordSmartSelection(_ candidate: String, code: String) {
        guard
            !isSelectingPunctuation,
            !isSelectingAssociation,
            !buffer.isEmpty,
            candidate.allSatisfy(isChinese)
        else {
            return
        }
        smartCandidateRanker.record(
            code: code,
            candidate: candidate
        )
    }

    private func recordRawSmartSelection() {
        guard
            !isSelectingPunctuation,
            !isSelectingAssociation,
            !buffer.isEmpty,
            buffer.allSatisfy({ $0.isASCII && $0.isLetter })
        else {
            return
        }
        smartCandidateRanker.record(
            code: buffer,
            candidate: buffer
        )
    }

    private func commitWithoutAssociations(
        _ text: String,
        to sender: Any?,
        suppressingFollowingAssociations: Bool = false
    ) {
        guard !text.isEmpty else {
            resetState()
            return
        }
        guard insertOrReplaceActiveComposition(with: text, to: sender) else {
            resetState()
            return
        }
        suppressAssociationsUntilNextInput = suppressingFollowingAssociations
        lastCommittedCharacter = text.last
        setNextPunctuationContext(from: text)
        learnCommittedText(text)
        resetState()
    }

    private func commit(_ text: String, to sender: Any?) {
        guard insertOrReplaceActiveComposition(with: text, to: sender) else {
            resetState()
            return
        }
        lastCommittedCharacter = text.last
        setNextPunctuationContext(from: text)
        learnCommittedText(text)
        clearMarkedCompositionAfterCommit()

        if let language = associationLanguage(for: text) {
            let cleanText = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let context: String
            if associationLanguage == language, !associationContext.isEmpty {
                context = language == .chinese
                    ? associationContext + cleanText
                    : cleanText
            } else {
                context = cleanText
            }
            showAssociations(
                context: context,
                language: language,
                client: sender as? IMKTextInput
            )
        } else {
            dismissAssociation(clearContext: true)
        }
    }

    private func insertOrReplaceActiveComposition(
        with text: String,
        to sender: Any?
    ) -> Bool {
        guard let inputClient = sender as? IMKTextInput else { return false }
        guard !buffer.isEmpty else {
            inputClient.insertText(
                text,
                replacementRange: NSRange(
                    location: NSNotFound,
                    length: NSNotFound
                )
            )
            return true
        }
        guard
            let directComposition,
            directCompositionMatches(in: inputClient)
        else {
            return false
        }
        if text != buffer {
            let selection = inputClient.selectedRange()
            inputClient.insertText(
                text,
                replacementRange: NSRange(
                    location: directComposition.range.location,
                    length: directComposition.range.length + selection.length
                )
            )
        }
        return true
    }

    private func directCompositionMatches(in client: IMKTextInput) -> Bool {
        guard let directComposition else {
            traceObsidian("match.failed missingComposition", client: client)
            return false
        }
        let selection = client.selectedRange()
        guard
            selection.location == NSMaxRange(directComposition.range)
        else {
            traceObsidian(
                "match.failed caret expected=\(NSMaxRange(directComposition.range)) actual=\(NSStringFromRange(selection))",
                client: client
            )
            return false
        }
        let existingText = client.attributedSubstring(
            from: directComposition.range
        )?.string
        let matches = existingText == nil || existingText == buffer
        traceObsidian(
            "match.text readable=\(existingText != nil) existingUTF16=\(existingText?.utf16.count ?? -1) matches=\(matches)",
            client: client
        )
        return matches
    }

    private func commitTranslation(
        _ text: String,
        replacingPrefixUTF16Length prefixLength: Int,
        to sender: Any?
    ) {
        guard
            prefixLength > 0,
            let inputClient = sender as? IMKTextInput,
            let directComposition,
            directCompositionMatches(in: inputClient),
            directComposition.range.location >= prefixLength
        else {
            if prefixLength == 0 {
                commit(text, to: sender)
            } else {
                resetState()
            }
            return
        }

        let replacementRange = NSRange(
            location: directComposition.range.location - prefixLength,
            length: prefixLength + directComposition.range.length +
                inputClient.selectedRange().length
        )
        let compositionAndPrefixRange = NSRange(
            location: directComposition.range.location - prefixLength,
            length: prefixLength + directComposition.range.length
        )
        let existingText = inputClient.attributedSubstring(
            from: compositionAndPrefixRange
        )?.string
        if let existingText,
           existingText.utf16.count != compositionAndPrefixRange.length ||
               !existingText.hasSuffix(buffer)
        {
            resetState()
            return
        }

        inputClient.insertText(text, replacementRange: replacementRange)
        lastCommittedCharacter = text.last
        setNextPunctuationContext(from: text)
        clearMarkedCompositionAfterCommit()
        showAssociations(
            context: text,
            language: .english,
            client: sender as? IMKTextInput
        )
    }

    private func commitAssociation(
        _ suggestion: AssociationDictionary.Suggestion,
        to sender: Any?
    ) {
        associationDictionary?.recordSelection(suggestion)
        let insertedText = suggestion.language == .english
            ? suggestion.text + " "
            : suggestion.text
        (sender as? IMKTextInput)?.insertText(
            insertedText,
            replacementRange: NSRange(location: NSNotFound, length: NSNotFound)
        )
        lastCommittedCharacter = insertedText.last
        setNextPunctuationContext(from: suggestion.text)
        learnCommittedText(suggestion.text)

        let context = suggestion.language == .chinese
            ? associationContext + suggestion.text
            : suggestion.text
        clearMarkedCompositionAfterCommit()
        showAssociations(
            context: context,
            language: suggestion.language,
            client: sender as? IMKTextInput
        )
    }

    private func clearMarkedCompositionAfterCommit() {
        if !buffer.isEmpty {
            traceCangjie("composition cleared reason=commit code=\(buffer)")
        }
        buffer = ""
        directComposition = nil
        currentCandidates = []
        currentCandidateActions = []
        smartPredictionIndex = nil
        isSelectingPunctuation = false
        pendingPunctuationReplacement = nil
        isSelectingAssociation = false
    }

    private func showAssociations(
        context: String,
        language: AssociationDictionary.Language,
        client: IMKTextInput?
    ) {
        if suppressAssociationsUntilNextInput {
            dismissAssociation(clearContext: true)
            return
        }

        let suggestions = associationDictionary?.suggestions(
            for: context,
            language: language,
            limit: 10
        ) ?? []
        guard !suggestions.isEmpty else {
            dismissAssociation(clearContext: true)
            return
        }

        associationContext = context
        associationLanguage = language
        currentCandidateActions = suggestions.map(CandidateAction.associate)
        currentCandidates = suggestions.map(\.text)
        smartPredictionIndex = suggestions.firstIndex {
            $0.isMostRecentSelection
        }
        isSelectingAssociation = true
        isSelectingPunctuation = false
        CandidateWindowController.shared.showAssociations(
            candidates: currentCandidates,
            smartPredictionIndex: smartPredictionIndex,
            client: client
        )
    }

    private func dismissAssociation(clearContext: Bool) {
        guard isSelectingAssociation || clearContext else { return }
        isSelectingAssociation = false
        currentCandidates = []
        currentCandidateActions = []
        smartPredictionIndex = nil
        CandidateWindowController.shared.hide()
        if clearContext {
            associationContext = ""
            associationLanguage = nil
        }
    }

    private func associationLanguage(
        for text: String
    ) -> AssociationDictionary.Language? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.allSatisfy(isChinese) {
            return .chinese
        }
        if trimmed.allSatisfy({
            $0.isASCII && ($0.isLetter || $0 == "'" || $0.isWhitespace)
        }) {
            return .english
        }
        return nil
    }

    private func setNextPunctuationContext(from text: String) {
        guard let contextCharacter = punctuationContextCharacter(in: text) else {
            return
        }
        if isChinese(contextCharacter) {
            nextPunctuationUsesFullWidth = true
        } else if contextCharacter.isASCII &&
            (contextCharacter.isLetter || contextCharacter.isNumber)
        {
            nextPunctuationUsesFullWidth = false
        }
    }

    private func learnCommittedText(_ text: String) {
        guard !text.isEmpty, text.allSatisfy(isChinese) else {
            learnedChineseContext = ""
            return
        }

        for character in text {
            let continuation = String(character)
            if !learnedChineseContext.isEmpty {
                associationDictionary?.recordChineseSequence(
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

    private func beginPunctuationSelection(
        _ punctuation: (
            halfWidth: String,
            fullWidth: String,
            candidates: [String],
            chineseDefault: String?
        ),
        forceFullWidth: Bool? = nil,
        client: IMKTextInput?,
        existingInsertion: PendingPunctuationReplacement? = nil
    ) {
        dismissAssociation(clearContext: true)
        let useFullWidth = forceFullWidth
            ?? punctuationUsesFullWidthBeforeCursor(in: client)
            ?? nextPunctuationUsesFullWidth
            ?? lastPassthroughPunctuationUsesFullWidth
            ?? false
        nextPunctuationUsesFullWidth = nil
        lastPassthroughPunctuationUsesFullWidth = nil
        // Keep the verified native insertion as the initial candidate. Sending it
        // again would duplicate the key that opened the browser's cell editor.
        let defaultCandidate = existingInsertion?.text ?? defaultPunctuationCandidate(
            for: punctuation,
            useFullWidth: useFullWidth
        )
        currentCandidates = [defaultCandidate]
        currentCandidates.append(
            contentsOf: punctuation.candidates.filter { $0 != defaultCandidate }
        )
        currentCandidateActions = currentCandidates.map(CandidateAction.commit)
        smartPredictionIndex = nil
        if !buffer.isEmpty {
            traceCangjie("composition cleared reason=punctuation code=\(buffer)")
        }
        buffer = ""
        directComposition = nil
        isSelectingPunctuation = true
        isSelectingAssociation = false
        let selection = client?.selectedRange()
        if existingInsertion == nil {
            client?.insertText(
                defaultCandidate,
                replacementRange: NSRange(location: NSNotFound, length: NSNotFound)
            )
        }
        if let existingInsertion {
            pendingPunctuationReplacement = existingInsertion
        } else if let selection, selection.location != NSNotFound {
            pendingPunctuationReplacement = PendingPunctuationReplacement(
                text: defaultCandidate,
                range: NSRange(
                    location: selection.location,
                    length: defaultCandidate.utf16.count
                )
            )
        } else {
            pendingPunctuationReplacement = nil
        }
        lastCommittedCharacter = defaultCandidate.last
        learnCommittedText(defaultCandidate)
        CandidateWindowController.shared.showPunctuation(
            candidates: currentCandidates,
            displayCandidates: punctuationDisplayCandidates(
                for: currentCandidates,
                punctuation: punctuation
            ),
            client: client
        )
    }

    private func replacePendingPunctuation(
        with replacement: String,
        to sender: Any?
    ) {
        defer { dismissPunctuationSelection() }
        guard let pendingPunctuationReplacement else { return }
        guard replacement != pendingPunctuationReplacement.text else { return }
        guard let inputClient = sender as? IMKTextInput else { return }

        let selection = inputClient.selectedRange()
        let replacementRange = pendingPunctuationReplacement.range
        let existingText = inputClient.attributedSubstring(
            from: replacementRange
        )?.string
        guard
            selection.location == NSMaxRange(replacementRange),
            selection.length == 0,
            existingText == nil || existingText == pendingPunctuationReplacement.text
        else {
            return
        }

        inputClient.insertText(
            replacement,
            replacementRange: replacementRange
        )
        lastCommittedCharacter = replacement.last
        learnCommittedText(replacement)
    }

    private func dismissPunctuationSelection() {
        guard isSelectingPunctuation else { return }
        currentCandidates = []
        currentCandidateActions = []
        smartPredictionIndex = nil
        isSelectingPunctuation = false
        pendingPunctuationReplacement = nil
        CandidateWindowController.shared.hide()
    }

    private func defaultPunctuationCandidate(
        for punctuation: (
            halfWidth: String,
            fullWidth: String,
            candidates: [String],
            chineseDefault: String?
        ),
        useFullWidth: Bool
    ) -> String {
        if punctuation.chineseDefault == punctuation.halfWidth {
            return punctuation.halfWidth
        }
        guard useFullWidth else {
            return punctuation.halfWidth
        }
        return punctuation.chineseDefault ?? punctuation.fullWidth
    }

    private func punctuationDisplayCandidates(
        for candidates: [String],
        punctuation: (
            halfWidth: String,
            fullWidth: String,
            candidates: [String],
            chineseDefault: String?
        )
    ) -> [String]? {
        let labeledHalfWidthPunctuation: Set<String> = [
            "~", "!", "%", "^", "&", "(", ")", "-", "+", "\\",
            "|", ";", ":", "'", "\"", "/", "?", "@", "#", "=",
        ]
        guard labeledHalfWidthPunctuation.contains(punctuation.halfWidth) else {
            return nil
        }

        return candidates.map { candidate in
            if candidate == punctuation.halfWidth {
                return "半 \(candidate)"
            }
            if candidate == punctuation.fullWidth {
                return "全 \(candidate)"
            }
            return candidate
        }
    }

    private func isInvalidPunctuationCandidateIndex(_ index: Int) -> Bool {
        isSelectingPunctuation && !currentCandidateActions.indices.contains(index)
    }

    private func isNewPunctuationInput(_ event: NSEvent) -> Bool {
        guard !isSelectingPunctuation else { return false }
        guard let character = event.characters?.first else { return false }
        return punctuationPair(for: character) != nil
    }

    private func isShiftModified(_ event: NSEvent) -> Bool {
        event.modifierFlags.contains(.shift) ||
            event.cgEvent?.flags.contains(.maskShift) == true
    }

    private func punctuationUsesFullWidthForPassthroughInput(
        _ event: NSEvent
    ) -> Bool? {
        let characters = event.charactersIgnoringModifiers ?? event.characters
        guard characters?.count == 1, let character = characters?.first else {
            return nil
        }
        if character.isNumber {
            return false
        }
        return nil
    }

    private func punctuationUsesFullWidthBeforeCursor(
        in client: IMKTextInput?
    ) -> Bool? {
        guard let client else { return nil }

        let selection = client.selectedRange()
        guard selection.location != NSNotFound, selection.location > 0 else {
            return nil
        }

        let contextLength = min(64, selection.location)
        if
            let text = client.attributedSubstring(
                from: NSRange(
                    location: selection.location - contextLength,
                    length: contextLength
                )
            )?.string,
            let character = punctuationContextCharacter(in: text)
        {
            return isChinese(character)
        }

        guard
            let substring = client.attributedSubstring(
                from: NSRange(
                    location: selection.location - 1,
                    length: 1
                )
            )?.string,
            let character = substring.last
        else {
            return nil
        }
        return isChinese(character)
    }

    private func punctuationContextCharacter(in text: String) -> Character? {
        for character in text.reversed() {
            if character.isWhitespace || character.isNewline {
                continue
            }
            if isChinese(character) {
                return character
            }
            if character.isASCII && (character.isLetter || character.isNumber) {
                return character
            }
            if ".!?。！？,，、;；:：".contains(character) {
                break
            }
        }
        return nil
    }

    private func isChinese(_ character: Character) -> Bool {
        character.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x3007,
                 0x3400...0x4DBF,
                 0x4E00...0x9FFF,
                 0xF900...0xFAFF,
                 0x20000...0x2FA1F,
                 0x30000...0x323AF:
                true
            default:
                false
            }
        }
    }

    private func punctuationPair(
        for character: Character
    ) -> (
        halfWidth: String,
        fullWidth: String,
        candidates: [String],
        chineseDefault: String?
    )? {
        switch character {
        case "'", "‘":
            return ("‘", "‘", ["‘", "'", "`"], "‘")
        case "\"", "“":
            return ("“", "“", ["“", "\""], "“")
        default:
            break
        }

        let fullWidthByHalfWidth: [Character: Character] = [
            "!": "！", "\"": "＂", "#": "＃", "$": "＄",
            "%": "％", "&": "＆", "'": "＇", "(": "（",
            ")": "）", "*": "＊", "+": "＋", ",": "，",
            "-": "－", ".": "。", "/": "／", ":": "：",
            ";": "；", "<": "＜", "=": "＝", ">": "＞",
            "?": "？", "@": "＠", "[": "［", "\\": "＼",
            "]": "］", "^": "＾", "_": "＿", "`": "｀",
            "{": "｛", "|": "｜", "}": "｝", "~": "～",
        ]
        guard let fullWidth = fullWidthByHalfWidth[character] else {
            return nil
        }
        let candidates: [String]
        let chineseDefault: String?
        switch character {
        case "$":
            candidates = ["$", "¥", "£", "€", "₹", "₺", "＄"]
            chineseDefault = "$"
        case "=":
            candidates = ["=", "≤", "≥", "＝"]
            chineseDefault = "="
        case "`":
            candidates = ["`", String(fullWidth), "```"]
            chineseDefault = "`"
        case "\"", "'", "#", "%", "&", "+", "-", "@", "^", "|":
            candidates = [String(character), String(fullWidth)]
            chineseDefault = String(character)
        case ".":
            candidates = [".", "…", "•", "。", "⋯⋯"]
            chineseDefault = nil
        case ",":
            candidates = [",", "，", "、"]
            chineseDefault = nil
        case "*":
            candidates = ["*", "＊", "×"]
            chineseDefault = "*"
        case "/":
            candidates = ["/", "／", "÷"]
            chineseDefault = nil
        case "<":
            candidates = ["<", "＜", "←"]
            chineseDefault = "<"
        case ">":
            candidates = [">", "＞", "→"]
            chineseDefault = ">"
        case "[":
            candidates = ["[", "「", "〔", "［", "【", "〖"]
            chineseDefault = "「"
        case "]":
            candidates = ["]", "」", "〕", "］", "】", "〗"]
            chineseDefault = "」"
        case "{":
            candidates = ["{", "『", "｛"]
            chineseDefault = "『"
        case "}":
            candidates = ["}", "』", "｝"]
            chineseDefault = "』"
        default:
            candidates = [String(character), String(fullWidth)]
            chineseDefault = nil
        }
        return (
            String(character),
            String(fullWidth),
            candidates,
            chineseDefault
        )
    }

    private func candidateIndex(for event: NSEvent) -> Int? {
        if let character = event.charactersIgnoringModifiers?.first {
            if character == "0" {
                return 9
            }
            if
                let number = character.wholeNumberValue,
                (1...9).contains(number)
            {
                return number - 1
            }
        }

        switch event.keyCode {
        case 18:
            return 0
        case 19:
            return 1
        case 20:
            return 2
        case 21:
            return 3
        case 23:
            return 4
        case 22:
            return 5
        case 26:
            return 6
        case 28:
            return 7
        case 25:
            return 8
        case 29:
            return 9
        case 83:
            return 0
        case 84:
            return 1
        case 85:
            return 2
        case 86:
            return 3
        case 87:
            return 4
        case 88:
            return 5
        case 89:
            return 6
        case 91:
            return 7
        case 92:
            return 8
        case 82:
            return 9
        default:
            return nil
        }
    }

    private var cangjieDecoder: CangjieDecoder? {
        InputResources.shared.cangjieDecoder
    }

    private var bilingualDictionary: BilingualDictionary? {
        InputResources.shared.bilingualDictionary
    }

    private var associationDictionary: AssociationDictionary? {
        InputResources.shared.associationDictionary
    }

    private var smartCandidateRanker: SmartCandidateRanker {
        SmartCandidateRanker.shared
    }
}
