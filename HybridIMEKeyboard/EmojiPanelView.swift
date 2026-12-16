import CoreText
import UIKit

final class EmojiPanelView: UIView, UICollectionViewDataSource, UICollectionViewDelegate {
    private struct Emoji {
        let text: String
        let name: String
    }

    private struct Category {
        let title: String
        var emoji: [Emoji] = []

        init(_ name: Substring) {
            switch name {
            case "Smileys & Emotion": title = "笑臉與情緒"
            case "People & Body": title = "人物與身體"
            case "Component": title = "膚色與髮型"
            case "Animals & Nature": title = "動物與自然"
            case "Food & Drink": title = "食物與飲品"
            case "Travel & Places": title = "旅遊與地點"
            case "Activities": title = "活動"
            case "Objects": title = "物件"
            case "Symbols": title = "符號"
            case "Flags": title = "旗幟"
            default: title = String(name)
            }
        }
    }

    private final class EmojiCell: UICollectionViewCell {
        let label = UILabel()
        var onActivate: (() -> Void)?

        override init(frame: CGRect) {
            super.init(frame: frame)
            label.font = .systemFont(ofSize: 28)
            label.textAlignment = .center
            label.frame = contentView.bounds
            label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            contentView.addSubview(label)
            isAccessibilityElement = true
            accessibilityTraits = .button
            accessibilityLanguage = "en"
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override var isHighlighted: Bool {
            didSet {
                contentView.backgroundColor = isHighlighted ? .tertiarySystemFill : .clear
            }
        }

        override func accessibilityActivate() -> Bool {
            guard let onActivate else { return false }
            onActivate()
            return true
        }
    }

    private static let removeFromFrequentlyUsedTitle = "從常用移除"
    private let categories: [Category]
    private var selectedCategoryIndex = 1
    private var frequentlyUsedEmoji: [Emoji] = []
    private var categoryButtons: [UIButton] = []
    private let collectionView: UICollectionView
    private let emptyFrequentlyUsedLabel = UILabel()
    private let onSelect: (String) -> Void
    private let onClose: () -> Void
    private let closeButton = UIButton(type: .system)

