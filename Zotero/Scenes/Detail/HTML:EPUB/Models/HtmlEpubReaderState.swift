//
//  HtmlEpubReaderState.swift
//  Zotero
//
//  Created by Michal Rentka on 14.09.2023.
//  Copyright © 2023 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

import RealmSwift

struct HtmlEpubReaderState: ViewModelState {
    struct Changes: OptionSet {
        typealias RawValue = UInt32

        let rawValue: UInt32

        static let activeTool = Changes(rawValue: 1 << 0)
        static let annotations = Changes(rawValue: 1 << 1)
        static let selection = Changes(rawValue: 1 << 2)
        static let toolColor = Changes(rawValue: 1 << 6)
        static let settings = Changes(rawValue: 1 << 8)
        static let readerInitialised = Changes(rawValue: 1 << 9)
        static let popover = Changes(rawValue: 1 << 10)
        static let md5 = Changes(rawValue: 1 << 11)
        static let library = Changes(rawValue: 1 << 12)
        static let outline = Changes(rawValue: 1 << 13)
        static let appearance = Changes(rawValue: 1 << 14)
        static let searchResults = Changes(rawValue: 1 << 15)
        static let currentOutline = Changes(rawValue: 1 << 16)
        static let pages = Changes(rawValue: 1 << 17)
        static let lastReadAloudPosition = Changes(rawValue: 1 << 18)
        static let zoomReset = Changes(rawValue: 1 << 19)
        static let canZoomReset = Changes(rawValue: 1 << 20)
        static let undoState = Changes(rawValue: 1 << 21)
        static let navigation = Changes(rawValue: 1 << 22)
        static let export = Changes(rawValue: 1 << 23)
        /// Pages of the PDF started or stopped being rotated or deleted, see `isModifyingPages`.
        static let pageModification = Changes(rawValue: 1 << 24)
        /// Pages of the PDF were rotated or deleted and the file was rewritten, see `lastPageModification`.
        static let pagesModified = Changes(rawValue: 1 << 25)
    }

    /// What the reader displays.
    enum Kind {
        /// The document file itself - an HTML snapshot or an EPUB. Reading mode, where it's available, is an overlay
        /// rendered on top of the document inside the same web view.
        case document
        /// Only the structured text of a source document which this reader can't display itself, currently a PDF
        /// (`sourceType`). There is no document file for the web view - the structured document text pack is the
        /// document - and annotations are still read and written in the source document's format.
        case standaloneReadingMode(sourceType: String)

        var isStandaloneReadingMode: Bool {
            switch self {
            case .document:
                return false

            case .standaloneReadingMode:
                return true
            }
        }

        /// Indicates whether an annotation of given type can be shown. The structured text can only anchor text
        /// annotations, so image and ink annotations of a source document are not listed in standalone reading mode.
        /// They stay untouched in the database and are shown again by the reader of the source document.
        func supports(annotationType: AnnotationType) -> Bool {
            switch self {
            case .document:
                return true

            case .standaloneReadingMode:
                switch annotationType {
                case .note, .highlight, .underline:
                    return true

                case .image, .ink, .freeText:
                    return false
                }
            }
        }
    }

    struct DocumentData {
        enum Page {
            case html(scrollYPercent: Double)
            case epub(cfi: String)
            case pdf(pageIndex: Int)
        }

        let type: String
        /// Source document type in standalone reading mode, `nil` otherwise.
        let sourceType: String?
        /// Document file for the web view. `nil` in standalone reading mode, where the reader displays the structured
        /// document text pack instead of a file.
        let url: URL?
        let annotationsJson: String
        let page: Page?
        /// Page of the source document to open at in standalone reading mode, `nil` otherwise.
        let initialPageIndex: Int?
        /// Area of the initial page of a PDF to scroll to and highlight briefly, in PDF page coordinates.
        let initialPreviewRects: [CGRect]?
        let scale: Double
        let selectedAnnotationKey: String?
    }

    struct DocumentUpdate {
        let deletions: [String]
        let insertions: [[String: Any]]
        let modifications: [[String: Any]]
    }

