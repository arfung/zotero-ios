//
//  ItemCell.swift
//  Zotero
//
//  Created by Michal Rentka on 17/10/2019.
//  Copyright © 2019 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

import CocoaLumberjackSwift

/// A row of the items list: an item, or an attachment or note of an expanded item, as desktop shows them.
final class ItemCell: UICollectionViewListCell {
    /// Whether the row shows the disclosure button of its children, as desktop's twisty.
    enum Disclosure {
        /// The list has no disclosure buttons (the trash).
        case none
        /// The item has no children to show, but its icon lines up with the items that have.
        case space
        case collapsed
        case expanded
    }

    private static let noAccessoryTrailingInset: CGFloat = 16
    private static let accessorySize: CGFloat = 60
    private static let iconLeadingInset: CGFloat = 20
    private static let disclosureWidth: CGFloat = 24
    private static let iconAfterDisclosureInset: CGFloat = 4
    private static let verticalInset: CGFloat = 12
    /// How far the children of an item are indented.
    private static let childIndentation: CGFloat = 24

    private let disclosureButton: UIButton
    private let typeImageView: UIImageView
    private let labelsContainer: UIView
    private let titleLabel: CapHeightLabel
    private let subtitleStackView: UIStackView
    private let subtitleLabel: InsetLabel
    private let tagCircles: TagEmojiCirclesView
    private let noteIcon: UIImageView
    private let accessoryContainer: UIView
    private let fileView: FileAttachmentView
    private let accessoryImageView: UIImageView
    /// Opens the attachment or the link from its icon, where a tap on the row only selects it.
    private let accessoryButton: UIButton

    private var iconLeading: NSLayoutConstraint!
    private var labelsBottom: NSLayoutConstraint!
    private var labelsBottomWithoutSubtitle: NSLayoutConstraint!
    private var accessoryContainerTrailing: NSLayoutConstraint!

    private(set) var key: String = ""
    private var disclosure: Disclosure = .none
    private var isChild = false
    private var hidesEmptySubtitle = false
    var toggleExpansion: (() -> Void)?
    /// Opens the item's attachment or link from the icon at the row's end. When nil, a tap on the icon is a tap on the row.
    var openAccessory: (() -> Void)? {
        didSet {
            setNeedsUpdateConfiguration()
        }
    }

    private var subtitleAnimator: UIViewPropertyAnimator?
    private var subtitlePrefix: String = ""
    private var subtitleAnimationSuffixDotCount = 0

    private var tagBorderColor: CGColor {
        return UIColor.systemBackground.resolvedColor(with: traitCollection).cgColor
    }

