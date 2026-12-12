//
//  MainMenu.swift
//  Zotero
//
//  The menu bar of iPadOS (and the shortcuts shown when the Command key is held), modeled on the menus of Zotero for desktop.
//
//  Each command sends one of the `MainMenuActions` selectors. View controllers implement the ones which apply to them and decide in
//  `canPerformAction(_:withSender:)` whether they're available and in `validate(_:)` how they're shown. Commands go up the responder chain
//  from the first responder as usual. Where that chain doesn't reach the screen which handles a command (nothing is focused, or the focus is
//  in a column of the split view other than the one with the screen), the window finds it in the visible screens; see `MainMenuRouter`.
//

import UIKit

import CocoaLumberjackSwift

/// Actions of the commands in the menu bar. The methods are optional, a view controller implements the ones it handles.
@objc protocol MainMenuActions {
    // Application
    @objc optional func zoteroShowAbout(_ sender: Any?)
    @objc optional func zoteroShowSettings(_ sender: Any?)

    // File
    @objc optional func zoteroNewItem(_ sender: Any?)
    @objc optional func zoteroAddByIdentifier(_ sender: Any?)
    @objc optional func zoteroScanBarcode(_ sender: Any?)
    @objc optional func zoteroNewNote(_ sender: Any?)
    @objc optional func zoteroAddFile(_ sender: Any?)
    @objc optional func zoteroNewCollection(_ sender: Any?)
    @objc optional func zoteroNewSubcollection(_ sender: Any?)
    @objc optional func zoteroCreateBibliographyFromItems(_ sender: Any?)
    @objc optional func zoteroCreateBibliographyFromCollection(_ sender: Any?)
    @objc optional func zoteroGenerateReportFromItems(_ sender: Any?)
    @objc optional func zoteroGenerateReportFromCollection(_ sender: Any?)
    @objc optional func zoteroExportItems(_ sender: Any?)
    @objc optional func zoteroExportCollection(_ sender: Any?)
    @objc optional func zoteroExportLibrary(_ sender: Any?)
    @objc optional func zoteroExportPdf(_ sender: Any?)
    @objc optional func zoteroExportAnnotatedPdf(_ sender: Any?)

    // Edit
    @objc optional func zoteroCopyCitation(_ sender: Any?)
    @objc optional func zoteroCopyBibliography(_ sender: Any?)
    @objc optional func zoteroMoveToTrash(_ sender: Any?)
    @objc optional func zoteroAdvancedSearch(_ sender: Any?)

    // View
    @objc optional func zoteroSortItems(_ sender: Any?)
    @objc optional func zoteroToggleSubcollectionItems(_ sender: Any?)
    @objc optional func zoteroToggleDownloadedFilesFilter(_ sender: Any?)
    @objc optional func zoteroExpandAllCollections(_ sender: Any?)
    @objc optional func zoteroCollapseAllCollections(_ sender: Any?)
    @objc optional func zoteroZoomIn(_ sender: Any?)
    @objc optional func zoteroZoomOut(_ sender: Any?)
    @objc optional func zoteroResetZoom(_ sender: Any?)
    @objc optional func zoteroSetReaderSetting(_ sender: Any?)
    @objc optional func zoteroToggleAnnotationToolbar(_ sender: Any?)
    @objc optional func zoteroToggleReadingMode(_ sender: Any?)
    @objc optional func zoteroToggleReadAloud(_ sender: Any?)

    // Go
    @objc optional func zoteroGoBack(_ sender: Any?)
    @objc optional func zoteroGoForward(_ sender: Any?)
    @objc optional func zoteroPreviousPage(_ sender: Any?)
    @objc optional func zoteroNextPage(_ sender: Any?)
    @objc optional func zoteroFirstPage(_ sender: Any?)
    @objc optional func zoteroLastPage(_ sender: Any?)
    @objc optional func zoteroGoToPage(_ sender: Any?)
    @objc optional func zoteroShowLibrary(_ sender: Any?)

