import UIKit

/// A local typing destination for the keyboard while editing clipboard history.
final class ClipboardDraft: NSObject, UITextDocumentProxy {
    enum Target {
        case category(UUID?)
        case item(ClipboardHistory.Clip?, categoryID: UUID?)
    }

    let target: Target
    let hostDocumentID: UUID
    let documentIdentifier = UUID()
    var onChange: ((String) -> Void)?

    private(set) var text: String
    private var selection: Range<Int>
    private var markedRange: Range<Int>?

    init(target: Target, hostDocumentID: UUID, text: String) {
        self.target = target
        self.hostDocumentID = hostDocumentID
        self.text = text
        selection = text.count..<text.count
    }

    var hasText: Bool { !text.isEmpty }
    var documentContextBeforeInput: String? { String(text.prefix(selection.lowerBound)) }
    var documentContextAfterInput: String? { String(text.dropFirst(selection.upperBound)) }
    var selectedText: String? { selection.isEmpty ? nil : String(text.dropFirst(selection.lowerBound).prefix(selection.count)) }
    var documentInputMode: UITextInputMode? { nil }

    var itemPreview: String {
        let before = text.prefix(selection.lowerBound).suffix(48)
        let after = text.dropFirst(selection.lowerBound).prefix(48)
        let previousLine = before.lastIndex(of: "\n").map { before[before.index(after: $0)...] } ?? before
        return String(previousLine) + "│" + String(after)
    }

    func insertText(_ text: String) {
        replace(markedRange ?? selection, with: text)
        markedRange = nil
    }

    func deleteBackward() {
        if let markedRange {
            replace(markedRange, with: "")
            self.markedRange = nil
        } else if !selection.isEmpty {
            replace(selection, with: "")
        } else if selection.lowerBound > 0 {
            let offset = selection.lowerBound
            replace((offset - 1)..<offset, with: "")
        }
    }

    func adjustTextPosition(byCharacterOffset offset: Int) {
        let position = min(max(selection.lowerBound + offset, 0), text.count)
        selection = position..<position
        markedRange = nil
        onChange?(text)
    }

    func setMarkedText(_ markedText: String, selectedRange: NSRange) {
        let range = markedRange ?? selection
        replace(range, with: markedText)
        let end = selection.lowerBound
        let start = min(range.lowerBound, end)
        markedRange = start..<end
        if let selected = Range(selectedRange, in: markedText) {
            let lower = min(start + markedText.distance(from: markedText.startIndex, to: selected.lowerBound), end)
            let upper = min(lower + markedText.distance(from: selected.lowerBound, to: selected.upperBound), end)
            selection = lower..<upper
        }
    }

    func unmarkText() {
        markedRange = nil
    }

    private func replace(_ range: Range<Int>, with replacement: String) {
        let prefix = String(text.prefix(range.lowerBound)) + replacement
        text = prefix + text.dropFirst(range.upperBound)
        let position = min(prefix.count, text.count)
        selection = position..<position
        onChange?(text)
    }
}
