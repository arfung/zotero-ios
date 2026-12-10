//
//  PDFReaderLayout.swift
//  Zotero
//
//  Created by Michal Rentka on 11/11/2020.
//  Copyright © 2020 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

struct PDFReaderLayout {
    // Sidebar
    static let cellSeparatorHeight: CGFloat = 13
    static let cellSelectionLineWidth: CGFloat = 3
    static let searchBarVerticalInset: CGFloat = 16

    /// Width of the reader sidebar in a view of the given width. Where the sidebar covers the document, like on a narrow iPhone screen, it
    /// covers the whole view. Beside the document it's a column like the sidebar of a split view: as wide as the iPad sidebar, or about a
    /// third of the view where that's narrower, like on the inner screen of iPhone Duo in portrait.
    static func sidebarWidth(forViewWidth width: CGFloat, traitCollection: UITraitCollection) -> CGFloat {
        if traitCollection.userInterfaceIdiom == .pad {
            return sidebarColumnWidth
        }
        if traitCollection.isCompactReaderWidth(size: CGSize(width: width, height: 0)) {
            return width
        }
        return min(sidebarColumnWidth, max(minSidebarColumnWidth, (width / 3).rounded()))
    }

    static let sidebarColumnWidth: CGFloat = 320
    private static let minSidebarColumnWidth: CGFloat = 260

    // Annotation
    static let annotationLayout = AnnotationViewLayout(type: .cell)
}