    override init(frame: CGRect) {
        disclosureButton = UIButton(type: .system)
        typeImageView = UIImageView()
        labelsContainer = UIView()
        titleLabel = CapHeightLabel()
        subtitleStackView = UIStackView()
        subtitleLabel = InsetLabel()
        tagCircles = TagEmojiCirclesView()
        noteIcon = UIImageView(image: Asset.Images.Cells.note.image)
        accessoryContainer = UIView()
        fileView = FileAttachmentView()
        accessoryImageView = UIImageView()
        accessoryButton = UIButton(type: .custom)

        super.init(frame: frame)

        setupViews()
        if #available(iOS 17.0, *) {
            registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (self: ItemCell, _: UITraitCollection) in
                self.setNeedsUpdateConfiguration()
            }
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        key = ""
        toggleExpansion = nil
        openAccessory = nil
        subtitlePrefix = ""
        stopAnimatingSubtitle()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        // From iOS 17 the trait change registration in `init(frame:)` handles this.
        if #available(iOS 17.0, *) { return }
        guard traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) else { return }
        setNeedsUpdateConfiguration()
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        // The disclosure button takes taps anywhere in its column of the row, not only in its own height.
        if disclosure == .collapsed || disclosure == .expanded, disclosureButton.window != nil, bounds.contains(point) {
            let frame = disclosureButton.convert(disclosureButton.bounds, to: self)
            if point.x >= frame.minX && point.x <= frame.maxX {
                return disclosureButton
            }
        }
        return super.hitTest(point, with: event)
    }

    override func updateConfiguration(using state: UICellConfigurationState) {
        super.updateConfiguration(using: state)
        let background = UIBackgroundConfiguration.listPlainCell().updated(for: state)
        backgroundConfiguration = background
        // The attachment's badge and the tag circles are drawn with borders of the row's color, which changes when the row is selected.
        let color = background.resolvedBackgroundColor(for: tintColor)
        let isPlain = !state.isSelected && !state.isHighlighted
        fileView.set(backgroundColor: isPlain ? .systemBackground : color)
        tagCircles.borderColor = isPlain ? tagBorderColor : color.resolvedColor(with: traitCollection).cgColor
        // While selecting, a tap on the icon selects the row.
        accessoryButton.isHidden = openAccessory == nil || state.isEditing
    }

    // MARK: - Content

    func set(item: ItemCellModel, disclosure: Disclosure, isChild: Bool) {
        key = item.key

        // The list layout sets the cells' indentation levels from a diffable data source's sections, which this list doesn't use, so the content is indented here.
        self.isChild = isChild
        set(disclosure: disclosure)
        hidesEmptySubtitle = isChild

        typeImageView.image = UIImage(named: item.typeIconName)?.withRenderingMode(item.iconRenderingMode)
        typeImageView.tintColor = Asset.Colors.zoteroBlueWithDarkMode.color
        if item.title.string.isEmpty {
            titleLabel.text = " "
        } else {
            titleLabel.attributedText = item.title
        }
        titleLabel.accessibilityLabel = titleAccessibilityLabel(for: item)
        // The label adds extra horizontal spacing so there is a negative right inset so that the label ends where the text ends exactly.
        // The note icon is rectangular and has 1px white space on each side, so it needs an extra negative pixel when there are no tags.
        subtitleLabel.rightInset = item.tagColors.isEmpty ? -2 : -1
        noteIcon.isHidden = !item.hasNote

        tagCircles.isHidden = item.tagColors.isEmpty && item.tagEmojis.isEmpty
        if !tagCircles.isHidden {
            tagCircles.set(emojis: item.tagEmojis, colors: item.tagColors)
        }
        set(subtitle: item.subtitle)
        set(accessory: item.accessory)
    }

    private func updateAccessibilityLabel() {
        accessibilityLabel = [titleLabel.accessibilityLabel, subtitlePrefix].compactMap({ $0 }).filter({ !$0.isEmpty }).joined(separator: ", ")
    }

    func set(disclosure: Disclosure) {
        self.disclosure = disclosure
        // The disclosure button is a leading accessory, so it's tappable while selecting, and the icon follows it.
        iconLeading.constant = (disclosure == .none ? Self.iconLeadingInset : Self.iconAfterDisclosureInset) + (isChild ? Self.childIndentation : 0)
        disclosureButton.setNeedsUpdateConfiguration()
        updateAccessibilityActions()
    }

    /// The accessory with the disclosure button, which keeps its space when the item has no children, so that the icons line up.
    var disclosureAccessory: UICellAccessory? {
        switch disclosure {
        case .none:
            return nil

        case .space, .collapsed, .expanded:
            let configuration = UICellAccessory.CustomViewConfiguration(
                customView: disclosureButton,
                placement: .leading(displayed: .always),
                isHidden: disclosure == .space,
                reservedLayoutWidth: .custom(Self.disclosureWidth),
                tintColor: .secondaryLabel,
                maintainsFixedSize: true
            )
            return .customView(configuration: configuration)
        }
    }

    func set(accessory: ItemCellModel.Accessory?) {
        guard let accessory else {
            accessoryContainer.isHidden = true
            accessoryContainerTrailing.constant = Self.noAccessoryTrailingInset - Self.accessorySize
            return
        }

        accessoryContainer.isHidden = false
        accessoryContainerTrailing.constant = 0

        switch accessory {
        case .attachment(let state):
            fileView.set(state: state, style: .list)
            fileView.isHidden = false
            accessoryImageView.isHidden = true

        case .doi, .url:
            fileView.isHidden = true
            accessoryImageView.isHidden = false
            accessoryImageView.image = Asset.Images.Attachments.listLink.image
        }
    }

    func set(subtitle: ItemCellModel.Subtitle?) {
        let text = subtitle?.text ?? ""
        let animated = subtitle?.animated ?? false
        subtitlePrefix = text
        if let subtitleAnimator, subtitleAnimator.isRunning {
            // Animator is already running.
            if !animated {
                // Stop animating subtitle, and the new subtitle prefix will be set in the label.
                stopAnimatingSubtitle()
            }
            // Otherwise do nothing as the animation will use the new subtitle prefix.
        } else {
            // Animator is not running. First set new text.
            subtitleLabel.text = text.isEmpty ? " " : text
            subtitleLabel.accessibilityLabel = text
            if !text.isEmpty, animated {
                // Start animating if needed.
                startAnimatingSubtitle()
            }
        }
        subtitleLabel.isHidden = text.isEmpty && (!noteIcon.isHidden || !tagCircles.isHidden)
        // Attachments and notes under an item take one line, unless they have tags to show.
        let showsSubtitle = !hidesEmptySubtitle || !text.isEmpty || !noteIcon.isHidden || !tagCircles.isHidden
        subtitleStackView.isHidden = !showsSubtitle
        labelsBottom.isActive = showsSubtitle
        labelsBottomWithoutSubtitle.isActive = !showsSubtitle
        updateAccessibilityLabel()
    }

    private func titleAccessibilityLabel(for item: ItemCellModel) -> String {
        let title = item.title.string.isEmpty ? L10n.Accessibility.untitled : item.title.string
        return item.typeName + ", " + title
    }

    private func updateAccessibilityActions() {
        // The open action is added by the list, the expansion one is kept here so it follows the disclosure button.
        var actions = (accessibilityCustomActions ?? []).filter({ $0.name != L10n.Accessibility.Collections.expand && $0.name != L10n.Accessibility.Collections.collapse })
        switch disclosure {
        case .collapsed, .expanded:
            let name = disclosure == .expanded ? L10n.Accessibility.Collections.collapse : L10n.Accessibility.Collections.expand
            actions.append(UIAccessibilityCustomAction(name: name, actionHandler: { [weak self] _ in
                guard let toggleExpansion = self?.toggleExpansion else { return false }
                toggleExpansion()
                return true
            }))

        case .none, .space:
            break
        }
        accessibilityCustomActions = actions
    }

    func set(openActions: [UIAccessibilityCustomAction]) {
        accessibilityCustomActions = openActions
        updateAccessibilityActions()
    }

    // MARK: - Subtitle animation

    private func startAnimatingSubtitle() {
        subtitleAnimator = UIViewPropertyAnimator(duration: 0.5, curve: .linear) { [weak self] in
            guard let self else { return }
            // Reduce subtitle label opacity to create a fade effect.
            subtitleLabel.alpha = 0.9
        }

        subtitleAnimator?.addCompletion { [weak self] _ in
            guard let self else { return }
            subtitleAnimationSuffixDotCount = (subtitleAnimationSuffixDotCount + 1) % 3
            subtitleLabel.text = subtitlePrefix + String(repeating: ".", count: subtitleAnimationSuffixDotCount + 1) + " "
            subtitleLabel.accessibilityLabel = subtitlePrefix
            // Restore opacity.
            subtitleLabel.alpha = 1
            // Repeat animation.
            startAnimatingSubtitle()
        }

        subtitleAnimator?.startAnimation()
    }

    private func stopAnimatingSubtitle() {
        subtitleAnimator?.stopAnimation(true)
        subtitleAnimator = nil
        subtitleAnimationSuffixDotCount = 0
        subtitleLabel.text = subtitlePrefix.isEmpty ? " " : subtitlePrefix
        subtitleLabel.accessibilityLabel = subtitlePrefix
        subtitleLabel.alpha = 1
    }

    // MARK: - Setups

    private func setupViews() {
        var disclosureConfiguration = UIButton.Configuration.plain()
        disclosureConfiguration.contentInsets = .zero
        disclosureButton.configuration = disclosureConfiguration
        disclosureButton.tintColor = .secondaryLabel
        disclosureButton.configurationUpdateHandler = { [weak self] button in
            let isExpanded = self?.disclosure == .expanded
            var configuration = button.configuration
            configuration?.image = UIImage(systemName: isExpanded ? "chevron.down" : "chevron.right")?.applyingSymbolConfiguration(.init(scale: .small))
            button.configuration = configuration
        }
        disclosureButton.addAction(UIAction(handler: { [weak self] _ in self?.toggleExpansion?() }), for: .touchUpInside)
        disclosureButton.frame = CGRect(x: 0, y: 0, width: Self.disclosureWidth, height: 44)

        typeImageView.contentMode = .scaleAspectFit
        typeImageView.adjustsImageSizeForAccessibilityContentSizeCategory = true

        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        titleLabel.setContentHuggingPriority(.required, for: .vertical)
        titleLabel.setContentCompressionResistancePriority(.required, for: .vertical)

        subtitleLabel.font = .preferredFont(forTextStyle: .body)
        subtitleLabel.adjustsFontForContentSizeCategory = true
        subtitleLabel.textColor = .systemGray
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.setContentHuggingPriority(.required, for: .horizontal)
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subtitleLabel.setContentCompressionResistancePriority(.required, for: .vertical)

        tagCircles.isHidden = true
        tagCircles.isAccessibilityElement = false
        tagCircles.setContentHuggingPriority(.required, for: .horizontal)
        tagCircles.setContentCompressionResistancePriority(.required, for: .horizontal)

        noteIcon.isHidden = true
        noteIcon.isAccessibilityElement = false
        noteIcon.contentMode = .scaleAspectFit
        noteIcon.setContentHuggingPriority(.required, for: .horizontal)
        noteIcon.setContentCompressionResistancePriority(.required, for: .horizontal)

        subtitleStackView.axis = .horizontal
        subtitleStackView.alignment = .center
        subtitleStackView.spacing = 5
        subtitleStackView.addArrangedSubview(subtitleLabel)
        subtitleStackView.addArrangedSubview(tagCircles)
        subtitleStackView.addArrangedSubview(noteIcon)

        fileView.contentInsets = UIEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        fileView.isHidden = true
        accessoryImageView.contentMode = .scaleAspectFit
        accessoryImageView.image = Asset.Images.Attachments.listLink.image

        for view in [typeImageView, labelsContainer, titleLabel, subtitleStackView, accessoryContainer, fileView, accessoryImageView] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        labelsContainer.addSubview(titleLabel)
        labelsContainer.addSubview(subtitleStackView)
        accessoryContainer.addSubview(accessoryImageView)
        accessoryContainer.addSubview(fileView)
        accessoryButton.translatesAutoresizingMaskIntoConstraints = false
        accessoryButton.isHidden = true
        accessoryButton.isAccessibilityElement = false
        accessoryButton.addAction(UIAction { [weak self] _ in
            self?.openAccessory?()
        }, for: .touchUpInside)
        accessoryContainer.addSubview(accessoryButton)
        contentView.addSubview(typeImageView)
        contentView.addSubview(labelsContainer)
        contentView.addSubview(accessoryContainer)

        iconLeading = typeImageView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: Self.iconLeadingInset)
        accessoryContainerTrailing = contentView.trailingAnchor.constraint(equalTo: accessoryContainer.trailingAnchor)
        // The labels end at the subtitle's baseline, or the title's when the subtitle isn't shown.
        labelsBottom = labelsContainer.bottomAnchor.constraint(equalTo: subtitleLabel.lastBaselineAnchor)
        labelsBottomWithoutSubtitle = labelsContainer.bottomAnchor.constraint(equalTo: titleLabel.lastBaselineAnchor)
        let minimumHeight = contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        minimumHeight.priority = .init(999)

        NSLayoutConstraint.activate([
            iconLeading,
            typeImageView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            typeImageView.widthAnchor.constraint(equalToConstant: 28),
            typeImageView.heightAnchor.constraint(equalToConstant: 28),
            labelsContainer.leadingAnchor.constraint(equalTo: typeImageView.trailingAnchor, constant: 16),
            labelsContainer.topAnchor.constraint(equalTo: contentView.topAnchor, constant: Self.verticalInset),
            contentView.bottomAnchor.constraint(equalTo: labelsContainer.bottomAnchor, constant: Self.verticalInset),
            minimumHeight,
            titleLabel.topAnchor.constraint(equalTo: labelsContainer.topAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: labelsContainer.leadingAnchor),
            labelsContainer.trailingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor),
            subtitleStackView.leadingAnchor.constraint(equalTo: labelsContainer.leadingAnchor),
            labelsContainer.trailingAnchor.constraint(greaterThanOrEqualTo: subtitleStackView.trailingAnchor),
            subtitleStackView.topAnchor.constraint(greaterThanOrEqualTo: titleLabel.bottomAnchor),
            subtitleLabel.firstBaselineAnchor.constraint(equalTo: titleLabel.lastBaselineAnchor, constant: 24),
            labelsBottom,
            accessoryContainer.leadingAnchor.constraint(equalTo: labelsContainer.trailingAnchor),
            accessoryContainerTrailing,
            accessoryContainer.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            accessoryContainer.widthAnchor.constraint(equalToConstant: Self.accessorySize),
            accessoryContainer.heightAnchor.constraint(equalToConstant: Self.accessorySize),
            fileView.leadingAnchor.constraint(equalTo: accessoryContainer.leadingAnchor),
            fileView.trailingAnchor.constraint(equalTo: accessoryContainer.trailingAnchor),
            fileView.topAnchor.constraint(equalTo: accessoryContainer.topAnchor),
            fileView.bottomAnchor.constraint(equalTo: accessoryContainer.bottomAnchor),
            accessoryButton.leadingAnchor.constraint(equalTo: accessoryContainer.leadingAnchor),
            accessoryButton.trailingAnchor.constraint(equalTo: accessoryContainer.trailingAnchor),
            accessoryButton.topAnchor.constraint(equalTo: accessoryContainer.topAnchor),
            accessoryButton.bottomAnchor.constraint(equalTo: accessoryContainer.bottomAnchor),
            accessoryImageView.centerXAnchor.constraint(equalTo: accessoryContainer.centerXAnchor),
            accessoryImageView.centerYAnchor.constraint(equalTo: accessoryContainer.centerYAnchor),
            // The separator starts where the title does, as in the rest of the list.
            separatorLayoutGuide.leadingAnchor.constraint(equalTo: labelsContainer.leadingAnchor)
        ])

        // The row is read as one element, with the disclosure button's action among its custom actions.
        isAccessibilityElement = true
    }
}
