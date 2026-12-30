//
//  HtmlEpubReaderAction.swift
//  Zotero
//
//  Created by Michal Rentka on 14.09.2023.
//  Copyright © 2023 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

/// A change of the pages of a PDF file, made by the document worker as in the desktop app.
enum PdfPageModification {
    /// Rotates pages clockwise by `degrees`, a multiple of 90.
    case rotate(pageIndexes: [Int], degrees: Int)
    case delete(pageIndexes: [Int])

    var pageIndexes: [Int] {
        switch self {
        case .rotate(let pageIndexes, _), .delete(let pageIndexes):
            return pageIndexes
        }
    }

    var deletedPageIndexes: [Int] {
        switch self {
        case .rotate:
            return []

        case .delete(let pageIndexes):
            return pageIndexes
        }
    }
}

enum HtmlEpubReaderAction {
    /// UIKit dismissed the annotation popover. The annotation stays selected, so that it can still be resized in the document.
    case annotationPopoverDismissed
    case changeIdleTimerDisabled(Bool)
    /// Annotates the selected text in a color, or in its tool's color when nil.
    case createAnnotationFromSelection(AnnotationType, color: String?)
    case deinitialiseReader
    case deselectSelectedAnnotation
    /// The document deselected the annotation, e.g. after a tap outside of it, so the sidebar deselects it as well.
    case deselectSelectedAnnotationFromDocument
    /// Ends a read aloud highlight session. `annotation` is the annotation reported by the reader, which is stored in the database, `nil` when the session was discarded. `key` is the key of
    /// the session annotation, if the reader already assigned one, whose saves are ignored from now on.
    case endReadAloudAnnotationSession(annotation: [String: Any]?, key: String?)
    case filterAnnotations(searchTerm: String?, filter: AnnotationsFilter?)
    /// Scrolls the document to the selected annotation if it's not visible already.
    case focusSelectedAnnotationInDocument
    case initialiseReader
    case loadDocument
    case parseAndCacheComment(key: String, comment: String)
    case parseAndCacheText(key: String, text: String, font: UIFont)
    case parseOutline(data: [String: Any])
    case processDocumentSearchResults(data: [String: Any])
    case removeAnnotation(String)
    /// The document deleted annotations itself, for example by erasing ink completely or by undoing their creation.
    case removeAnnotationsFromDocument([String])
    case removeAnnotations(Set<String>)
    case saveAnnotations([String: Any])
    case searchDocument(String)
    case selectAnnotationFromSidebar(key: String)
    case selectAnnotationFromDocument(key: String)
    case setColor(key: String, color: String)
    case setComment(key: String, comment: NSAttributedString)
    case setCommentActive(Bool)
    case setCurrentOutline(id: UUID)
    case setSelectedTextParams([String: Any])
    case setSettings(HtmlEpubSettings)
    case setSidebarEditingEnabled(Bool)
    case setTags(key: String, tags: [Tag])
    case setUndoState(canUndo: Bool, canRedo: Bool)
    case setToolOptions(color: String?, size: CGFloat?, tool: AnnotationTool)
    case setViewState([String: Any])
    case setViewStats([String: Any])
    case showAnnotationPopover(key: String, rect: CGRect)
    case hideAnnotationPopover
    case export(includeAnnotations: Bool, password: String?)
    /// Rotates or deletes pages of the PDF file, like the desktop app does it from its page thumbnails.
    case modifyPages(PdfPageModification, password: String?)
    /// Starts a read aloud highlight session. Saves of the annotation created by the reader for the session are ignored until the session ends.
    case startReadAloudAnnotationSession
    case toggleTool(AnnotationTool)
    case updateAnnotationProperties(
        key: String,
        type: AnnotationType,
        color: String,
        lineWidth: CGFloat,
        highlightText: NSAttributedString,
        highlightFont: UIFont
    )
    case userInterfaceStyleChanged(UIUserInterfaceStyle)
    case resetZoom
}
