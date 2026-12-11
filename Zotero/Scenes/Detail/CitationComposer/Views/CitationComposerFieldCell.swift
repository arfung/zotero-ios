//
//  CitationComposerFieldCell.swift
//  Zotero
//
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

/// A list row with a text field, optionally after a menu button, e.g. the locator's label and value.
final class CitationComposerFieldCell: UICollectionViewListCell {
    private weak var menuButton: UIButton!
    private(set) weak var textField: UITextField!
    private var textChanged: ((String) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)

        let menuButton = UIButton(configuration: .plain())
        menuButton.showsMenuAsPrimaryAction = true
        menuButton.configuration?.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0)
        menuButton.configuration?.imagePlacement = .trailing
        menuButton.configuration?.imagePadding = 4
        menuButton.configuration?.image = UIImage(systemName: "chevron.up.chevron.down", withConfiguration: UIImage.SymbolConfiguration(textStyle: .footnote))
        menuButton.setContentHuggingPriority(.required, for: .horizontal)
        menuButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        let textField = UITextField()
        textField.font = .preferredFont(forTextStyle: .body)
        textField.adjustsFontForContentSizeCategory = true
        textField.autocorrectionType = .no
        textField.clearButtonMode = .whileEditing
        textField.returnKeyType = .done
        textField.addTarget(self, action: #selector(editingChanged), for: .editingChanged)
        textField.addTarget(self, action: #selector(returnPressed), for: .editingDidEndOnExit)

        let stackView = UIStackView(arrangedSubviews: [menuButton, textField])
        stackView.translatesAutoresizingMaskIntoConstraints = false
        stackView.spacing = 12
        stackView.alignment = .center
        contentView.addSubview(stackView)

        NSLayoutConstraint.activate([
            stackView.topAnchor.constraint(equalTo: contentView.layoutMarginsGuide.topAnchor),
            stackView.bottomAnchor.constraint(equalTo: contentView.layoutMarginsGuide.bottomAnchor),
            stackView.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            stackView.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
            textField.heightAnchor.constraint(greaterThanOrEqualToConstant: 28)
        ])

        self.menuButton = menuButton
        self.textField = textField
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(text: String, placeholder: String, menuTitle: String? = nil, menu: UIMenu? = nil, textChanged: @escaping (String) -> Void) {
        self.textChanged = textChanged
        if textField.text != text {
            textField.text = text
        }
        textField.placeholder = placeholder
        menuButton.isHidden = menu == nil
        menuButton.menu = menu
        if let menuTitle {
            var title = AttributedString(menuTitle)
            title.font = .preferredFont(forTextStyle: .body)
            menuButton.configuration?.attributedTitle = title
        }
    }

    @objc private func editingChanged() {
        textChanged?(textField.text ?? "")
    }

    @objc private func returnPressed() {
        textField.resignFirstResponder()
    }
}
