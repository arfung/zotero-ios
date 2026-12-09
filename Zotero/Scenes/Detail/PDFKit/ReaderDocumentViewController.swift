//
//  ReaderDocumentViewController.swift
//  Zotero
//
//  What the reader needs from the controller which displays its document. The document is displayed either by the web reader
//  (`HtmlEpubDocumentViewController`) or, for PDFs with the `pdfkitReader` feature gate, by PDFKit (`PDFKitDocumentViewController`).
//

import UIKit

import RxSwift

class ReaderDocumentViewController: UIViewController, ParentWithSidebarDocumentController {
    weak var parentDelegate: HtmlEpubReaderContainerDelegate?
    weak var pageRegionRenderer: PDFPageRegionRenderer?
    var containerInsets: NSDirectionalEdgeInsets?
    /// Height at the top of the document view which the interface covers and the document scrolls under. Set before `containerInsets`,
    /// which applies both.
    var contentTopInset: CGFloat = 0
    let thumbnailRendered = PublishSubject<(Int, UIImage)>()
    let annotationPreviewRendered = PublishSubject<(String, UIImage)>()
    var pageLabels: [String] = []
    var enteredPassword: String?

    /// Whether pages of the document can be rotated and deleted, which reloads the document afterwards.
    var canModifyPages: Bool { return false }

    @objc dynamic func disableAnnotationTools() { }

    func zoomIn() { }
    func zoomOut() { }
    func zoomReset() { }
    func show(location: [String: Any]) { }
    func selectSearchResult(index: Int) { }
    func clearSearch() { }
    func navigateBack() { }
    func navigateForward() { }
    func undo() { }
    func redo() { }
    func renderThumbnails(pageIndexes: [Int], maxHeight: CGFloat) { }
    func annotationPreview(for key: String) -> UIImage? { return nil }
    func setTextAnnotationFontSize(key: String, size: CGFloat) { }
    func mergeAnnotations(keys: [String]) { }

    // Structured document text, for reading mode and read aloud

    func waitForSDTPack(completion: @escaping (Bool) -> Void) -> Bool { return false }
    func setSDTPack(bytes: Data, packVersion: Int, schemaMajorVersion: Int, completion: ((Bool) -> Void)? = nil) { completion?(false) }
    func setReadingModeEnabled(_ enabled: Bool, completion: @escaping (Bool) -> Void) { completion(false) }
    func getReadAloudStartBlockIndex(completion: @escaping (Int?) -> Void) { completion(nil) }
    func setReadAloudAnnotation(type: AnnotationTool, color: String, sdtStart: [Int], sdtEnd: [Int]) { }
    func endReadAloudAnnotationSession(store: Bool) { }
    func setReadAloudSpotlight(sdtStart: [Int], sdtEnd: [Int]) { }
    func clearReadAloudSpotlight() { }
}