    init?(onSelect: @escaping (String) -> Void, onClose: @escaping () -> Void) {
        let categories = Self.loadCategories()
        guard !categories.isEmpty else { return nil }
        self.categories = categories
        self.onSelect = onSelect
        self.onClose = onClose

        let layout = UICollectionViewFlowLayout()
        layout.itemSize = CGSize(width: 42, height: 42)
        layout.minimumInteritemSpacing = 2
        layout.minimumLineSpacing = 2
        layout.sectionInset = UIEdgeInsets(top: 4, left: 6, bottom: 4, right: 6)
        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(frame: .zero)

        backgroundColor = .systemBackground
        accessibilityViewIsModal = true
        collectionView.backgroundColor = .clear
        collectionView.topEdgeEffect.isHidden = true
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(EmojiCell.self, forCellWithReuseIdentifier: "Emoji")

        emptyFrequentlyUsedLabel.text = "你揀過嘅 emoji 會顯示喺度"
        emptyFrequentlyUsedLabel.font = .preferredFont(forTextStyle: .subheadline)
        emptyFrequentlyUsedLabel.textColor = .secondaryLabel
        emptyFrequentlyUsedLabel.textAlignment = .center
        emptyFrequentlyUsedLabel.numberOfLines = 0
        emptyFrequentlyUsedLabel.isHidden = true
        collectionView.backgroundView = emptyFrequentlyUsedLabel

        closeButton.setImage(UIImage(systemName: "chevron.backward"), for: .normal)
        closeButton.tintColor = .label
        closeButton.accessibilityLabel = "返回鍵盤"
        closeButton.addAction(UIAction { _ in onClose() }, for: .touchUpInside)
        closeButton.widthAnchor.constraint(equalToConstant: 44).isActive = true

        let categoryScroll = UIScrollView()
        categoryScroll.showsHorizontalScrollIndicator = false
        categoryScroll.topEdgeEffect.isHidden = true
        categoryScroll.bottomEdgeEffect.isHidden = true
        categoryScroll.leftEdgeEffect.isHidden = true
        categoryScroll.rightEdgeEffect.isHidden = true
        let categoryBar = UIStackView()
        categoryBar.spacing = 6
        categoryBar.translatesAutoresizingMaskIntoConstraints = false
        categoryScroll.addSubview(categoryBar)
        NSLayoutConstraint.activate([
            categoryBar.leadingAnchor.constraint(equalTo: categoryScroll.contentLayoutGuide.leadingAnchor),
            categoryBar.trailingAnchor.constraint(equalTo: categoryScroll.contentLayoutGuide.trailingAnchor, constant: -6),
            categoryBar.topAnchor.constraint(equalTo: categoryScroll.contentLayoutGuide.topAnchor),
            categoryBar.bottomAnchor.constraint(equalTo: categoryScroll.contentLayoutGuide.bottomAnchor),
            categoryBar.heightAnchor.constraint(equalTo: categoryScroll.frameLayoutGuide.heightAnchor),
        ])
        let categoryTitles = ["常用"] + categories.map(\.title)
        for (index, title) in categoryTitles.enumerated() {
            let button = UIButton(configuration: .tinted())
            button.configurationUpdateHandler = { button in
                var configuration = button.isSelected ? UIButton.Configuration.filled() : .tinted()
                configuration.title = title
                configuration.buttonSize = .small
                button.configuration = configuration
            }
            button.isSelected = index == selectedCategoryIndex
            button.setNeedsUpdateConfiguration()
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            button.addAction(UIAction { [weak self] _ in
                self?.selectCategory(at: index)
            }, for: .touchUpInside)
            categoryButtons.append(button)
            categoryBar.addArrangedSubview(button)
        }

        let toolbar = UIStackView(arrangedSubviews: [closeButton, categoryScroll])
        toolbar.heightAnchor.constraint(equalToConstant: 44).isActive = true
        let stack = UIStackView(arrangedSubviews: [toolbar, collectionView])
        stack.axis = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func focusCloseButton() {
        UIAccessibility.post(notification: .screenChanged, argument: closeButton)
    }

    override func accessibilityPerformEscape() -> Bool {
        onClose()
        return true
    }

    private var isShowingFrequentlyUsed: Bool {
        selectedCategoryIndex == 0
    }

    private var displayedEmoji: [Emoji] {
        isShowingFrequentlyUsed ? frequentlyUsedEmoji : categories[selectedCategoryIndex - 1].emoji
    }

    private func selectCategory(at index: Int) {
        guard index != selectedCategoryIndex else { return }
        categoryButtons[selectedCategoryIndex].isSelected = false
        categoryButtons[index].isSelected = true
        selectedCategoryIndex = index
        if isShowingFrequentlyUsed {
            frequentlyUsedEmoji = loadFrequentlyUsedEmoji()
        }
        reloadEmojiGrid()
        collectionView.setContentOffset(
            CGPoint(x: 0, y: -collectionView.adjustedContentInset.top),
            animated: false
        )
    }

    private func reloadEmojiGrid() {
        emptyFrequentlyUsedLabel.isHidden = !isShowingFrequentlyUsed || !frequentlyUsedEmoji.isEmpty
        collectionView.reloadData()
    }

    private func loadFrequentlyUsedEmoji() -> [Emoji] {
        let ranked = KeyboardUserLearningStore.shared.frequentlyUsedEmoji()
        guard !ranked.isEmpty else { return [] }
        let rankedText = Set(ranked)
        var matches: [String: Emoji] = [:]
        for category in categories {
            for emoji in category.emoji where rankedText.contains(emoji.text) {
                matches[emoji.text] = emoji
            }
        }
        return ranked.compactMap { matches[$0] }
    }

    @discardableResult
    private func removeFrequentlyUsedEmoji(_ text: String) -> Bool {
        guard KeyboardUserLearningStore.shared.forgetEmoji(text) else { return false }
        frequentlyUsedEmoji.removeAll { $0.text == text }
        if isShowingFrequentlyUsed {
            reloadEmojiGrid()
        }
        return true
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        displayedEmoji.count
    }

    func collectionView(
        _ collectionView: UICollectionView,
        cellForItemAt indexPath: IndexPath
    ) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "Emoji", for: indexPath) as! EmojiCell
        let emoji = displayedEmoji[indexPath.item]
        cell.label.text = emoji.text
        cell.accessibilityLabel = emoji.name
        cell.onActivate = { [weak self] in
            guard let self else { return }
            self.onSelect(emoji.text)
            KeyboardUserLearningStore.shared.recordEmojiSelection(emoji.text)
        }
        cell.accessibilityCustomActions = isShowingFrequentlyUsed
            ? [UIAccessibilityCustomAction(name: Self.removeFromFrequentlyUsedTitle) { [weak self] _ in
                self?.removeFrequentlyUsedEmoji(emoji.text) == true
            }]
            : nil
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        let cell = collectionView.cellForItem(at: indexPath) as? EmojiCell
        collectionView.deselectItem(at: indexPath, animated: false)
        cell?.onActivate?()
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard isShowingFrequentlyUsed, indexPaths.count == 1, let indexPath = indexPaths.first,
              frequentlyUsedEmoji.indices.contains(indexPath.item)
        else { return nil }

