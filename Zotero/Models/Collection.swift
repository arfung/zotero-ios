//
//  Collection.swift
//  Zotero
//
//  Created by Michal Rentka on 19/03/2019.
//  Copyright © 2019 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation
import UIKit

import RealmSwift

struct Collection: Identifiable, Equatable, Hashable {
    let identifier: CollectionIdentifier
    let name: String
    var itemCount: Int
    let isAvailable: Bool
    let showsInCarPlay: Bool

    var id: CollectionIdentifier {
        return identifier
    }

    var iconName: String {
        switch identifier {
        case .collection:
            return Asset.Images.Cells.collection.name

        case .search:
            return Asset.Images.Cells.document.name

        case .custom(let type):
            switch type {
            case .all, .publications:
                return Asset.Images.Cells.document.name

            case .unfiled:
                return Asset.Images.Cells.unfiled.name

            case .recentlyRead:
                return Asset.Images.Cells.collectionRecent.name

            case .trash:
                return itemCount == 0 ? Asset.Images.Cells.trashEmpty.name : Asset.Images.Cells.trash.name
            }
        }
    }

    /// The icon of a collection, where there's no `Collection` to ask.
    static var folderIcon: UIImage? {
        guard #available(iOS 26.0.0, *) else { return Asset.Images.Cells.collection.image }
        return UIImage.sidebarSymbol(named: "folder")
    }

    /// The icon in the collections sidebar. With Liquid Glass it's an SF Symbol, like in the system's sidebars.
    var iconImage: UIImage? {
        guard #available(iOS 26.0.0, *) else { return UIImage(named: iconName) }
        return UIImage.sidebarSymbol(named: symbolName)
    }

    private var symbolName: String {
        switch identifier {
        case .collection:
            return "folder"

        case .search:
            return "doc.text.magnifyingglass"

        case .custom(let type):
            switch type {
            case .all, .publications:
                return "doc.text"

            case .unfiled:
                return "questionmark.folder"

            case .recentlyRead:
                return "clock"

            case .trash:
                return "trash"
            }
        }
    }

    init(object: RCollection, itemCount: Int = 0, isAvailable: Bool = true) {
        identifier = .collection(object.key)
        name = object.name
        self.itemCount = itemCount
        self.isAvailable = isAvailable
        showsInCarPlay = object.showsInCarPlay
    }

    init(object: RSearch) {
        identifier = .search(object.key)
        name = object.name
        itemCount = 0
        isAvailable = true
        showsInCarPlay = false
    }

    init(custom type: CollectionIdentifier.CustomType, itemCount: Int = 0) {
        self.itemCount = itemCount
        identifier = .custom(type)
        isAvailable = true
        showsInCarPlay = false

        switch type {
        case .all:
            name = L10n.Collections.allItems

        case .recentlyRead:
            name = L10n.Collections.recentlyRead

        case .publications:
            name = L10n.Collections.myPublications

        case .trash:
            name = L10n.Collections.trash

        case .unfiled:
            name = L10n.Collections.unfiled
        }
    }

    private init(identifier: CollectionIdentifier, name: String, itemCount: Int, isAvailable: Bool, showsInCarPlay: Bool) {
        self.identifier = identifier
        self.name = name
        self.itemCount = itemCount
        self.isAvailable = isAvailable
        self.showsInCarPlay = showsInCarPlay
    }

    func isCustom(type: CollectionIdentifier.CustomType) -> Bool {
        switch identifier {
        case .custom(let customType):
            return type == customType

        case .collection, .search:
            return false
        }
    }

    var isCollection: Bool {
        switch identifier {
        case .collection:
            return true

        case .custom, .search:
            return false
        }
    }

    func copy(with itemCount: Int) -> Collection {
        return Collection(identifier: identifier, name: name, itemCount: itemCount, isAvailable: isAvailable, showsInCarPlay: showsInCarPlay)
    }
}

extension UIImage {
    /// An SF Symbol centered in a square the size of the sidebar's icons, so that the titles beside them line up whatever the symbol's width.
    static func sidebarSymbol(named name: String) -> UIImage? {
        guard let symbol = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: 20)) else { return nil }
        let side: CGFloat = 28
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
            symbol.draw(at: CGPoint(x: (side - symbol.size.width) / 2, y: (side - symbol.size.height) / 2))
        }
        return image.withRenderingMode(.alwaysTemplate)
    }

    /// The icon of a library in the collections sidebar: an SF Symbol with Liquid Glass, Zotero's own before.
    static func libraryIcon(readOnly: Bool = false, archived: Bool = false) -> UIImage {
        if #available(iOS 26.0.0, *), let image = sidebarSymbol(named: archived ? "archivebox" : (readOnly ? "lock" : "books.vertical")) {
            return image
        }
        return archived ? Asset.Images.Cells.libraryArchived.image : (readOnly ? Asset.Images.Cells.libraryReadonly.image : Asset.Images.Cells.library.image)
    }
}
