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

/// Actions for annotating selected text, which both readers add to the menu of the selection.
enum SelectionAnnotationMenu {
    /// The highlight colors as swatches, followed by Underline, as Preview offers them. For the context menu which a secondary click with a
    /// trackpad or mouse shows: the edit menu shown for touch lists swatches by name, so it offers the tools by name instead.
    @available(iOS 17.0, *)
    static func palette(highlight: @escaping (String) -> Void, underline: @escaping () -> Void) -> UIMenu {
        var actions: [UIAction] = AnnotationsConfig.colors(for: .highlight).map { hex in
            UIAction(title: AnnotationsConfig.colorNames[hex] ?? hex, image: swatch(hex: hex)) { _ in highlight(hex) }
        }
        actions.append(UIAction(title: L10n.Pdf.underline, image: UIImage(systemName: "underline")) { _ in underline() })
        // A context menu fits five swatches across, more would have to be scrolled to, so they're laid out in rows
        let rowLength = 5
        let rows = stride(from: 0, to: actions.count, by: rowLength).map { start -> UIMenu in
            let row = UIMenu(title: "", options: [.displayInline, .displayAsPalette], children: Array(actions[start..<min(start + rowLength, actions.count)]))
            row.preferredElementSize = .small
            return row
        }
        return UIMenu(title: "", options: .displayInline, children: rows)
    }

    private static func swatch(hex: String) -> UIImage {
        let size = CGSize(width: 20, height: 20)
        return UIGraphicsImageRenderer(size: size)
            .image { _ in
                UIColor(hex: hex).setFill()
                UIBezierPath(ovalIn: CGRect(origin: .zero, size: size)).fill()
            }
            .withRenderingMode(.alwaysOriginal)
    }
}

/// Reports whether each press on its view comes from a trackpad or mouse rather than a finger or pencil. It only watches: it never recognizes,
/// and doesn't hold up or prevent other gestures.
final class PressSourceObserver: UIGestureRecognizer {
    private let pressBegan: (_ isPointer: Bool) -> Void
    /// Called when a press with the secondary button of a trackpad or mouse begins.
    var secondaryPressBegan: (() -> Void)?

    init(pressBegan: @escaping (_ isPointer: Bool) -> Void) {
        self.pressBegan = pressBegan
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool {
        return false
    }

    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool {
        return false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        // An app which doesn't opt in to indirect input events may get pointer presses as direct touches, which still carry the pressed buttons
        pressBegan(touches.contains(where: { $0.type == .indirectPointer }) || !event.buttonMask.isEmpty)
        if event.buttonMask.contains(.secondary) {
            secondaryPressBegan?()
        }
        state = .failed
    }
}