    struct Outline {
        let id: UUID
        let title: String
        let location: [String: Any]
        let children: [Outline]
    }

    struct PageInfo: Equatable {
        let index: Int
        let label: String
    }

    enum Error: ReaderError {
        case cantDeleteAnnotation
        case cantAddAnnotations
        case cantUpdateAnnotation
        case incompatibleDocument
        case cantEnableReadingMode
        /// Reading mode is all the reader shows and it couldn't be shown, so there is nothing left to display.
        case cantShowReadingMode
        case cantModifyPages
        case unknown

        var title: String {
            switch self {
            case .cantDeleteAnnotation, .cantAddAnnotations, .cantUpdateAnnotation, .incompatibleDocument, .cantEnableReadingMode, .cantShowReadingMode, .cantModifyPages, .unknown:
                return L10n.error
            }
        }

        var message: String {
            switch self {
            case .cantDeleteAnnotation:
                return L10n.Errors.Pdf.cantDeleteAnnotations

            case .cantAddAnnotations:
                return L10n.Errors.Pdf.cantAddAnnotations

            case .cantUpdateAnnotation:
                return L10n.Errors.Pdf.cantUpdateAnnotation

            case .incompatibleDocument:
                return L10n.Errors.Pdf.incompatibleDocument

            case .cantEnableReadingMode, .cantShowReadingMode:
                return L10n.Errors.Reader.cantEnableReadingMode

            case .cantModifyPages:
                return L10n.Errors.Pdf.cantModifyPages

            case .unknown:
                return L10n.Errors.unknown
            }
        }
        
        var documentShouldClose: Bool {
            switch self {
            case .cantShowReadingMode:
                // Reading mode is the whole content of the reader, so closing it is the only thing left to do.
                return true

            case .cantDeleteAnnotation, .cantAddAnnotations, .cantUpdateAnnotation, .incompatibleDocument, .cantEnableReadingMode, .cantModifyPages, .unknown:
                return false
            }
        }
    }

    let readerURL: URL?
    let kind: Kind
    /// Page of the source document to open at in standalone reading mode, `nil` otherwise.
    let initialPageIndex: Int?
    /// Area of the initial page of a PDF to scroll to and highlight briefly, in PDF page coordinates.
    let initialPreviewRects: [CGRect]?
    let originalFile: File
    let readerDirectory: File
    let documentFile: File
    let key: String
    let parentKey: String?
    let title: String?
    let userId: Int
    let username: String

