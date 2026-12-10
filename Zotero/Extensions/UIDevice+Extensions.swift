//
//  UIDevice+Extensions.swift
//  Zotero
//
//  Created by Michal Rentka on 14/07/2020.
//  Copyright © 2020 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

extension UIDevice {
    fileprivate static let compactWidthLimit: CGFloat = 428
    /// Narrowest iPhone view with room for the reader sidebar beside the document.
    fileprivate static let readerSidebarColumnWidthLimit: CGFloat = 600

    /// Decides whether width of given size is "compact". Compact width means it's less or equal than a width of iPhone Max screen in portrait.
    /// - parameter size: Size of current view.
    /// - returns: `true` if view size is compact, `false` otherwise.
    func isCompactWidth(size: CGSize) -> Bool {
        return size.width <= UIDevice.compactWidthLimit
    }
}

extension UITraitCollection {
    /// Decides whether a reader's sidebar covers the document instead of sitting beside it. On iPhone the sidebar sits beside the
    /// document only where there's room for both, like on the inner screen of iPhone Duo or an iPhone in landscape; elsewhere, like on
    /// the outer screen of iPhone Duo, it covers the document.
    /// - parameter size: Size of current view.
    /// - returns: `true` if the sidebar covers the document, `false` if the document moves aside for it.
    func isCompactReaderWidth(size: CGSize) -> Bool {
        if userInterfaceIdiom == .phone {
            return size.width < UIDevice.readerSidebarColumnWidthLimit
        }
        return size.width <= UIDevice.compactWidthLimit
    }
}
