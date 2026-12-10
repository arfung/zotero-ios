//
//  ItemDetailLayout.swift
//  Zotero
//
//  Created by Michal Rentka on 03/11/2020.
//  Copyright © 2020 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

struct ItemDetailLayout {
    static let lineHeight: CGFloat = 22
    /// One physical pixel on the display with the given traits.
    static func separatorHeight(in traitCollection: UITraitCollection) -> CGFloat {
        return 1 / traitCollection.displayScale
    }

    static func minCellHeight(in traitCollection: UITraitCollection) -> CGFloat {
        return 44 - separatorHeight(in: traitCollection)
    }
    static let sectionHeaderHeight: CGFloat = 44
    static let horizontalInset: CGFloat = 16
    static let iconWidth: CGFloat = 28

    static func insets(for section: ItemDetailCollectionViewHandler.Section, isEditing: Bool, isFirstRow: Bool, isLastRow: Bool, traitCollection: UITraitCollection) -> UIEdgeInsets {
        let top: CGFloat
        let bottom: CGFloat

        switch section {
        case .type:
            if isEditing {
                top = 15
                bottom = 15
            } else {
                top = 20
                bottom = 11
            }

        case .dates:
            if isEditing {
                top = 15
                bottom = 15
            } else {
                top = 10
                bottom = isLastRow ? 20 : 10
            }

        case .creators:
            if isEditing {
                top = isLastRow ? 2 : 15
                bottom = isLastRow ? 2 : 15
            } else {
                top = 10
                bottom = 11
            }

        case .fields:
            top = isEditing ? 15 : 10
            bottom = isEditing ? 15 : 11

        case .abstract:
            top = 15
            bottom = 15

        case .attachments, .notes, .tags, .collections:
            top = isLastRow ? 2 : 15
            bottom = isLastRow ? 2 : 15

        case .title:
            top = 43 + separatorHeight(in: traitCollection)
            bottom = 7 + separatorHeight(in: traitCollection)
        }

        return UIEdgeInsets(top: top, left: horizontalInset, bottom: bottom, right: horizontalInset)
    }
}