    var library: Library
    var documentData: DocumentData?
    /// Sentence where read-aloud playback of this document left off, as it was stored when the document was opened.
    var lastReadAloudPosition: ReadAloudResumePosition?
    var settings: HtmlEpubSettings
    var activeTool: AnnotationTool?
    var toolColors: [AnnotationTool: UIColor]
    /// Line width of ink, size of the eraser and font size of text annotations. PDF only.
    var toolSizes: [AnnotationTool: CGFloat]
    /// Whether the document has annotation changes which can be undone or redone. PDF only.
    var canUndo: Bool
    var canRedo: Bool
    /// Frozen annotations of the document, sorted by sort index. `nil` until the document is loaded.
    var databaseAnnotations: Results<RItem>?
    var annotationSearchTerm: String?
    var annotationFilter: AnnotationsFilter?
    var selectedAnnotationKey: String?
    /// `true` if the annotation was selected (or deselected) in the document, `false` if in the sidebar.
    var selectionFromDocument: Bool
    var selectedAnnotationCommentActive: Bool
    /// Keys of annotations whose saves reported by the document are ignored. The document saves annotations with a delay,
    /// so a save can arrive after the annotation was deleted (which would recreate it), or after a read aloud highlight
    /// session which created it already ended (the annotation is stored, or discarded, when the session ends).
    var ignoredAnnotationKeys: Set<String>
    /// Indicates whether a read aloud highlight session is in progress. While it is, the document renders its annotation,
    /// but the annotation is stored in the database only when the session ends.
    var isReadAloudAnnotationSessionActive: Bool
    /// Temporary params of selected text, used to create highlight/underline with UIMenu buttons
    var selectedTextParams: [String: Any]?
    var annotationPopoverKey: String?
    var annotationPopoverRect: CGRect?
    var documentSearchTerm: String?
    var documentSearchResults: [DocumentSearchResult]
    var comments: [String: NSAttributedString]
    var texts: [String: (String, [UIFont: NSAttributedString])]
    var changes: Changes
    var error: Error?
    /// Updates that need to be performed on html/epub document
    var documentUpdate: DocumentUpdate?
    /// Keys of annotations changed in the database, whose sidebar cells need to be reloaded.
    var changedAnnotationKeys: [String]?
    /// Annotation key to focus in document
    var focusDocumentKey: String?
    var sidebarEditingEnabled: Bool
    var itemToken: NotificationToken?
    var annotationsToken: NotificationToken?
    var libraryToken: NotificationToken?
    var outlines: [Outline]
    var outlineSearch: String
    var currentOutline: Outline?
    var currentPage: PageInfo?
    var pagesCount: Int?
    var interfaceStyle: UIUserInterfaceStyle
    var scale: Double?
    /// Whether the document is zoomed, as reported by the view.
    var canZoomReset: Bool
    /// Whether the document has positions to go back or forward to, after following a link or jumping to a page. PDF only.
    var canNavigateBack: Bool = false
    var canNavigateForward: Bool = false
    /// Progress of exporting the PDF for sharing. PDF only.
    var exportState: PDFExportState?
    /// Pages of the PDF are being rotated or deleted.
    var isModifyingPages = false
    /// The last rotation or deletion of pages, set with `.pagesModified`.
    var lastPageModification: PdfPageModification?

    /// The document is a PDF displayed by the reader itself (PDF.js), not the structured text of one.
    var isPdfDocument: Bool {
        return !kind.isStandaloneReadingMode && originalFile.ext.lowercased() == "pdf"
    }

    /// The document is an EPUB displayed as such, not the structured text of one.
    var isEpubDocument: Bool {
        return !kind.isStandaloneReadingMode && originalFile.ext.lowercased() == "epub"
    }

    var readerFile: File {
        readerDirectory.copy(withName: "view", ext: "html")
    }

    init(
        readerURL: URL?,
        kind: Kind = .document,
        initialPageIndex: Int? = nil,
        initialPreviewRects: [CGRect]? = nil,
        url: URL,
        key: String,
        parentKey: String?,
        title: String?,
        preselectedAnnotationKey: String?,
        settings: HtmlEpubSettings,
        libraryId: LibraryIdentifier,
        userId: Int,
        username: String,
        interfaceStyle: UIUserInterfaceStyle
    ) {
        self.readerURL = readerURL ?? Bundle.main.url(forResource: "reader", withExtension: nil, subdirectory: "Bundled")
        self.kind = kind
        self.initialPageIndex = initialPageIndex
        self.initialPreviewRects = initialPreviewRects
        let originalFile = Files.file(from: url)
        self.originalFile = originalFile
        readerDirectory = Files.temporaryDirectory
        // In standalone reading mode the web view never reads the document, so it isn't copied next to the reader.
        // Everything which works with the document itself (structured text extraction, read aloud) uses the original.
        documentFile = kind.isStandaloneReadingMode
            ? originalFile
            : readerDirectory.appending(relativeComponent: "content").copy(withName: originalFile.name, ext: originalFile.ext)
        self.key = key
        self.parentKey = parentKey
        self.title = title
        self.settings = settings
        self.userId = userId
        self.username = username
        self.interfaceStyle = interfaceStyle
        selectedAnnotationKey = preselectedAnnotationKey
        selectionFromDocument = false
        comments = [:]
        texts = [:]
        sidebarEditingEnabled = false
        selectedAnnotationCommentActive = false
        toolColors = [
            .highlight: UIColor(hex: Defaults.shared.highlightColorHex),
            .underline: UIColor(hex: Defaults.shared.underlineColorHex),
            .note: UIColor(hex: Defaults.shared.noteColorHex),
            .ink: UIColor(hex: Defaults.shared.inkColorHex),
            .image: UIColor(hex: Defaults.shared.squareColorHex),
            .freeText: UIColor(hex: Defaults.shared.textColorHex)
        ]
        toolSizes = [
            .ink: CGFloat(Defaults.shared.activeLineWidth),
            .eraser: CGFloat(Defaults.shared.activeEraserSize),
            .freeText: CGFloat(Defaults.shared.activeFontSize)
        ]
        canUndo = false
        canRedo = false
        changes = []
        ignoredAnnotationKeys = []
        isReadAloudAnnotationSessionActive = false
        outlines = []
        outlineSearch = ""
        documentSearchResults = []
        scale = nil
        canZoomReset = false

        switch libraryId {
        case .custom:
            library = Library(identifier: libraryId, name: L10n.Libraries.myLibrary, metadataEditable: true, filesEditable: true)

        case .group:
            library = Library(identifier: libraryId, name: L10n.unknown, metadataEditable: false, filesEditable: false)
        }
    }

