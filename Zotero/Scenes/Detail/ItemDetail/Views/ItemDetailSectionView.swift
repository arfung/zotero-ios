//
//  ItemDetailSectionView.swift
//  Zotero
//
//  Created by Michal Rentka on 10/02/2020.
//  Copyright © 2020 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

final class ItemDetailSectionView: UICollectionReusableView {
    @IBOutlet private weak var titleLabel: UILabel!
    @IBOutlet private weak var topSeparator: UIView!
    @IBOutlet private weak var topSeparatorHeight: NSLayoutConstraint!
    @IBOutlet private weak var bottomSeparator: UIView!
    @IBOutlet private weak var bottomSeparatorHeight: NSLayoutConstraint!

    override func awakeFromNib() {
        super.awakeFromNib()

        setPixelLength(of: topSeparatorHeight)
        setPixelLength(of: bottomSeparatorHeight)
        
        let separatorColor = UIColor(dynamicProvider: { traitCollection -> UIColor in
            traitCollection.userInterfaceStyle == .light ? .opaqueSeparator : Asset.Colors.itemDetailDarkSeparator.color
        })
        self.bottomSeparator.backgroundColor = separatorColor
        self.topSeparator.backgroundColor = separatorColor
    }

    func setup(with title: String) {
        self.titleLabel.text = title
    }
}