    // Item
    @objc optional func zoteroToggleItemEditing(_ sender: Any?)
    @objc optional func zoteroAddToCollection(_ sender: Any?)
    @objc optional func zoteroRemoveFromCollection(_ sender: Any?)
    @objc optional func zoteroRemoveFromRecentlyRead(_ sender: Any?)
    @objc optional func zoteroDuplicateItem(_ sender: Any?)
    @objc optional func zoteroCreateParentItem(_ sender: Any?)
    @objc optional func zoteroRetrieveMetadata(_ sender: Any?)
    @objc optional func zoteroDownloadFiles(_ sender: Any?)
    @objc optional func zoteroRemoveDownloadedFiles(_ sender: Any?)
    @objc optional func zoteroRestoreToLibrary(_ sender: Any?)
    /// Property list: position of the colored tag, from 0.
    @objc optional func zoteroToggleColoredTag(_ sender: Any?)
    @objc optional func zoteroRemoveColoredTags(_ sender: Any?)
    @objc optional func zoteroEmptyTrash(_ sender: Any?)

    // Tools
    @objc optional func zoteroSync(_ sender: Any?)
    @objc optional func zoteroDownloadCollectionFiles(_ sender: Any?)
    @objc optional func zoteroRemoveCollectionDownloads(_ sender: Any?)
    @objc optional func zoteroToggleDebugLogging(_ sender: Any?)
    @objc optional func zoteroCancelDebugLogging(_ sender: Any?)

    // Help
    @objc optional func zoteroOpenDocumentation(_ sender: Any?)
    @objc optional func zoteroOpenTroubleshooting(_ sender: Any?)
    @objc optional func zoteroOpenForums(_ sender: Any?)
}

enum MainMenu {
    private typealias Actions = MainMenuActions

    static let goIdentifier = UIMenu.Identifier("org.zotero.menu.go")
    static let itemIdentifier = UIMenu.Identifier("org.zotero.menu.item")
    static let toolsIdentifier = UIMenu.Identifier("org.zotero.menu.tools")

    /// Commands which apply to the whole app rather than to the screen in front, so they're found also behind presented screens.
    static let appActions: Set<Selector> = [
        #selector(Actions.zoteroShowSettings(_:)),
        #selector(Actions.zoteroShowAbout(_:)),
        #selector(Actions.zoteroSync(_:)),
        #selector(Actions.zoteroToggleDebugLogging(_:)),
        #selector(Actions.zoteroCancelDebugLogging(_:))
    ]

    /// Commands whose shortcuts also edit text, so they're unavailable while text is edited.
    static let textEditingConflicts: Set<Selector> = [
        #selector(Actions.zoteroMoveToTrash(_:)),
        #selector(Actions.zoteroFirstPage(_:)),
        #selector(Actions.zoteroLastPage(_:)),
        #selector(Actions.zoteroPreviousPage(_:)),
        #selector(Actions.zoteroNextPage(_:)),
        #selector(Actions.zoteroToggleColoredTag(_:)),
        #selector(Actions.zoteroRemoveColoredTags(_:))
    ]

    /// Whether the first responder is a field or a view where text is typed.
    static var isEditingText: Bool {
        return FirstResponderFinder.find() is UITextInput
    }