    mutating func cleanup() {
        documentData = nil
        documentUpdate = nil
        changes = []
        error = nil
        focusDocumentKey = nil
        selectionFromDocument = false
        changedAnnotationKeys = nil
        lastReadAloudPosition = nil
    }
}

extension HtmlEpubReaderState: ReaderState {
    var allowsPageLabelEditing: Bool {
        return false
    }

    var selectedReaderAnnotation: ReaderAnnotation? {
        return annotationPopoverKey.flatMap({ annotation(for: $0) })
    }
}

extension HtmlEpubReaderState {
    /// Looks up the document's annotations. Shared with the annotations sidebar.
    var annotationsSource: HtmlEpubAnnotationsSource {
        return HtmlEpubAnnotationsSource(kind: kind)
    }

    func annotation(for key: String) -> HtmlEpubDatabaseAnnotation? {
        return annotationsSource.annotation(for: key, databaseAnnotations: databaseAnnotations)
    }

    /// All annotations of the document by key. Each call reads them from the database again.
    func annotationsByKey() -> [String: HtmlEpubDatabaseAnnotation] {
        var annotations: [String: HtmlEpubDatabaseAnnotation] = [:]
        guard let databaseAnnotations else { return annotations }
        for item in databaseAnnotations {
            annotations[item.key] = HtmlEpubDatabaseAnnotation(item: item)
        }
        return annotations
    }
}

/// Position within the page a PDF was left at. The page itself is a synced setting of the attachment; the offset within it is kept on
/// this device only, for the most recently read documents.
enum PdfScrollPositionStore {
    struct Position {
        let pageIndex: Int
        let top: Double
        let left: Double
    }

    private static let defaultsKey = "PdfReaderScrollPositions"
    private static let limit = 200

    private static func id(key: String, libraryId: LibraryIdentifier) -> String {
        switch libraryId {
        case .custom:
            return "u_" + key

        case .group(let groupId):
            return "g\(groupId)_" + key
        }
    }

    static func position(key: String, libraryId: LibraryIdentifier) -> Position? {
        guard let stored = UserDefaults.standard.dictionary(forKey: defaultsKey)?[id(key: key, libraryId: libraryId)] as? [String: Double],
              let pageIndex = stored["page"], let top = stored["top"], let left = stored["left"]
        else { return nil }
        return Position(pageIndex: Int(pageIndex), top: top, left: left)
    }

    static func store(pageIndex: Int, top: Double, left: Double, key: String, libraryId: LibraryIdentifier) {
        var all = (UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: [String: Double]]) ?? [:]
        all[id(key: key, libraryId: libraryId)] = ["page": Double(pageIndex), "top": top, "left": left, "date": Date().timeIntervalSince1970]
        if all.count > limit {
            let oldest = all.sorted(by: { ($0.value["date"] ?? 0) < ($1.value["date"] ?? 0) }).prefix(all.count - limit)
            oldest.forEach({ all[$0.key] = nil })
        }
        UserDefaults.standard.set(all, forKey: defaultsKey)
    }
}