        let text = frequentlyUsedEmoji[indexPath.item].text
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            let remove = UIAction(
                title: Self.removeFromFrequentlyUsedTitle,
                image: UIImage(systemName: "trash"),
                attributes: .destructive
            ) { [weak self] _ in
                self?.removeFrequentlyUsedEmoji(text)
            }
            return UIMenu(children: [remove])
        }
    }

    private static func loadCategories() -> [Category] {
        guard let url = Bundle.main.url(forResource: "EmojiCatalog", withExtension: "txt"),
              let catalog = try? String(contentsOf: url, encoding: .utf8)
        else { return [] }

        let emojiFontName = "AppleColorEmoji"
        let emojiFont = CTFontCreateWithName(emojiFontName as CFString, 28, nil)
        let fontKey = NSAttributedString.Key(kCTFontAttributeName as String)
        var categories: [Category] = []

        for line in catalog.split(separator: "\n") {
            if line.hasPrefix("@") {
                categories.append(Category(line.dropFirst()))
                continue
            }
            guard !line.hasPrefix("#"), let categoryIndex = categories.indices.last else { continue }
            let fields = line.split(separator: "\t", maxSplits: 2)
            guard fields.count == 3, let version = Double(fields[0]) else { continue }

            let text = String(fields[1])
            // iOS 26 supports the Emoji 16.0 repertoire. For additions, require
            // a single Apple emoji glyph so unsupported sequences stay hidden.
            if version > 16 {
                let attributed = NSAttributedString(string: text, attributes: [fontKey: emojiFont])
                let layout = CTLineCreateWithAttributedString(attributed)
                let runs = CTLineGetGlyphRuns(layout) as NSArray
                guard CTLineGetGlyphCount(layout) == 1, runs.count == 1 else { continue }
                let glyphRun = runs[0] as CFTypeRef
                guard CFGetTypeID(glyphRun) == CTRunGetTypeID() else { continue }
                let run = glyphRun as! CTRun
                let attributes = CTRunGetAttributes(run) as NSDictionary
                guard let font = attributes[kCTFontAttributeName],
                      CFGetTypeID(font as CFTypeRef) == CTFontGetTypeID()
                else { continue }
                let renderedFont = font as! CTFont
                guard CTFontCopyPostScriptName(renderedFont) as String == emojiFontName else { continue }
                var glyph: CGGlyph = 0
                CTRunGetGlyphs(run, CFRange(location: 0, length: 1), &glyph)
                guard glyph != 0 else { continue }
            }
            categories[categoryIndex].emoji.append(Emoji(text: text, name: String(fields[2])))
        }
        return categories.filter { !$0.emoji.isEmpty }
    }
}