    /// Selectors of the system menu: Close closes the document in the reader rather than the window, Show Sidebar shows the collections
    /// or the sidebar of the reader, Show Inspector shows the item pane, Undo and Redo undo changes of annotations.
    static let performClose = NSSelectorFromString("performClose:")
    static let undo = NSSelectorFromString("undo:")
    static let redo = NSSelectorFromString("redo:")
    private static var systemActions: Set<Selector> {
        var actions: Set<Selector> = [performClose, undo, redo, #selector(UIResponder.toggleSidebar(_:))]
        if #available(iOS 26.0, *) {
            actions.insert(#selector(UIResponder.toggleInspector(_:)))
        }
        return actions
    }

    /// Every selector sent by a command of this menu, see `MainMenuRouter`.
    private(set) static var actions: Set<Selector> = []

    // MARK: - Property lists of parameterized commands

    /// Property list of a sort command: the raw value of `ItemsSortType.Field`, or one of these for the order.
    static let sortAscending = "ascending"
    static let sortDescending = "descending"

    /// Property list of a reader setting command: `[readerSettingKey: <kind>, readerSettingValue: <raw value>]`.
    static let readerSettingKey = "setting"
    static let readerSettingValue = "value"

    enum ReaderSetting: String {
        case appearance, pageFitting, pageMode, pageSpreads, scrollDirection, pageTransition
    }

    static func readerSetting(from sender: Any?) -> (ReaderSetting, UInt)? {
        guard let list = (sender as? UICommand)?.propertyList as? [String: Any],
              let kind = (list[readerSettingKey] as? String).flatMap(ReaderSetting.init),
              let value = list[readerSettingValue] as? UInt
        else { return nil }
        return (kind, value)
    }

    // MARK: - Building

    static func build(with builder: UIMenuBuilder) {
        // The sizes of text don't apply to these screens, and Command-Plus and Command-Minus zoom instead.
        builder.remove(menu: .textSize)

        var usedShortcuts = existingShortcuts(in: builder.menu(for: .root))
        // Commands of the system menu which the screens handle too.
        var actions: Set<Selector> = systemActions

        func command(_ title: String, _ action: Selector, propertyList: Any? = nil, image: String? = nil) -> UICommand {
            actions.insert(action)
            return UICommand(title: title, image: image.flatMap({ UIImage(systemName: $0) }), action: action, propertyList: propertyList)
        }

        /// Key command, or a plain command if the system menu already uses the shortcut.
        func keyCommand(_ title: String, _ action: Selector, input: String, modifiers: UIKeyModifierFlags = .command, image: String? = nil) -> UICommand {
            actions.insert(action)
            let shortcut = Shortcut(input: input, modifiers: modifiers)
            guard !usedShortcuts.contains(shortcut) else {
                DDLogWarn("MainMenu: shortcut of '\(title)' is taken by the system menu")
                return command(title, action, image: image)
            }
            usedShortcuts.insert(shortcut)
            let command = UIKeyCommand(title: title, image: image.flatMap({ UIImage(systemName: $0) }), action: action, input: input, modifierFlags: modifiers)
            // The shortcut goes to the command rather than to the system, e.g. Command-Plus to zooming rather than to the size of text.
            command.wantsPriorityOverSystemBehavior = true
            return command
        }

        /// Key command without modifiers, which doesn't take priority over typing.
        func plainKeyCommand(_ title: String, _ action: Selector, input: String, propertyList: Any? = nil) -> UICommand {
            actions.insert(action)
            let shortcut = Shortcut(input: input, modifiers: [])
            guard !usedShortcuts.contains(shortcut) else {
                return command(title, action, propertyList: propertyList)
            }
            usedShortcuts.insert(shortcut)
            return UIKeyCommand(title: title, action: action, input: input, modifierFlags: [], propertyList: propertyList)
        }

        func inline(_ children: [UIMenuElement], identifier: String? = nil) -> UIMenu {
            return UIMenu(title: "", identifier: identifier.flatMap({ UIMenu.Identifier("org.zotero.menu.\($0)") }), options: .displayInline, children: children)
        }

        // Application menu

        let about = inline([command(L10n.Menu.about, #selector(Actions.zoteroShowAbout(_:)))], identifier: "about")
        if builder.menu(for: .about) != nil {
            builder.replace(menu: .about, with: about)
        } else {
            builder.insertChild(about, atStartOfMenu: .application)
        }
        // The system's settings command opens the Settings app. These settings replace it, but not its shortcut: the system handles
        // Command-Comma itself, and opens the Settings app, before the app gets it.
        let settings = inline([command(L10n.Menu.settings, #selector(Actions.zoteroShowSettings(_:)))], identifier: "settings")
        if builder.menu(for: .preferences) != nil {
            builder.replace(menu: .preferences, with: settings)
        } else {
            builder.insertSibling(settings, afterMenu: about.identifier)
        }

        // File

        let newItems = inline([
            keyCommand(L10n.Menu.File.newItem, #selector(Actions.zoteroNewItem(_:)), input: "n", modifiers: [.command, .shift]),
            command(L10n.Menu.File.addByIdentifier, #selector(Actions.zoteroAddByIdentifier(_:))),
            command(L10n.Menu.File.scanBarcode, #selector(Actions.zoteroScanBarcode(_:))),
            keyCommand(L10n.Menu.File.newNote, #selector(Actions.zoteroNewNote(_:)), input: "o", modifiers: [.command, .shift]),
            command(L10n.Menu.File.addFile, #selector(Actions.zoteroAddFile(_:)))
        ], identifier: "file.new")
        let newCollections = inline([
            command(L10n.Menu.File.newCollection, #selector(Actions.zoteroNewCollection(_:))),
            command(L10n.Menu.File.newSubcollection, #selector(Actions.zoteroNewSubcollection(_:)))
        ])
        let export = inline([
            command(L10n.Menu.File.createBibliographyFromItems, #selector(Actions.zoteroCreateBibliographyFromItems(_:))),
            command(L10n.Menu.File.createBibliographyFromCollection, #selector(Actions.zoteroCreateBibliographyFromCollection(_:))),
            command(L10n.Report.itemsMenu, #selector(Actions.zoteroGenerateReportFromItems(_:))),
            command(L10n.Report.collectionMenu, #selector(Actions.zoteroGenerateReportFromCollection(_:))),
            command(L10n.Export.itemsMenu, #selector(Actions.zoteroExportItems(_:))),
            command(L10n.Export.collectionMenu, #selector(Actions.zoteroExportCollection(_:))),
            command(L10n.Export.libraryMenu, #selector(Actions.zoteroExportLibrary(_:))),
            command(L10n.Menu.File.exportPdf, #selector(Actions.zoteroExportPdf(_:))),
            command(L10n.Menu.File.exportAnnotatedPdf, #selector(Actions.zoteroExportAnnotatedPdf(_:)))
        ])
        builder.insertChild(newItems, atStartOfMenu: .file)
        builder.insertSibling(newCollections, afterMenu: newItems.identifier)
        builder.insertChild(export, atEndOfMenu: .file)

        // Edit

        let itemEditing = inline([
            keyCommand(L10n.Citation.copyCitation, #selector(Actions.zoteroCopyCitation(_:)), input: "a", modifiers: [.command, .shift]),
            keyCommand(L10n.Citation.copyBibliography, #selector(Actions.zoteroCopyBibliography(_:)), input: "c", modifiers: [.command, .shift]),
            keyCommand(L10n.moveToTrash, #selector(Actions.zoteroMoveToTrash(_:)), input: "\u{8}")
        ])
        if builder.menu(for: .standardEdit) != nil {
            builder.insertSibling(itemEditing, afterMenu: .standardEdit)
        } else {
            builder.insertChild(itemEditing, atEndOfMenu: .edit)
        }
        let advancedSearch = inline([
            keyCommand(L10n.Menu.Edit.advancedSearch, #selector(Actions.zoteroAdvancedSearch(_:)), input: "f", modifiers: [.command, .shift])
        ])
        if builder.menu(for: .find) != nil {
            builder.insertChild(advancedSearch, atEndOfMenu: .find)
        } else {
            builder.insertChild(advancedSearch, atEndOfMenu: .edit)
        }

        // View

        let sortFields = ItemsSortType.Field.allCases.map({ command($0.title, #selector(Actions.zoteroSortItems(_:)), propertyList: $0.rawValue) })
        let sortOrder = [
            command(L10n.Items.ascending, #selector(Actions.zoteroSortItems(_:)), propertyList: sortAscending),
            command(L10n.Items.descending, #selector(Actions.zoteroSortItems(_:)), propertyList: sortDescending)
        ]
        let library = inline([
            UIMenu(title: L10n.Items.sortBy, children: [inline(sortFields), inline(sortOrder)]),
            command(L10n.Settings.General.showSubcollectionsTitle, #selector(Actions.zoteroToggleSubcollectionItems(_:))),
            command(L10n.Menu.View.downloadedFilesOnly, #selector(Actions.zoteroToggleDownloadedFilesFilter(_:))),
            command(L10n.Menu.View.expandAllCollections, #selector(Actions.zoteroExpandAllCollections(_:))),
            command(L10n.Menu.View.collapseAllCollections, #selector(Actions.zoteroCollapseAllCollections(_:)))
        ])

        func settingCommands(_ kind: ReaderSetting, _ options: [(String, UInt)]) -> [UICommand] {
            return options.map({ title, value in
                command(title, #selector(Actions.zoteroSetReaderSetting(_:)), propertyList: [readerSettingKey: kind.rawValue, readerSettingValue: value])
            })
        }
        let zoom = inline([
            keyCommand(L10n.Menu.View.zoomIn, #selector(Actions.zoteroZoomIn(_:)), input: "+"),
            keyCommand(L10n.Menu.View.zoomOut, #selector(Actions.zoteroZoomOut(_:)), input: "-"),
            keyCommand(L10n.Reader.Settings.Zoom.reset, #selector(Actions.zoteroResetZoom(_:)), input: "0")
        ])
        let layout = inline([
            UIMenu(title: L10n.Pdf.Settings.PageFitting.title, children: settingCommands(.pageFitting, [
                (L10n.Pdf.Settings.PageFitting.fit, HtmlEpubSettings.PdfPageFitting.page.rawValue),
                (L10n.Pdf.Settings.PageFitting.fill, HtmlEpubSettings.PdfPageFitting.width.rawValue),
                (L10n.Pdf.Settings.PageFitting.automatic, HtmlEpubSettings.PdfPageFitting.automatic.rawValue)
            ])),
            UIMenu(title: L10n.Pdf.Settings.PageTransition.title, children: settingCommands(.pageTransition, [
                (L10n.Pdf.Settings.PageTransition.jump, HtmlEpubSettings.EpubPageTransition.jump.rawValue),
                (L10n.Pdf.Settings.PageTransition.continuous, HtmlEpubSettings.EpubPageTransition.continuous.rawValue)
            ])),
            UIMenu(title: L10n.Pdf.Settings.ScrollDirection.title, children: settingCommands(.scrollDirection, [
                (L10n.Pdf.Settings.ScrollDirection.vertical, HtmlEpubSettings.PdfScrollDirection.vertical.rawValue),
                (L10n.Pdf.Settings.ScrollDirection.horizontal, HtmlEpubSettings.PdfScrollDirection.horizontal.rawValue)
            ])),
            UIMenu(title: L10n.Pdf.Settings.PageMode.title, children: settingCommands(.pageMode, [
                (L10n.Pdf.Settings.PageMode.single, HtmlEpubSettings.PdfPageMode.single.rawValue),
                (L10n.Pdf.Settings.PageMode.double, HtmlEpubSettings.PdfPageMode.double.rawValue)
            ])),
            UIMenu(title: L10n.Pdf.Settings.PageSpreads.title, children: settingCommands(.pageSpreads, [
                (L10n.Pdf.Settings.PageSpreads.odd, 0),
                (L10n.Pdf.Settings.PageSpreads.even, 1)
            ])),
            UIMenu(title: L10n.Pdf.Settings.Appearance.title, children: settingCommands(.appearance, [
                (L10n.Pdf.Settings.Appearance.lightMode, ReaderSettings.Appearance.light.rawValue),
                (L10n.Pdf.Settings.Appearance.darkMode, ReaderSettings.Appearance.dark.rawValue),
                (L10n.Pdf.Settings.Appearance.sepiaMode, ReaderSettings.Appearance.sepia.rawValue),
                (L10n.Pdf.Settings.Appearance.auto, ReaderSettings.Appearance.automatic.rawValue)
            ]))
        ])
        let readerPanels = inline([
            command(L10n.Menu.View.showAnnotationToolbar, #selector(Actions.zoteroToggleAnnotationToolbar(_:))),
            command(L10n.Menu.View.readingMode, #selector(Actions.zoteroToggleReadingMode(_:))),
            command(L10n.Menu.View.readAloud, #selector(Actions.zoteroToggleReadAloud(_:)))
        ])
        for menu in [readerPanels, layout, zoom, library].reversed() {
            builder.insertChild(menu, atStartOfMenu: .view)
        }
        if #available(iOS 26.0, *), builder.command(for: #selector(UIResponder.toggleInspector(_:)), propertyList: nil) == nil {
            // The system menu has no inspector command here, so the item pane gets its own, after Show Sidebar.
            let itemPane = keyCommand(L10n.Menu.View.showItemPane, #selector(UIResponder.toggleInspector(_:)), input: "i", modifiers: [.command, .alternate])
            builder.insertChild(inline([itemPane]), atEndOfMenu: .view)
        }

        // Go

        let history = inline([
            keyCommand(L10n.back, #selector(Actions.zoteroGoBack(_:)), input: "["),
            keyCommand(L10n.forward, #selector(Actions.zoteroGoForward(_:)), input: "]")
        ])
        let pages = inline([
            keyCommand(L10n.Menu.Go.previousPage, #selector(Actions.zoteroPreviousPage(_:)), input: UIKeyCommand.inputUpArrow, modifiers: [.command, .alternate]),
            keyCommand(L10n.Menu.Go.nextPage, #selector(Actions.zoteroNextPage(_:)), input: UIKeyCommand.inputDownArrow, modifiers: [.command, .alternate]),
            keyCommand(L10n.Menu.Go.firstPage, #selector(Actions.zoteroFirstPage(_:)), input: UIKeyCommand.inputHome, modifiers: []),
            keyCommand(L10n.Menu.Go.lastPage, #selector(Actions.zoteroLastPage(_:)), input: UIKeyCommand.inputEnd, modifiers: []),
            keyCommand(L10n.Menu.Go.goToPage, #selector(Actions.zoteroGoToPage(_:)), input: "g", modifiers: [.command, .alternate])
        ])
        actions.insert(#selector(Actions.zoteroShowLibrary(_:)))
        let libraries = UIMenu(title: L10n.Menu.Go.libraries, options: .displayInline, children: [UIDeferredMenuElement.uncached({ completion in
            completion(libraryCommands())
        })])
        builder.insertSibling(UIMenu(title: L10n.Menu.Go.title, identifier: goIdentifier, children: [history, pages, libraries]), afterMenu: .view)

        // Item

        let item = UIMenu(title: L10n.Menu.Item.title, identifier: itemIdentifier, children: [
            inline([keyCommand(L10n.Menu.Item.edit, #selector(Actions.zoteroToggleItemEditing(_:)), input: "e", modifiers: [.command, .alternate])]),
            inline([
                command(L10n.Menu.Item.addToCollection, #selector(Actions.zoteroAddToCollection(_:))),
                command(L10n.Menu.Item.removeFromCollection, #selector(Actions.zoteroRemoveFromCollection(_:))),
                command(L10n.Items.Action.removeFromRecentlyRead, #selector(Actions.zoteroRemoveFromRecentlyRead(_:))),
                command(L10n.Menu.Item.duplicate, #selector(Actions.zoteroDuplicateItem(_:)))
            ]),
            inline([
                command(L10n.Menu.Item.createParent, #selector(Actions.zoteroCreateParentItem(_:))),
                command(L10n.Items.Action.retrieveMetadata, #selector(Actions.zoteroRetrieveMetadata(_:))),
                command(L10n.Menu.Item.downloadFiles, #selector(Actions.zoteroDownloadFiles(_:))),
                command(L10n.Menu.Item.removeDownloadedFiles, #selector(Actions.zoteroRemoveDownloadedFiles(_:)))
            ]),
            inline([
                command(L10n.Menu.Item.restore, #selector(Actions.zoteroRestoreToLibrary(_:))),
                command(L10n.Menu.Item.emptyTrash, #selector(Actions.zoteroEmptyTrash(_:)))
            ])
        ])
        builder.insertSibling(item, afterMenu: goIdentifier)

        // Desktop's number keys of the items list: 1 to 9 add the colored tag at that position to the selected items, or remove it when all of them
        // have it, 0 removes all colored tags. They are plain keys, which typing in a field keeps, see `textEditingConflicts`.
        var coloredTagCommands: [UIMenuElement] = (1...TagColorsSyncState.maxColoredTags).map({ number in
            plainKeyCommand(L10n.Tags.coloredTag(number), #selector(Actions.zoteroToggleColoredTag(_:)), input: "\(number)", propertyList: number - 1)
        })
        coloredTagCommands.append(inline([plainKeyCommand(L10n.Tags.removeColored, #selector(Actions.zoteroRemoveColoredTags(_:)), input: "0")]))
        builder.insertChild(inline([UIMenu(title: L10n.Tags.coloredTagsMenu, image: UIImage(systemName: "tag"), children: coloredTagCommands)]), atEndOfMenu: itemIdentifier)

        // Tools

        let tools = UIMenu(title: L10n.Menu.Tools.title, identifier: toolsIdentifier, children: [
            inline([command(L10n.Menu.Tools.sync, #selector(Actions.zoteroSync(_:)))]),
            UIMenu(title: L10n.Menu.Tools.manageAttachments, children: [
                command(L10n.Menu.Tools.downloadCollectionFiles, #selector(Actions.zoteroDownloadCollectionFiles(_:))),
                command(L10n.Menu.Tools.removeCollectionDownloads, #selector(Actions.zoteroRemoveCollectionDownloads(_:)))
            ])
        ])
        builder.insertSibling(tools, afterMenu: itemIdentifier)

        // Help

        let help = inline([
            command(L10n.Menu.Help.documentation, #selector(Actions.zoteroOpenDocumentation(_:))),
            command(L10n.Menu.Help.troubleshooting, #selector(Actions.zoteroOpenTroubleshooting(_:))),
            command(L10n.Menu.Help.forums, #selector(Actions.zoteroOpenForums(_:)))
        ])
        let debugLogging = UIMenu(title: L10n.Settings.debug, children: [
            command(L10n.Settings.startLogging, #selector(Actions.zoteroToggleDebugLogging(_:))),
            command(L10n.Settings.cancelLogging, #selector(Actions.zoteroCancelDebugLogging(_:)))
        ])
        builder.insertChild(inline([help, inline([debugLogging])]), atEndOfMenu: .help)

        self.actions = actions
    }

    /// My Library and the groups, for the Go menu.
    private static func libraryCommands() -> [UIMenuElement] {
        guard let dbStorage = (UIApplication.shared.delegate as? AppDelegate)?.controllers.userControllers?.dbStorage else { return [] }
        var elements: [UIMenuElement] = []
        do {
            try dbStorage.perform(on: .main) { coordinator in
                let libraries = try coordinator.perform(request: ReadAllCustomLibrariesDbRequest())
                let groups = try coordinator.perform(request: ReadAllGroupsDbRequest())
                for library in libraries {
                    elements.append(UICommand(title: library.type.libraryName, action: #selector(Actions.zoteroShowLibrary(_:)), propertyList: -1 - library.type.rawValue))
                }
                for group in groups {
                    elements.append(UICommand(title: group.name, action: #selector(Actions.zoteroShowLibrary(_:)), propertyList: group.identifier))
                }
            }
        } catch let error {
            DDLogError("MainMenu: can't load libraries - \(error)")
        }
        return elements
    }

    /// Library identifier of a command of the Go menu.
    /// The property list is the id of a group, or -1 - the raw value of a custom library.
    static func libraryIdentifier(from sender: Any?) -> LibraryIdentifier? {
        guard let value = (sender as? UICommand)?.propertyList as? Int else { return nil }
        if value >= 0 {
            return .group(value)
        }
        return RCustomLibraryType(rawValue: -1 - value).flatMap({ .custom($0) })
    }

    // MARK: - Shortcuts

    private struct Shortcut: Hashable {
        let input: String
        let modifiers: Int

        init(input: String, modifiers: UIKeyModifierFlags) {
            self.input = input.lowercased()
            self.modifiers = modifiers.rawValue
        }
    }

    private static func existingShortcuts(in menu: UIMenu?) -> Set<Shortcut> {
        guard let menu else { return [] }
        var shortcuts: Set<Shortcut> = []
        for child in menu.children {
            if let command = child as? UIKeyCommand, let input = command.input {
                shortcuts.insert(Shortcut(input: input, modifiers: command.modifierFlags))
            } else if let submenu = child as? UIMenu {
                shortcuts.formUnion(existingShortcuts(in: submenu))
            }
        }
        return shortcuts
    }
}

/// Finds the screen which handles a command of the menu bar when the responder chain of the first responder doesn't reach it.
enum MainMenuRouter {
    static func target(for action: Selector, sender: Any?, in window: UIWindow) -> UIViewController? {
        guard MainMenu.actions.contains(action), let root = window.rootViewController else { return nil }
        if MainMenu.textEditingConflicts.contains(action) && MainMenu.isEditingText {
            return nil
        }

        // The screen in front: the last one presented, and the one under it if that is only a popover.
        var presented: [UIViewController] = [root]
        while let next = presented.last?.presentedViewController, !next.isBeingDismissed {
            presented.append(next)
        }
        var front: [UIViewController] = [presented.removeLast()]
        while let top = front.last, top.modalPresentationStyle == .popover || top is UIAlertController, let under = presented.popLast() {
            if top is UIAlertController {
                // Nothing should change under an alert.
                return nil
            }
            front.append(under)
        }
        for controller in front {
            if let target = candidates(in: controller).first(where: { $0.canPerformAction(action, withSender: sender) }) {
                return target
            }
        }
        // Settings, sync and the like are available whatever is in front.
        if MainMenu.appActions.contains(action), !front.contains(root) {
            return candidates(in: root).first(where: { $0.canPerformAction(action, withSender: sender) })
        }
        return nil
    }

    /// Visible view controllers in the hierarchy of the given one, the inner ones first, like a responder chain would go.
    private static func candidates(in controller: UIViewController) -> [UIViewController] {
        let children: [UIViewController]
        if let navigationController = controller as? UINavigationController {
            children = navigationController.topViewController.flatMap({ [$0] }) ?? []
        } else if let splitViewController = controller as? UISplitViewController {
            // The secondary column (the items, an item) before the primary one (the collections).
            children = splitViewController.isCollapsed ? Array(splitViewController.viewControllers.suffix(1)) : splitViewController.viewControllers.reversed()
        } else {
            children = controller.children.filter({ $0.viewIfLoaded?.window != nil })
        }
        return children.flatMap({ candidates(in: $0) }) + [controller]
    }
}

/// Finds the first responder by sending it an action.
private final class FirstResponderFinder: NSObject {
    fileprivate static weak var found: UIResponder?

    static func find() -> UIResponder? {
        found = nil
        UIApplication.shared.sendAction(#selector(UIResponder.zoteroReportFirstResponder(_:)), to: nil, from: nil, for: nil)
        return found
    }
}

extension UIResponder {
    @objc fileprivate func zoteroReportFirstResponder(_ sender: Any?) {
        FirstResponderFinder.found = self
    }
}
