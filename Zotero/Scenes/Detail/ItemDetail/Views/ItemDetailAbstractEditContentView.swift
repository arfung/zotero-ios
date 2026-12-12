//
//  ItemDetailAbstractEditContentView.swift
//  Zotero
//
//  Created by Michal Rentka on 04.08.2022.
//  Copyright © 2022 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

class ItemDetailAbstractEditContentView: UIView {
    @IBOutlet private weak var titleLabel: UILabel!
    @IBOutlet private weak var contentTextView: UITextView!
    @IBOutlet private weak var titleTop: NSLayoutConstraint!
    @IBOutlet private weak var titleToContent: NSLayoutConstraint!
    @IBOutlet private weak var contentBottom: NSLayoutConstraint!

    private static let textViewTapAreaOffset: CGFloat = 8

    var textChanged: ((String) -> Void)?

    override func awakeFromNib() {
        super.awakeFromNib()

        let titleFont = UIFont.preferredFont(for: .headline, weight: .regular)
        self.titleLabel.font = titleFont
        self.titleTop.constant = -(titleFont.ascender - titleFont.capHeight)
        let contentFont = UIFont.preferredFont(forTextStyle: .body)
        self.titleToContent.constant = contentFont.ascender - (ItemDetailLayout.lineHeight - contentFont.capHeight) - ItemDetailAbstractEditContentView.textViewTapAreaOffset
        let updateContentBottom = { [weak self] in
            guard let self else { return }
            contentBottom.constant = contentFont.descender - ItemDetailLayout.separatorHeight(in: traitCollection) - 1 - ItemDetailAbstractEditContentView.textViewTapAreaOffset
        }
        updateContentBottom()
        onDisplayScaleChange(updateContentBottom)

        self.contentTextView.delegate = self
        self.contentTextView.isScrollEnabled = false
        self.contentTextView.textContainerInset = UIEdgeInsets(top: ItemDetailAbstractEditContentView.textViewTapAreaOffset, left: 0, bottom: ItemDetailAbstractEditContentView.textViewTapAreaOffset, right: 0)
        self.contentTextView.textContainer.lineFragmentPadding = 0
    }

    func setup(with abstract: String) {
        // Setting the same text while it's being edited would move the cursor to the end and drop any marked text of an input method.
        if contentTextView.isFirstResponder && contentTextView.text == abstract { return }
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.alignment = .justified
        paragraphStyle.minimumLineHeight = ItemDetailLayout.lineHeight
        paragraphStyle.maximumLineHeight = ItemDetailLayout.lineHeight

        let attributes: [NSAttributedString.Key: Any] = [.paragraphStyle: paragraphStyle,
                                                         .font: UIFont.preferredFont(forTextStyle: .body),
                                                         .foregroundColor: UIColor.label]
        let attributedText = NSAttributedString(string: abstract, attributes: attributes)

        self.contentTextView.attributedText = attributedText
    }
}

extension ItemDetailAbstractEditContentView: UITextViewDelegate {
    func textViewDidChange(_ textView: UITextView) {
        self.textChanged?(textView.text)
    }
}
