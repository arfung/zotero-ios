//
//  ItemAction.swift
//  Zotero
//
//  Created by Michal Rentka on 03.03.2021.
//  Copyright © 2021 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

struct ItemAction {
    enum Kind {
        case addToCollection
        case delete
        case duplicate
        case removeFromCollection
        case restore
        case trash
        case sort
        case filter
        case createParent
        case retrieveMetadata
        case copyCitation
        case copyBibliography
        case citeWithPage
        case createBibliography
        case share
        case download
        case removeDownload
        case debugReader
        case removeFromRecentlyRead
        case getStructuredText
        case export
        case copyNotes
        case generateReport
    }

    private enum Image {
        case system(String)
        case asset(String)
    }

    let type: Kind
    let title: String
    private let _image: Image
    var image: UIImage? {
        switch self._image {
        case .asset(let name):
            return UIImage(named: name)?.withRenderingMode(.alwaysTemplate)

        case .system(let name):
            return UIImage(systemName: name)?.withRenderingMode(.alwaysTemplate)
        }
    }
    var isDestructive: Bool {
        switch self.type {
        case .delete, .trash, .removeFromRecentlyRead:
            return true

        case .addToCollection, .duplicate, .removeFromCollection, .restore, .sort, .filter, .createParent, .retrieveMetadata, .copyCitation, .copyBibliography, .citeWithPage, .createBibliography, .share, .download, .removeDownload, .debugReader, .getStructuredText,
             .export, .copyNotes, .generateReport:
            return false
        }
    }

    init(type: Kind) {
        self.type = type

        switch type {
        case .addToCollection:
            self.title = L10n.Items.Action.addToCollection
            self._image = .system("folder.badge.plus")

        case .delete:
            self.title = L10n.delete
            if #available(iOS 26.0.0, *) {
                self._image = .system("xmark.bin")
            } else {
                self._image = .asset(Asset.Images.emptyTrash.name)
            }

        case .duplicate:
            self.title = L10n.Items.Action.duplicate
            self._image = .system("square.on.square")

        case .removeFromCollection:
            self.title = L10n.Items.Action.removeFromCollection
            self._image = .system("folder.badge.minus")

        case .restore:
            self.title = L10n.restore
            if #available(iOS 26.0.0, *) {
                self._image = .system("arrow.uturn.backward")
            } else {
                self._image = .asset(Asset.Images.restoreTrash.name)
            }

        case .trash:
            self.title = L10n.moveToTrash
            self._image = .system("trash")

        case .createParent:
            self.title = L10n.Items.Action.createParent
            self._image = .system("plus")

        case .retrieveMetadata:
            self.title = L10n.Items.Action.retrieveMetadata
            self._image = .system("sparkle.magnifyingglass")

        case .sort:
            self.title = ""
            self._image = .system("arrow.up.arrow.down")

        case .filter:
            self.title = ""
            self._image = .system("")

        case .copyCitation:
            self.title = L10n.Citation.copyCitation
            self._image = .system("doc.on.doc")

        case .copyBibliography:
            // Like desktop, when Quick Copy is set to an export format, Copy Bibliography copies in that format instead.
            if let label = QuickCopyFormat.exportFormatLabel {
                self.title = L10n.Export.copyAs(label)
            } else {
                self.title = L10n.Citation.copyBibliography
            }
            self._image = .system("doc.on.doc")

        case .citeWithPage:
            self.title = L10n.Citation.citeWithPage
            self._image = .system("number")

        case .createBibliography:
            self.title = L10n.Citation.createBibliographyMenu
            self._image = .system("list.bullet.rectangle")

        case .share:
            self.title = L10n.share
            self._image = .system("square.and.arrow.up")

        case .download:
            self.title = L10n.Items.Action.download
            self._image = .system("arrow.down.circle")

        case .removeDownload:
            self.title = L10n.Items.Action.removeDownload
            self._image = .system("arrow.down.circle.dotted")

        case .debugReader:
            self.title = "Debug Reader"
            self._image = .system("ladybug")

        case .removeFromRecentlyRead:
            self.title = L10n.Items.Action.removeFromRecentlyRead
            self._image = .system("folder.badge.minus")

        case .getStructuredText:
            self.title = "Get Structured Text"
            self._image = .system("text.document")

        case .export:
            self.title = L10n.Export.menu
            self._image = .system("square.and.arrow.up.on.square")

        case .copyNotes:
            self.title = L10n.Export.copyNote
            self._image = .system("doc.on.doc")

        case .generateReport:
            self.title = L10n.Report.menu
            self._image = .system("doc.text.magnifyingglass")
        }
    }
}

extension ItemAction {
    /// Commands that menus group under Cite.
    static let citationKinds: Set<Kind> = [.copyCitation, .copyBibliography, .citeWithPage, .createBibliography, .generateReport, .export]

    /// Commands of the Cite submenu, in order. When Quick Copy is set to an export format, Copy Citation isn't offered, as on desktop.
    static var citeMenuKinds: [Kind] {
        var kinds: [Kind] = [.copyCitation, .copyBibliography, .citeWithPage, .createBibliography, .generateReport, .export]
        if QuickCopyFormat.exportFormatLabel != nil {
            kinds.removeFirst()
        }
        return kinds
    }

    /// The Cite submenu of item and reader menus.
    static func citeMenu(children: [UIMenuElement]) -> UIMenu {
        return UIMenu(title: L10n.Citation.cite, image: UIImage(systemName: "quote.opening"), children: children)
    }
}

extension ItemAction {
    /// The Cite submenu with a handler for each command, for menus that aren't built from item actions, like the readers'.
    /// - parameter includesExport: Whether it offers Export… and Generate Report…, which the readers leave out.
    static func citeMenu(includesExport: Bool = false, handler: @escaping (Kind) -> Void) -> UIMenu {
        let kinds = citeMenuKinds.filter({ includesExport || ($0 != .export && $0 != .generateReport) })
        return citeMenu(children: kinds.map({ kind in
            let action = ItemAction(type: kind)
            return UIAction(title: action.title, image: action.image) { _ in handler(kind) }
        }))
    }
}
