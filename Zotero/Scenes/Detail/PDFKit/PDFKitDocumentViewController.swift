//
//  PDFKitDocumentViewController.swift
//  Zotero
//
//  Displays a PDF with Apple's PDFKit inside the reader which otherwise shows documents in a web view. Enabled by the `pdfkitReader`
//  feature gate. It talks to the reader's view model the way the web reader does: annotations are reported as the dictionaries the web
//  reader saves, and are rendered from the annotations in the state.
//

import PDFKit
import PencilKit
import UIKit

import CocoaLumberjackSwift
import RxSwift

/// `PDFView` which offers to annotate the selected text in its edit menu.
private final class AnnotatingPDFView: PDFView {
    var highlightSelection: (() -> Void)?
    var underlineSelection: (() -> Void)?
    /// Copies the selection as a quotation with its citation. Nil when the document has no parent item to cite.
    var copySelectionWithCitation: (() -> Void)?
    var canAnnotate: Bool = true

    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard currentSelection?.string?.isEmpty == false else { return }
        if let copySelectionWithCitation {
            let copy = UIAction(title: L10n.Citation.copyWithCitation, image: UIImage(systemName: "quote.opening")) { _ in copySelectionWithCitation() }
            // Right after Copy, so that it shows in the edit menu's first row rather than only in its overflow
            builder.replaceChildren(ofMenu: .standardEdit) { children in
                var children = children
                let copyIndex = children.firstIndex(where: { ($0 as? UICommand)?.action == #selector(UIResponderStandardEditActions.copy(_:)) })
                children.insert(copy, at: copyIndex.map({ $0 + 1 }) ?? children.count)
                return children
            }
        }
        guard canAnnotate else { return }
        let highlight = UIAction(title: L10n.Pdf.highlight) { [weak self] _ in self?.highlightSelection?() }
        let underline = UIAction(title: L10n.Pdf.underline) { [weak self] _ in self?.underlineSelection?() }
        builder.insertSibling(UIMenu(title: "", options: .displayInline, children: [highlight, underline]), beforeMenu: .standardEdit)
    }
}

/// Reports when a press of a trackpad or mouse button on its view begins and ends. It only watches: it never recognizes, and doesn't hold up
/// or prevent other gestures.
private final class PointerPressObserver: UIGestureRecognizer {
    var pressBegan: (() -> Void)?
    var pressEnded: (() -> Void)?

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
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
        guard touches.contains(where: { $0.type == .indirectPointer }) || !event.buttonMask.isEmpty else {
            state = .failed
            return
        }
        pressBegan?()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        pressEnded?()
        state = .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        pressEnded?()
        state = .failed
    }
}

final class PDFKitDocumentViewController: ReaderDocumentViewController {
    /// An annotation as it is shown, to tell when it has to be rendered again.
    private struct Shown {
        let signature: String
        let annotations: [PDFKit.PDFAnnotation]
    }

    /// A change of annotations which can be undone.
    private struct HistoryStep {
        /// Annotations before the change, by key. `nil` for an annotation which the change created.
        let before: [String: [String: Any]?]
        /// Annotations after the change, by key. `nil` for an annotation which the change deleted.
        let after: [String: [String: Any]?]
    }

    private static let noteSize: CGFloat = 22

    private let viewModel: ViewModel<HtmlEpubReaderActionHandler>
    private let disposeBag = DisposeBag()

    private weak var pdfView: AnnotatingPDFView!
    private weak var inkCanvasView: PKCanvasView!
    private weak var tintView: UIView!
    private weak var toolPanRecognizer: UIPanGestureRecognizer!
    /// Shows the edit menu for text selected with a trackpad or mouse, which UIKit only shows for selections made by touch.
    private weak var selectionMenuInteraction: UIEditMenuInteraction!
    private var isTrackingPointerPress = false
    private var pointerPressChangedSelection = false
    private var scrollObservation: NSKeyValueObservation?
    private var document: PDFDocument?
    private var didLoadDocument = false
    /// PDFView's history can't be cleared, so jumps made by the reader itself (initial position, layout changes) are not offered as "Back"
    private var ignoresHistoryChanges = true
    private var hasUserHistory = false
    private var didAskForPassword = false
    /// The password alert is shown, or was cancelled and the reader is closing, so states reported meanwhile don't load the document again.
    private var isAskingForPassword = false
    private var shown: [String: Shown] = [:]
    private var selectionIndicator: PDFKit.PDFAnnotation?
    private var readAloudHighlight: PDFKit.PDFAnnotation?
    private var readAloudAnnotationPreview: PDFKit.PDFAnnotation?
    private var annotationPreviews: [String: UIImage] = [:]
    private var lastLayout: String?
    /// Whether the dark appearance inverts the pages, with everything drawn on them.
    private var invertsPageColors = false
    /// Height at which thumbnails of pages were rendered, by page index, to render them again when the appearance changes.
    private var thumbnailHeights: [Int: CGFloat] = [:]
    private var viewStateWorkItem: DispatchWorkItem?

    // Tools
    private var dragStart: (page: PDFPage, point: CGPoint)?
    private var dragPreview: PDFKit.PDFAnnotation?
    /// Ink annotations changed by the eraser during the current drag, by key, with their paths.
    private var erasedPaths: [String: [[CGPoint]]] = [:]
    private var erasedOriginals: [String: [String: Any]] = [:]
    private var lastInk: (key: String, date: Date)?
    private var handedOverStrokeCount = 0
    /// Overlays of the pages on screen, which draw their ink annotations. PDFKit can show more than one for a page, e.g. after zooming.
    private let inkOverlays = NSHashTable<InkOverlayView>.weakObjects()

    // Search
    private var searchResults: [PDFSelection] = []
    private var pendingSearchResults: [PDFSelection] = []
    private var searchTerm: String?

    // Undo
    private var undoSteps: [HistoryStep] = []
    private var redoSteps: [HistoryStep] = []

    init(viewModel: ViewModel<HtmlEpubReaderActionHandler>) {
        self.viewModel = viewModel
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Lifecycle

    override func loadView() {
        view = UIView()
        view.backgroundColor = .secondarySystemBackground
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        setupPdfView()
        setupInkCanvas()
        setupGestures()

        viewModel.stateObservable
            .observe(on: MainScheduler.instance)
            .subscribe(onNext: { [weak self] state in
                self?.process(state: state)
            })
            .disposed(by: disposeBag)

        // There is no web reader to initialise, the document can be loaded right away
        viewModel.process(action: .loadDocument)
    }

    override var contentTopInset: CGFloat {
        didSet {
            applyTopInset()
        }
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        applyTopInset()
    }

    /// The document scrolls under the bars at the top. The scroll view already avoids the safe area, the rest of the bars is added.
    private func applyTopInset() {
        guard isViewLoaded, let scrollView = pdfScrollView else { return }
        let inset = max(0, contentTopInset - view.safeAreaInsets.top)
        guard abs(scrollView.contentInset.top - inset) > 0.5 else { return }
        scrollView.contentInset.top = inset
    }

    // MARK: - Setup

    private func setupPdfView() {
        let pdfView = AnnotatingPDFView()
        pdfView.translatesAutoresizingMaskIntoConstraints = false
        pdfView.backgroundColor = .secondarySystemBackground
        pdfView.delegate = self
        pdfView.pageOverlayViewProvider = self
        pdfView.highlightSelection = { [weak self] in self?.annotateSelection(type: .highlight) }
        pdfView.underlineSelection = { [weak self] in self?.annotateSelection(type: .underline) }
        if viewModel.state.parentKey != nil {
            pdfView.copySelectionWithCitation = { [weak self] in self?.copySelectionWithCitation() }
        }
        view.addSubview(pdfView)
        NSLayoutConstraint.activate([
            pdfView.topAnchor.constraint(equalTo: view.topAnchor),
            pdfView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            pdfView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            pdfView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        self.pdfView = pdfView

        let tintView = UIView()
        tintView.translatesAutoresizingMaskIntoConstraints = false
        tintView.isUserInteractionEnabled = false
        tintView.isHidden = true
        view.addSubview(tintView)
        NSLayoutConstraint.activate([
            tintView.topAnchor.constraint(equalTo: view.topAnchor),
            tintView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            tintView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tintView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        self.tintView = tintView

        NotificationCenter.default.addObserver(self, selector: #selector(viewChanged), name: .PDFViewPageChanged, object: pdfView)
        NotificationCenter.default.addObserver(self, selector: #selector(viewChanged), name: .PDFViewScaleChanged, object: pdfView)
        NotificationCenter.default.addObserver(self, selector: #selector(historyChanged), name: .PDFViewChangedHistory, object: pdfView)
    }

    private func setupInkCanvas() {
        // The canvas only shows the strokes being drawn. Its recognizer is attached to this view, so that other touches reach the PDF.
        let canvasView = PKCanvasView()
        canvasView.translatesAutoresizingMaskIntoConstraints = false
        canvasView.backgroundColor = .clear
        canvasView.isOpaque = false
        canvasView.isUserInteractionEnabled = false
        // PencilKit adjusts ink colors in dark mode, but the stroke has to match the annotation
        canvasView.overrideUserInterfaceStyle = .light
        canvasView.delegate = self
        canvasView.drawingGestureRecognizer.isEnabled = false
        view.addSubview(canvasView)
        view.addGestureRecognizer(canvasView.drawingGestureRecognizer)
        NSLayoutConstraint.activate([
            canvasView.topAnchor.constraint(equalTo: view.topAnchor),
            canvasView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            canvasView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            canvasView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        inkCanvasView = canvasView
    }

    private func setupGestures() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.delegate = self
        pdfView.addGestureRecognizer(tap)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleToolPan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.isEnabled = false
        pan.delegate = self
        pdfView.addGestureRecognizer(pan)
        toolPanRecognizer = pan

        let pointerObserver = PointerPressObserver(target: nil, action: nil)
        pointerObserver.pressBegan = { [weak self] in self?.pointerPressBegan() }
        pointerObserver.pressEnded = { [weak self] in self?.pointerPressEnded() }
        pdfView.addGestureRecognizer(pointerObserver)

        let menuInteraction = UIEditMenuInteraction(delegate: self)
        pdfView.addInteraction(menuInteraction)
        selectionMenuInteraction = menuInteraction
        NotificationCenter.default.addObserver(self, selector: #selector(selectionChanged), name: .PDFViewSelectionChanged, object: pdfView)
    }

    // MARK: - Pointer selection menu

    private func pointerPressBegan() {
        selectionMenuInteraction.dismissMenu()
        isTrackingPointerPress = true
        pointerPressChangedSelection = false
    }

    private func pointerPressEnded() {
        // A double or triple click selects its word or line once the click ends, so the selection is checked after that
        DispatchQueue.main.async { [weak self] in
            guard let self, isTrackingPointerPress else { return }
            isTrackingPointerPress = false
            guard pointerPressChangedSelection,
                  viewModel.state.activeTool == nil,
                  pdfView.currentSelection?.string?.isEmpty == false,
                  let rect = selectionRect()
            else { return }
            selectionMenuInteraction.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: CGPoint(x: rect.midX, y: rect.minY)))
        }
    }

    @objc private func selectionChanged() {
        if isTrackingPointerPress {
            pointerPressChangedSelection = true
        }
    }

    /// The visible part of the current selection, in the PDF view.
    private func selectionRect() -> CGRect? {
        guard let selection = pdfView.currentSelection else { return nil }
        let rect = selection.pages
            .map({ pdfView.convert(selection.bounds(for: $0), from: $0) })
            .reduce(CGRect.null, { $0.union($1) })
            .intersection(pdfView.bounds)
        return rect.isNull || rect.isEmpty ? nil : rect
    }

    /// Scrolling waits for the tool's drag to fail, which it does at once while it's disabled.
    private func makeScrollingWaitForTools() {
        guard let scrollView = pdfScrollView else { return }
        scrollView.panGestureRecognizer.require(toFail: toolPanRecognizer)
    }

    /// The edit menu shown for a pointer selection follows the selection when the document scrolls or zooms.
    private func makeSelectionMenuFollowScrolling() {
        scrollObservation = pdfScrollView?.observe(\.contentOffset) { [weak self] _, _ in
            self?.selectionMenuInteraction?.updateVisibleMenuPosition(animated: false)
            self?.parentDelegate?.documentDidScroll()
        }
    }

    private var pdfScrollView: UIScrollView? {
        func find(in view: UIView) -> UIScrollView? {
            for subview in view.subviews {
                if let scrollView = subview as? UIScrollView {
                    return scrollView
                }
                if let scrollView = find(in: subview) {
                    return scrollView
                }
            }
            return nil
        }
        return find(in: pdfView)
    }

    // MARK: - State

    private func process(state: HtmlEpubReaderState) {
        if let data = state.documentData, !didLoadDocument {
            if !isAskingForPassword {
                load(data: data, state: state, password: nil)
            }
            return
        }
        guard didLoadDocument else { return }

        if state.changes.contains(.pagesModified), let modification = state.lastPageModification {
            // Reloading renders annotations and the selection again
            reloadDocument(after: modification, state: state)
            return
        }

        if state.changes.contains(.annotations) {
            updateInkInProgress(state: state)
        }

        if state.changes.contains(.annotations) || state.documentUpdate != nil {
            renderAnnotations(state: state)
        }

        if state.changes.contains(.selection) || state.changes.contains(.annotations) || state.documentUpdate != nil {
            updateSelectionIndicator(state: state)
        }

        if let term = state.documentSearchTerm {
            search(term: term)
        }

        if let key = state.focusDocumentKey {
            show(annotationKey: key)
        }

        if state.changes.contains(.activeTool) || state.changes.contains(.toolColor) || state.changes.contains(.settings) {
            updateTools(state: state)
        }

        if state.changes.contains(.appearance) {
            updateAppearance(state: state)
        }

        if state.changes.contains(.zoomReset) {
            zoomReset()
        }

        if state.changes.contains(.settings) {
            applyLayout(settings: state.settings)
        }
    }

    // MARK: - Document

    private func load(data: HtmlEpubReaderState.DocumentData, state: HtmlEpubReaderState, password: String?) {
        // The original file is displayed, the web reader works with a copy
        let url = state.originalFile.createUrl()
        guard let document = PDFDocument(url: url) else {
            DDLogError("PDFKitDocumentViewController: can't open document")
            parentDelegate?.documentContentInitialized(didSucceed: false)
            return
        }
        if document.isLocked {
            guard let password, document.unlock(withPassword: password) else {
                askForPassword(data: data, state: state)
                return
            }
            enteredPassword = password
        }

        didLoadDocument = true
        self.document = document
        document.delegate = self
        pageLabels = (0..<document.pageCount).map({ document.page(at: $0)?.label ?? "\($0 + 1)" })

        applyLayout(settings: state.settings)
        pdfView.document = document
        updateAppearance(state: state)
        makeScrollingWaitForTools()
        makeSelectionMenuFollowScrolling()
        applyTopInset()
        renderAnnotations(state: state)
        updateTools(state: state)
        reportOutline()

        // The position is set once the view has laid the document out
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let key = data.selectedAnnotationKey {
                show(annotationKey: key)
            } else if let pageIndex = data.initialPageIndex, let rects = data.initialPreviewRects, !rects.isEmpty, let page = document.page(at: pageIndex) {
                pdfView.go(to: rects.reduce(rects[0], { $0.union($1) }), on: page)
            } else if let pageIndex = data.initialPageIndex {
                show(location: ["pageIndex": pageIndex])
            } else if case .pdf(let pageIndex) = data.page, pageIndex > 0 {
                show(location: ["pageIndex": pageIndex])
            }
            reportViewStats()
            parentDelegate?.documentContentInitialized(didSucceed: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.ignoresHistoryChanges = false
            }
        }
    }

    override var canModifyPages: Bool {
        return document != nil
    }

    /// Opens the file again after its pages were rotated or deleted, keeping the position and zoom.
    private func reloadDocument(after modification: PdfPageModification, state: HtmlEpubReaderState) {
        guard let oldDocument = document else { return }
        guard let newDocument = PDFDocument(url: state.originalFile.createUrl()) else {
            DDLogError("PDFKitDocumentViewController: can't open document with modified pages")
            return
        }
        if newDocument.isLocked, let enteredPassword {
            newDocument.unlock(withPassword: enteredPassword)
        }

        let currentIndex = pdfView.currentPage.map({ oldDocument.index(for: $0) }) ?? 0
        let deletedPageIndexes = modification.deletedPageIndexes
        // A deleted current page is replaced by the page after it, which gets its index
        let pageIndex = max(0, min(currentIndex - deletedPageIndexes.filter({ $0 < currentIndex }).count, newDocument.pageCount - 1))
        let autoScales = pdfView.autoScales
        let scale = pdfView.scaleFactor

        clearSearch()
        // The annotations moved, so the changes made before can't be undone anymore
        undoSteps = []
        redoSteps = []
        forgetInkInProgress()
        shown = [:]
        annotationPreviews = [:]
        selectionIndicator = nil
        readAloudHighlight = nil
        readAloudAnnotationPreview = nil
        dragPreview = nil
        ignoresHistoryChanges = true
        hasUserHistory = false

        document = newDocument
        newDocument.delegate = self
        pageLabels = (0..<newDocument.pageCount).map({ newDocument.page(at: $0)?.label ?? "\($0 + 1)" })
        pdfView.document = newDocument
        makeScrollingWaitForTools()
        makeSelectionMenuFollowScrolling()
        applyTopInset()
        if autoScales {
            pdfView.autoScales = true
        } else {
            pdfView.scaleFactor = scale
        }
        renderAnnotations(state: state)
        updateSelectionIndicator(state: state)

        // The view model is told about the changes after it finished reporting this state
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            reportUndoState()
            reportOutline()
            guard let page = newDocument.page(at: pageIndex) else { return }
            pdfView.go(to: page)
            reportViewStats()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.ignoresHistoryChanges = false
            }
        }
    }

    /// Asks for the password of a locked PDF, again when the entered one was wrong. Without the password there is nothing to show, so cancelling closes the reader.
    private func askForPassword(data: HtmlEpubReaderState.DocumentData, state: HtmlEpubReaderState) {
        guard !isAskingForPassword else { return }
        isAskingForPassword = true
        let message = didAskForPassword ? L10n.Pdf.Locked.failed : L10n.Pdf.Locked.enterPassword
        didAskForPassword = true
        let controller = UIAlertController(title: L10n.Pdf.Locked.locked, message: message, preferredStyle: .alert)
        controller.addTextField { $0.isSecureTextEntry = true }
        controller.addAction(UIAlertAction(title: L10n.cancel, style: .cancel, handler: { [weak self] _ in
            guard let self else { return }
            DDLogInfo("PDFKitDocumentViewController: password entry cancelled")
            parentDelegate?.documentContentInitialized(didSucceed: false)
            navigationController?.presentingViewController?.dismiss(animated: true)
        }))
        controller.addAction(UIAlertAction(title: L10n.ok, style: .default, handler: { [weak self, weak controller] _ in
            guard let self else { return }
            isAskingForPassword = false
            // Annotations may have changed while the alert was shown, so the current state is loaded
            let state = viewModel.state
            load(data: state.documentData ?? data, state: state, password: controller?.textFields?.first?.text ?? "")
        }))
        present(controller, animated: true)
    }

    private func applyLayout(settings: HtmlEpubSettings) {
        let layout = "\(settings.pdfScrollDirection)-\(settings.pdfPageMode)-\(settings.pdfFirstPageSingle)-\(settings.pdfPageFitting)"
        guard layout != lastLayout else { return }
        lastLayout = layout

        let page = pdfView.currentPage
        switch settings.pdfPageMode {
        case .single:
            pdfView.displayMode = .singlePageContinuous

        case .double:
            pdfView.displayMode = .twoUpContinuous
        }
        pdfView.displaysAsBook = settings.pdfPageMode == .double && settings.pdfFirstPageSingle
        pdfView.displayDirection = settings.pdfScrollDirection == .horizontal ? .horizontal : .vertical
        pdfView.autoScales = true
        let ignored = ignoresHistoryChanges
        ignoresHistoryChanges = true
        if let page {
            pdfView.go(to: page)
        }
        DispatchQueue.main.async { [weak self] in
            self?.applyFitScale()
            self?.ignoresHistoryChanges = ignored
        }
    }

    private func updateAppearance(state: HtmlEpubReaderState) {
        let appearance = Appearance.from(appearanceMode: state.settings.appearance, interfaceStyle: state.interfaceStyle)
        let color: UIColor
        // PDFKit draws pages as they are, so the appearance is a tint blended over them
        switch appearance {
        case .dark:
            color = UIColor(white: 0.12, alpha: 1)
            tintView.backgroundColor = .white
            tintView.layer.compositingFilter = "differenceBlendMode"
            tintView.isHidden = false

        case .sepia:
            color = UIColor(red: 0.93, green: 0.89, blue: 0.80, alpha: 1)
            tintView.backgroundColor = UIColor(red: 0.98, green: 0.94, blue: 0.85, alpha: 1)
            tintView.layer.compositingFilter = "multiplyBlendMode"
            tintView.isHidden = false

        case .light:
            color = .secondarySystemBackground
            tintView.isHidden = true
        }
        // The background is under the tint as well, in dark appearance it's inverted with the pages
        let background = appearance == .dark ? UIColor(white: 0.88, alpha: 1) : color
        view.backgroundColor = background
        pdfView.backgroundColor = background
        parentDelegate?.setReaderBackground(color: color)

        let inverts = appearance == .dark
        guard inverts != invertsPageColors else { return }
        invertsPageColors = inverts
        // Colors drawn on the pages depend on whether they are inverted
        guard document != nil else { return }
        renderAnnotations(state: state)
        updateSelectionIndicator(state: state)
        for selection in searchResults {
            selection.color = searchResultColor
        }
        pdfView.highlightedSelections = searchResults
        for (pageIndex, maxHeight) in thumbnailHeights {
            renderThumbnail(pageIndex: pageIndex, maxHeight: maxHeight)
        }
    }

    /// An image of a page as the reader shows it: inverted in dark appearance, which shows annotations in their colors.
    private func shownLikePages(_ image: CGImage) -> CGImage {
        guard invertsPageColors else { return image }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let inverted = UIGraphicsImageRenderer(size: rect.size, format: format).image { context in
            // Transparent edges count as the page, rather than turning white
            UIColor.white.setFill()
            context.fill(rect)
            UIImage(cgImage: image).draw(in: rect)
            context.fill(rect, blendMode: .difference)
        }
        return inverted.cgImage ?? image
    }

    /// Color to draw on a page so that it shows as `color`. The dark appearance inverts the pages with everything on them, so the
    /// inverse is drawn, which the tint turns back into the color.
    private func pageColor(_ color: UIColor) -> UIColor {
        guard invertsPageColors else { return color }
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        guard color.resolvedColor(with: traitCollection).getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return color }
        func inverted(_ value: CGFloat) -> CGFloat {
            return 1 - min(max(value, 0), 1)
        }
        return UIColor(red: inverted(red), green: inverted(green), blue: inverted(blue), alpha: alpha)
    }

    private var searchResultColor: UIColor {
        return pageColor(UIColor.systemYellow.withAlphaComponent(0.5))
    }

    /// Scale at which a page fits the view, by the "Page Fitting" setting.
    private var fitScale: CGFloat {
        let widthFit = pdfView.scaleFactorForSizeToFit
        guard viewModel.state.settings.pdfPageFitting != .width, let page = pdfView.currentPage ?? document?.page(at: 0) else { return widthFit }
        let size = page.bounds(for: pdfView.displayBox).size
        let available = pdfView.bounds.height - pdfView.safeAreaInsets.top - pdfView.safeAreaInsets.bottom
        guard size.height > 0, size.width > 0, available > 0, widthFit > 0 else { return widthFit }
        // The scale to fit is the one which fits the width of a page, or of two pages side by side
        let pageFit = min(widthFit, widthFit * (available / (size.height * widthFit)))
        if viewModel.state.settings.pdfPageFitting == .automatic {
            // Like the web reader: the whole page for landscape pages, the width otherwise
            return size.width > size.height ? pageFit : widthFit
        }
        return pageFit
    }

    private func applyFitScale() {
        guard document != nil else { return }
        if viewModel.state.settings.pdfPageFitting == .width {
            pdfView.autoScales = true
            return
        }
        let scale = fitScale
        guard scale > 0 else { return }
        pdfView.autoScales = false
        pdfView.minScaleFactor = min(pdfView.minScaleFactor, scale)
        pdfView.scaleFactor = scale
    }

    // MARK: - Reporting to the view model

    @objc private func historyChanged() {
        if !ignoresHistoryChanges {
            hasUserHistory = true
        }
        viewChanged()
    }

    @objc private func viewChanged() {
        guard didLoadDocument else { return }
        // The shapes of ink are drawn for the zoom of the page
        for overlay in inkOverlays.allObjects {
            overlay.render()
        }
        reportViewStats()
        updateInkTool()

        viewStateWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, let document, let page = pdfView.currentPage else { return }
            var state: [String: Any] = ["pageIndex": document.index(for: page)]
            // The stored scale belongs to the web reader, it's passed back so that it's kept
            if let scale = viewModel.state.scale {
                state["scale"] = scale
            }
            viewModel.process(action: .setViewState(["state": state]))
        }
        viewStateWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: workItem)
    }

    private func reportViewStats() {
        guard let document, let page = pdfView.currentPage else { return }
        let index = document.index(for: page)
        let stats: [String: Any] = [
            "pageIndex": index,
            "pageLabel": index < pageLabels.count ? pageLabels[index] : "\(index + 1)",
            "pagesCount": document.pageCount,
            "canZoomReset": abs(pdfView.scaleFactor - fitScale) > 0.01,
            "canNavigateBack": hasUserHistory && pdfView.canGoBack,
            "canNavigateForward": hasUserHistory && pdfView.canGoForward
        ]
        viewModel.process(action: .setViewStats(stats))
    }

    private func reportOutline() {
        guard let document, let root = document.outlineRoot else { return }

        func items(of outline: PDFKit.PDFOutline) -> [[String: Any]] {
            return (0..<outline.numberOfChildren).compactMap({ index -> [String: Any]? in
                guard let child = outline.child(at: index) else { return nil }
                var location: [String: Any] = [:]
                if let destination = child.destination, let page = destination.page {
                    location["pageIndex"] = document.index(for: page)
                    if destination.point.y != kPDFDestinationUnspecifiedValue {
                        location["top"] = Double(destination.point.y)
                    }
                }
                return ["title": child.label ?? "", "location": location, "items": items(of: child)]
            })
        }

        viewModel.process(action: .parseOutline(data: ["params": ["outline": items(of: root)]]))
    }

    // MARK: - Rendering annotations

    private func renderAnnotations(state: HtmlEpubReaderState) {
        guard let document else { return }

        for (key, shownAnnotation) in shown where state.annotations[key] == nil {
            remove(shownAnnotation)
            shown[key] = nil
            annotationPreviews[key] = nil
        }

        for (key, annotation) in state.annotations {
            let signature = "\(annotation.dateModified.timeIntervalSince1970)|\(annotation.color)|\(annotation.comment.hashValue)|\(annotation.sortIndex)|\(invertsPageColors)"
            if let existing = shown[key] {
                guard existing.signature != signature else { continue }
                remove(existing)
            }
            var added: [PDFKit.PDFAnnotation] = []
            for (pageIndex, pdfAnnotation) in pdfKitAnnotations(for: annotation) {
                guard let page = document.page(at: pageIndex) else { continue }
                page.addAnnotation(pdfAnnotation)
                added.append(pdfAnnotation)
            }
            shown[key] = Shown(signature: signature, annotations: added)
            if annotationPreviews[key] != nil {
                annotationPreviews[key] = nil
                renderPreview(for: key)
            }
        }

        updateInkOverlays()
        removeHandedOverInkStrokes()
    }

    private func remove(_ shownAnnotation: Shown) {
        for annotation in shownAnnotation.annotations {
            annotation.page?.removeAnnotation(annotation)
        }
    }

    private func rects(from value: Any?) -> [CGRect] {
        guard let raw = value as? [[Any]] else { return [] }
        return raw.compactMap({ values -> CGRect? in
            let numbers = values.compactMap({ ($0 as? NSNumber)?.doubleValue })
            guard numbers.count == 4 else { return nil }
            return CGRect(x: numbers[0], y: numbers[1], width: numbers[2] - numbers[0], height: numbers[3] - numbers[1]).standardized
        })
    }

    private func paths(from value: Any?) -> [[CGPoint]] {
        guard let raw = value as? [[Any]] else { return [] }
        return raw.map({ values -> [CGPoint] in
            let numbers = values.compactMap({ ($0 as? NSNumber)?.doubleValue })
            return stride(from: 0, to: numbers.count - 1, by: 2).map({ CGPoint(x: numbers[$0], y: numbers[$0 + 1]) })
        }).filter({ !$0.isEmpty })
    }

    private func number(_ value: Any?) -> CGFloat? {
        if let number = value as? NSNumber {
            return CGFloat(number.doubleValue)
        }
        if let string = value as? String, let double = Double(string) {
            return CGFloat(double)
        }
        return nil
    }

    private func pageIndex(of annotation: HtmlEpubAnnotation) -> Int? {
        return number(annotation.position["pageIndex"]).flatMap({ Int($0) })
    }

    private func bounds(of paths: [[CGPoint]], lineWidth: CGFloat) -> CGRect {
        var rect = CGRect.null
        for point in paths.joined() {
            rect = rect.union(CGRect(origin: point, size: .zero))
        }
        return rect.insetBy(dx: -lineWidth, dy: -lineWidth)
    }

    private func pdfKitAnnotations(for annotation: HtmlEpubAnnotation) -> [(Int, PDFKit.PDFAnnotation)] {
        guard let pageIndex = pageIndex(of: annotation) else { return [] }
        let color = UIColor(hex: annotation.color)
        let shownColor = pageColor(color)
        let rects = rects(from: annotation.position["rects"])

        switch annotation.type {
        case .highlight, .underline:
            var result: [(Int, PDFKit.PDFAnnotation)] = []
            for (page, rects) in [(pageIndex, rects), (pageIndex + 1, self.rects(from: annotation.position["nextPageRects"]))] where !rects.isEmpty {
                let bounds = rects.reduce(rects[0], { $0.union($1) })
                let markup = PDFKit.PDFAnnotation(bounds: bounds, forType: annotation.type == .highlight ? .highlight : .underline, withProperties: nil)
                // Quadrilateral points are relative to the origin of the bounds
                markup.quadrilateralPoints = rects.flatMap({ rect -> [NSValue] in
                    let rect = rect.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
                    return [
                        NSValue(cgPoint: CGPoint(x: rect.minX, y: rect.maxY)),
                        NSValue(cgPoint: CGPoint(x: rect.maxX, y: rect.maxY)),
                        NSValue(cgPoint: CGPoint(x: rect.minX, y: rect.minY)),
                        NSValue(cgPoint: CGPoint(x: rect.maxX, y: rect.minY))
                    ]
                })
                markup.color = annotation.type == .highlight ? shownColor.withAlphaComponent(0.5) : shownColor
                result.append((page, markup))
            }
            return result

        case .note:
            guard let rect = rects.first else { return [] }
            let note = PDFKit.PDFAnnotation(bounds: rect, forType: .square, withProperties: nil)
            let border = PDFBorder()
            border.lineWidth = 1
            note.border = border
            note.color = shownColor.withAlphaComponent(0.9)
            note.interiorColor = shownColor.withAlphaComponent(0.6)
            return [(pageIndex, note)]

        case .image:
            guard let rect = rects.first else { return [] }
            let square = PDFKit.PDFAnnotation(bounds: rect, forType: .square, withProperties: nil)
            let border = PDFBorder()
            border.lineWidth = AnnotationsConfig.imageAnnotationLineWidth
            square.border = border
            square.color = shownColor
            return [(pageIndex, square)]

        case .ink:
            let paths = paths(from: annotation.position["paths"])
            guard !paths.isEmpty else { return [] }
            return [(pageIndex, inkAnnotation(paths: paths, lineWidth: number(annotation.position["width"]) ?? 2, color: color))]

        case .freeText:
            guard let rect = rects.first else { return [] }
            let text = PDFKit.PDFAnnotation(bounds: rect, forType: .freeText, withProperties: nil)
            text.contents = annotation.comment
            text.font = .systemFont(ofSize: number(annotation.position["fontSize"]) ?? 12)
            text.fontColor = shownColor
            text.color = .clear
            return [(pageIndex, text)]
        }
    }

    private func inkAnnotation(paths: [[CGPoint]], lineWidth: CGFloat, color: UIColor) -> PDFKit.PDFAnnotation {
        let bounds = bounds(of: paths, lineWidth: lineWidth)
        let ink = VectorInkAnnotation(bounds: bounds, forType: .ink, withProperties: nil)
        ink.color = pageColor(color)
        ink.strokeWidth = lineWidth
        ink.strokes = paths
        return ink
    }

    /// Shows the ink annotations of the pages on screen in their overlays. Called after ink annotations were added to pages or removed from them.
    private func updateInkOverlays() {
        for overlay in inkOverlays.allObjects {
            guard let page = overlay.page else { continue }
            update(inkOverlay: overlay, of: page)
        }
    }

    private func update(inkOverlay overlay: InkOverlayView, of page: PDFPage) {
        let inks = page.annotations.compactMap({ annotation -> InkOverlayView.Ink? in
            guard let ink = annotation as? VectorInkAnnotation else { return nil }
            return InkOverlayView.Ink(strokes: ink.strokes, width: ink.strokeWidth, color: ink.color)
        })
        overlay.set(inks: inks, place: { [weak self, weak overlay, weak page] point in
            guard let self, let overlay, let page else { return point }
            return overlay.convert(pdfView.convert(point, from: page), from: pdfView)
        })
    }

    /// Renders an image of a page with its ink annotations, which are otherwise drawn by the overlays.
    private func withInkDrawnOnPages<Result>(_ render: () -> Result) -> Result {
        VectorInkAnnotation.drawsStrokes = true
        defer { VectorInkAnnotation.drawsStrokes = false }
        return render()
    }

    /// Bounds of the part of an annotation on its first page.
    private func boundingBox(of annotation: HtmlEpubAnnotation) -> CGRect? {
        if annotation.type == .ink {
            let paths = paths(from: annotation.position["paths"])
            return paths.isEmpty ? nil : bounds(of: paths, lineWidth: number(annotation.position["width"]) ?? 2)
        }
        let rects = rects(from: annotation.position["rects"])
        guard !rects.isEmpty else { return nil }
        return rects.reduce(rects[0], { $0.union($1) })
    }

    private func updateSelectionIndicator(state: HtmlEpubReaderState) {
        if let selectionIndicator {
            selectionIndicator.page?.removeAnnotation(selectionIndicator)
            self.selectionIndicator = nil
        }
        guard let key = state.selectedAnnotationKey,
              let annotation = state.annotations[key],
              let pageIndex = pageIndex(of: annotation),
              let page = document?.page(at: pageIndex),
              let bounds = boundingBox(of: annotation)
        else { return }
        let indicator = PDFKit.PDFAnnotation(bounds: bounds.insetBy(dx: -3, dy: -3), forType: .square, withProperties: nil)
        let border = PDFBorder()
        border.lineWidth = 1
        border.style = .dashed
        border.dashPattern = [3, 2]
        indicator.border = border
        indicator.color = pageColor(Asset.Colors.zoteroBlueWithDarkMode.color)
        page.addAnnotation(indicator)
        selectionIndicator = indicator
    }

    private func show(annotationKey key: String) {
        guard let annotation = viewModel.state.annotations[key],
              let pageIndex = pageIndex(of: annotation),
              let page = document?.page(at: pageIndex),
              let bounds = boundingBox(of: annotation)
        else { return }
        // Scroll only when the annotation isn't on screen
        let visible = pdfView.convert(bounds, from: page)
        if !pdfView.bounds.insetBy(dx: 0, dy: 80).contains(visible) {
            pdfView.go(to: bounds.insetBy(dx: 0, dy: -120), on: page)
        }
    }

    // MARK: - Saving annotations

    private func sortIndex(pageIndex: Int, rect: CGRect) -> String {
        guard let page = document?.page(at: pageIndex) else { return String(format: "%05d|%06d|%05d", pageIndex, 0, 0) }
        let characterIndex = page.characterIndex(at: CGPoint(x: rect.minX + 1, y: rect.midY))
        let textOffset = characterIndex == NSNotFound || characterIndex < 0 ? 0 : characterIndex
        let minY = Int(round(page.bounds(for: .cropBox).maxY - rect.maxY))
        return String(format: "%05d|%06d|%05d", pageIndex, textOffset, max(0, minY))
    }

    private func round3(_ value: CGFloat) -> Double {
        return (Double(value) * 1000).rounded() / 1000
    }

    private func array(from rect: CGRect) -> [Double] {
        return [round3(rect.minX), round3(rect.minY), round3(rect.maxX), round3(rect.maxY)]
    }

    private func newAnnotation(type: AnnotationType, pageIndex: Int, position: [String: Any], sortRect: CGRect, color: String, text: String = "", comment: String = "") -> [String: Any] {
        let date = DateFormatter.iso8601WithFractionalSeconds.string(from: Date())
        var position = position
        position["pageIndex"] = pageIndex
        return [
            "id": KeyGenerator.newKey,
            "type": type.rawValue,
            "color": color,
            "comment": comment,
            "text": text,
            "pageLabel": pageIndex < pageLabels.count ? pageLabels[pageIndex] : "\(pageIndex + 1)",
            "sortIndex": sortIndex(pageIndex: pageIndex, rect: sortRect),
            "position": position,
            "dateCreated": date,
            "dateModified": date,
            "tags": [[String: Any]]()
        ]
    }

    /// The dictionary the web reader would save for an annotation which is already stored.
    private func json(for annotation: HtmlEpubAnnotation) -> [String: Any] {
        return [
            "id": annotation.key,
            "type": annotation.type.rawValue,
            "color": annotation.color,
            "comment": annotation.comment,
            "text": annotation.text ?? "",
            "pageLabel": annotation.pageLabel,
            "sortIndex": annotation.sortIndex,
            "position": annotation.position,
            "dateCreated": DateFormatter.iso8601WithFractionalSeconds.string(from: annotation.dateAdded),
            "dateModified": DateFormatter.iso8601WithFractionalSeconds.string(from: annotation.dateModified),
            "tags": annotation.tags.map({ ["name": $0.name, "color": $0.color] as [String: Any] })
        ]
    }

    private func color(for tool: AnnotationTool) -> String {
        return viewModel.state.toolColors[tool]?.hexString ?? AnnotationsConfig.defaultActiveColor
    }

    /// Stores changes of annotations and remembers them, so that they can be undone.
    /// - parameter changes: Annotations by key, `nil` to delete one.
    private func apply(changes: [String: [String: Any]?], before: [String: [String: Any]?]? = nil, addToHistory: Bool = true, history: Bool = false) {
        guard !changes.isEmpty else { return }
        if addToHistory {
            var previous: [String: [String: Any]?] = [:]
            for key in changes.keys {
                if let before, let value = before[key] {
                    previous.updateValue(value, forKey: key)
                } else {
                    // An annotation which didn't exist is kept as `nil`, so that undoing its creation deletes it. Assigning `nil` through the
                    // subscript would leave the key out.
                    previous.updateValue(viewModel.state.annotations[key].map({ json(for: $0) }), forKey: key)
                }
            }
            undoSteps.append(HistoryStep(before: previous, after: changes))
            redoSteps = []
            reportUndoState()
        }

        let deleted = changes.filter({ $0.value == nil }).map({ $0.key })
        var saved = changes.compactMap({ $0.value })
        if !saved.isEmpty {
            let date = DateFormatter.iso8601WithFractionalSeconds.string(from: Date())
            for index in saved.indices where viewModel.state.annotations[(saved[index]["id"] as? String) ?? ""] != nil || history {
                saved[index]["dateModified"] = date
            }
            viewModel.process(action: .saveAnnotations(["annotations": saved, "history": history]))
        }
        if !deleted.isEmpty {
            viewModel.process(action: .removeAnnotationsFromDocument(deleted))
        }
    }

    private func reportUndoState() {
        viewModel.process(action: .setUndoState(canUndo: !undoSteps.isEmpty, canRedo: !redoSteps.isEmpty))
    }

    override func undo() {
        guard let step = undoSteps.popLast() else { return }
        forgetInkInProgress()
        redoSteps.append(step)
        apply(changes: step.before, addToHistory: false, history: true)
        reportUndoState()
    }

    override func redo() {
        guard let step = redoSteps.popLast() else { return }
        forgetInkInProgress()
        undoSteps.append(step)
        apply(changes: step.after, addToHistory: false, history: true)
        reportUndoState()
    }

    // MARK: - Text markup

    private func copySelectionWithCitation() {
        guard let document, let selection = pdfView.currentSelection, let text = selection.string, !text.isEmpty else { return }
        let pageIndex = selection.pages.first.map({ document.index(for: $0) })
        let pageLabel = pageIndex.flatMap({ $0 < pageLabels.count ? pageLabels[$0] : "\($0 + 1)" })
        parentDelegate?.copyQuotation(text: text, pageLabel: pageLabel)
    }

    private func annotateSelection(type: AnnotationType) {
        guard let selection = pdfView.currentSelection else { return }
        create(type: type, from: selection)
        pdfView.clearSelection()
    }

    private func create(type: AnnotationType, from selection: PDFSelection) {
        guard let document, viewModel.state.library.metadataEditable else { return }
        // Rects of each line, split by page
        var rectsByPage: [Int: [CGRect]] = [:]
        for line in selection.selectionsByLine() {
            for page in line.pages {
                let rect = line.bounds(for: page)
                guard rect.width > 0.5, rect.height > 0.5 else { continue }
                rectsByPage[document.index(for: page), default: []].append(rect)
            }
        }
        guard let pageIndex = rectsByPage.keys.min(), let rects = rectsByPage[pageIndex] else { return }
        var position: [String: Any] = ["rects": rects.map({ array(from: $0) })]
        // A selection which continues on the following page is stored as one annotation with two parts
        if let nextPageRects = rectsByPage[pageIndex + 1], !nextPageRects.isEmpty {
            position["nextPageRects"] = nextPageRects.map({ array(from: $0) })
        }
        let text = (selection.string ?? "").components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        let annotation = newAnnotation(
            type: type,
            pageIndex: pageIndex,
            position: position,
            sortRect: rects[0],
            color: color(for: type == .highlight ? .highlight : .underline),
            text: text
        )
        apply(changes: [(annotation["id"] as? String ?? ""): annotation])
    }

    // MARK: - Tools

    private func updateTools(state: HtmlEpubReaderState) {
        let editable = state.library.metadataEditable
        let tool = editable ? state.activeTool : nil
        pdfView.canAnnotate = editable

        let dragTools: [AnnotationTool] = [.highlight, .underline, .image, .eraser]
        toolPanRecognizer.isEnabled = tool.flatMap({ dragTools.contains($0) }) ?? false
        // With "Draw with Finger" off only a pencil draws and erases, fingers scroll
        let pencilOnly = !state.settings.drawWithFinger
        let touchTypes: [UITouch.TouchType] = (pencilOnly && tool == .eraser) ? [.pencil] : [.direct, .pencil, .indirectPointer]
        toolPanRecognizer.allowedTouchTypes = touchTypes.map({ NSNumber(value: $0.rawValue) })

        inkCanvasView.drawingGestureRecognizer.isEnabled = tool == .ink
        inkCanvasView.drawingPolicy = pencilOnly ? .pencilOnly : .anyInput
        // While drawing with a finger, two fingers scroll
        pdfScrollView?.panGestureRecognizer.minimumNumberOfTouches = (tool == .ink && !pencilOnly) ? 2 : 1
        updateInkTool()
    }

    private func updateInkTool() {
        guard viewModel.state.activeTool == .ink else { return }
        let color = viewModel.state.toolColors[.ink] ?? .black
        let size = viewModel.state.toolSizes[.ink] ?? 2
        let width = size * pdfView.scaleFactor
        if #available(iOS 17.0, *) {
            let range = PKInkingTool.InkType.monoline.validWidthRange
            inkCanvasView.tool = PKInkingTool(.monoline, color: color, width: min(max(width, range.lowerBound), range.upperBound))
        } else {
            inkCanvasView.tool = PKInkingTool(.pen, color: color, width: width)
        }
    }

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended, didLoadDocument else { return }
        let location = recognizer.location(in: pdfView)
        let state = viewModel.state

        guard let page = pdfView.page(for: location, nearest: false), let document else {
            deselect()
            parentDelegate?.toggleInterfaceVisibility()
            return
        }
        let point = pdfView.convert(location, to: page)
        let pageIndex = document.index(for: page)

        if state.library.metadataEditable, let tool = state.activeTool {
            switch tool {
            case .note:
                let size = Self.noteSize
                let rect = CGRect(x: point.x - size / 2, y: point.y - size / 2, width: size, height: size)
                let annotation = newAnnotation(type: .note, pageIndex: pageIndex, position: ["rects": [array(from: rect)]], sortRect: rect, color: color(for: .note))
                apply(changes: [(annotation["id"] as? String ?? ""): annotation])
                return

            case .freeText:
                askForText(pageIndex: pageIndex, point: point)
                return

            case .highlight, .underline, .image, .ink, .eraser:
                break
            }
        }

        if let key = annotationKey(at: point, pageIndex: pageIndex) {
            select(key: key)
            return
        }

        if state.selectedAnnotationKey != nil {
            deselect()
            return
        }
        // Taps on links and on text being selected are handled by PDFKit
        if pdfView.currentSelection == nil, page.annotation(at: point)?.type != "Link", state.activeTool == nil {
            parentDelegate?.toggleInterfaceVisibility()
        }
    }

    private func deselect() {
        guard viewModel.state.selectedAnnotationKey != nil else { return }
        viewModel.process(action: .hideAnnotationPopover)
        viewModel.process(action: .deselectSelectedAnnotation)
    }

    private func select(key: String) {
        guard let annotation = viewModel.state.annotations[key],
              let pageIndex = pageIndex(of: annotation),
              let page = document?.page(at: pageIndex),
              let bounds = boundingBox(of: annotation)
        else { return }
        viewModel.process(action: .selectAnnotationFromDocument(key: key))
        let rect = view.convert(pdfView.convert(bounds, from: page), from: pdfView)
        viewModel.process(action: .showAnnotationPopover(key: key, rect: rect))
    }

    /// The topmost annotation at a point of a page, the smallest one when several overlap.
    private func annotationKey(at point: CGPoint, pageIndex: Int) -> String? {
        var best: (key: String, area: CGFloat)?
        for (key, annotation) in viewModel.state.annotations {
            guard let annotationPage = self.pageIndex(of: annotation) else { continue }
            var hit = false
            if annotationPage == pageIndex {
                switch annotation.type {
                case .ink:
                    let lineWidth = number(annotation.position["width"]) ?? 2
                    let tolerance = max(lineWidth, 8 / pdfView.scaleFactor)
                    hit = paths(from: annotation.position["paths"]).contains(where: { path in
                        path.contains(where: { hypot($0.x - point.x, $0.y - point.y) <= tolerance })
                    })

                case .highlight, .underline:
                    hit = rects(from: annotation.position["rects"]).contains(where: { $0.insetBy(dx: -1, dy: -1).contains(point) })

                case .note, .image, .freeText:
                    hit = rects(from: annotation.position["rects"]).contains(where: { $0.insetBy(dx: -4, dy: -4).contains(point) })
                }
            } else if annotationPage + 1 == pageIndex {
                hit = rects(from: annotation.position["nextPageRects"]).contains(where: { $0.insetBy(dx: -1, dy: -1).contains(point) })
            }
            guard hit, let bounds = boundingBox(of: annotation) else { continue }
            let area = bounds.width * bounds.height
            if best == nil || area < best!.area {
                best = (key, area)
            }
        }
        return best?.key
    }

    private func askForText(pageIndex: Int, point: CGPoint) {
        let controller = UIAlertController(title: L10n.Pdf.AnnotationToolbar.text, message: nil, preferredStyle: .alert)
        controller.addTextField { $0.autocapitalizationType = .sentences }
        controller.addAction(UIAlertAction(title: L10n.cancel, style: .cancel))
        controller.addAction(UIAlertAction(title: L10n.ok, style: .default, handler: { [weak self, weak controller] _ in
            guard let self, let text = controller?.textFields?.first?.text, !text.isEmpty else { return }
            let fontSize = viewModel.state.toolSizes[.freeText] ?? 12
            let size = (text as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: fontSize)])
            let rect = CGRect(x: point.x, y: point.y - size.height / 2 - 2, width: ceil(size.width) + 8, height: ceil(size.height) + 4)
            let position: [String: Any] = ["rects": [array(from: rect)], "fontSize": Double(fontSize), "rotation": 0]
            let annotation = newAnnotation(type: .freeText, pageIndex: pageIndex, position: position, sortRect: rect, color: color(for: .freeText), comment: text)
            apply(changes: [(annotation["id"] as? String ?? ""): annotation])
        }))
        present(controller, animated: true)
    }

    @objc private func handleToolPan(_ recognizer: UIPanGestureRecognizer) {
        guard let tool = viewModel.state.activeTool, let document else { return }
        let location = recognizer.location(in: pdfView)

        switch recognizer.state {
        case .began:
            let start = CGPoint(x: location.x - recognizer.translation(in: pdfView).x, y: location.y - recognizer.translation(in: pdfView).y)
            guard let page = pdfView.page(for: start, nearest: true) else { return }
            dragStart = (page, pdfView.convert(start, to: page))
            erasedPaths = [:]
            erasedOriginals = [:]
            // swiftlint:disable:next fallthrough
            fallthrough

        case .changed:
            guard let dragStart else { return }
            let point = pdfView.convert(location, to: dragStart.page)
            switch tool {
            case .highlight, .underline:
                if let selection = dragStart.page.selection(from: dragStart.point, to: point) {
                    pdfView.setCurrentSelection(selection, animate: false)
                }

            case .image:
                let rect = CGRect(x: min(dragStart.point.x, point.x), y: min(dragStart.point.y, point.y), width: abs(point.x - dragStart.point.x), height: abs(point.y - dragStart.point.y))
                    .intersection(dragStart.page.bounds(for: .cropBox))
                if let dragPreview {
                    dragStart.page.removeAnnotation(dragPreview)
                }
                let preview = PDFKit.PDFAnnotation(bounds: rect, forType: .square, withProperties: nil)
                let border = PDFBorder()
                border.lineWidth = AnnotationsConfig.imageAnnotationLineWidth
                preview.border = border
                preview.color = pageColor(viewModel.state.toolColors[.image] ?? .systemYellow)
                dragStart.page.addAnnotation(preview)
                dragPreview = preview

            case .eraser:
                erase(at: point, pageIndex: document.index(for: dragStart.page))

            case .note, .ink, .freeText:
                break
            }

        case .ended:
            guard let dragStart else { return }
            let pageIndex = document.index(for: dragStart.page)
            switch tool {
            case .highlight, .underline:
                if let selection = pdfView.currentSelection {
                    create(type: tool == .highlight ? .highlight : .underline, from: selection)
                }
                pdfView.clearSelection()

            case .image:
                if let dragPreview {
                    let rect = dragPreview.bounds
                    dragStart.page.removeAnnotation(dragPreview)
                    self.dragPreview = nil
                    if rect.width > 4, rect.height > 4 {
                        let annotation = newAnnotation(type: .image, pageIndex: pageIndex, position: ["rects": [array(from: rect)]], sortRect: rect, color: color(for: .image))
                        apply(changes: [(annotation["id"] as? String ?? ""): annotation])
                    }
                }

            case .eraser:
                finishErasing()

            case .note, .ink, .freeText:
                break
            }
            self.dragStart = nil

        case .cancelled, .failed:
            if let dragPreview {
                dragPreview.page?.removeAnnotation(dragPreview)
                self.dragPreview = nil
            }
            if tool == .eraser {
                finishErasing()
            } else {
                pdfView.clearSelection()
            }
            dragStart = nil

        default:
            break
        }
    }

    // MARK: - Eraser

    private func erase(at point: CGPoint, pageIndex: Int) {
        let radius = (viewModel.state.toolSizes[.eraser] ?? 10) / 2
        for (key, annotation) in viewModel.state.annotations where annotation.type == .ink && self.pageIndex(of: annotation) == pageIndex {
            let lineWidth = number(annotation.position["width"]) ?? 2
            let current = erasedPaths[key] ?? paths(from: annotation.position["paths"])
            let reach = radius + lineWidth / 2
            guard current.contains(where: { $0.contains(where: { hypot($0.x - point.x, $0.y - point.y) <= reach }) }) else { continue }

            // Points under the eraser are removed, which splits their path
            var remaining: [[CGPoint]] = []
            for path in current {
                var run: [CGPoint] = []
                for pathPoint in path {
                    if hypot(pathPoint.x - point.x, pathPoint.y - point.y) <= reach {
                        if run.count > 1 {
                            remaining.append(run)
                        }
                        run = []
                    } else {
                        run.append(pathPoint)
                    }
                }
                if run.count > 1 {
                    remaining.append(run)
                }
            }

            if erasedOriginals[key] == nil {
                erasedOriginals[key] = json(for: annotation)
            }
            erasedPaths[key] = remaining

            // Show the result right away, it's stored when the drag ends
            if let existing = shown[key] {
                remove(existing)
            }
            var added: [PDFKit.PDFAnnotation] = []
            if !remaining.isEmpty, let page = document?.page(at: pageIndex) {
                let ink = inkAnnotation(paths: remaining, lineWidth: lineWidth, color: UIColor(hex: annotation.color))
                page.addAnnotation(ink)
                added = [ink]
            }
            shown[key] = Shown(signature: "erasing", annotations: added)
        }
        updateInkOverlays()
    }

    private func finishErasing() {
        guard !erasedPaths.isEmpty else { return }
        var changes: [String: [String: Any]?] = [:]
        var before: [String: [String: Any]?] = [:]
        for (key, paths) in erasedPaths {
            guard var annotation = erasedOriginals[key] else { continue }
            before[key] = annotation
            if paths.isEmpty {
                changes[key] = .some(nil)
                continue
            }
            var position = (annotation["position"] as? [String: Any]) ?? [:]
            position["paths"] = paths.map({ $0.flatMap({ [round3($0.x), round3($0.y)] }) })
            annotation["position"] = position
            changes[key] = annotation
        }
        erasedPaths = [:]
        erasedOriginals = [:]
        forgetInkInProgress()
        apply(changes: changes, before: before)
    }

    // MARK: - Ink

    private func handOverInkStrokes() {
        let strokes = inkCanvasView.drawing.strokes
        guard strokes.count > handedOverStrokeCount, let document else { return }
        let newStrokes = strokes[handedOverStrokeCount...]
        handedOverStrokeCount = strokes.count

        for stroke in newStrokes {
            let locations = stroke.path.interpolatedPoints(by: .distance(2)).map({ $0.location.applying(stroke.transform) })
            guard let first = locations.first else { continue }
            let viewPoints = locations.map({ pdfView.convert($0, from: inkCanvasView) })
            guard let page = pdfView.page(for: viewPoints[0], nearest: true) else { continue }
            _ = first
            let pageIndex = document.index(for: page)
            var points = viewPoints.map({ pdfView.convert($0, to: page) })
            if points.count == 1 {
                points.append(CGPoint(x: points[0].x + 0.1, y: points[0].y))
            }
            let path = points.flatMap({ [round3($0.x), round3($0.y)] })
            let width = Double(viewModel.state.toolSizes[.ink] ?? 2)
            let color = color(for: .ink)
            let strokeBounds = bounds(of: [points], lineWidth: CGFloat(width))

            // A stroke drawn right after another one nearby continues the same annotation
            if let lastInk, Date().timeIntervalSince(lastInk.date) < 10,
               let previous = pendingInk[lastInk.key] ?? viewModel.state.annotations[lastInk.key].map({ json(for: $0) }),
               var position = previous["position"] as? [String: Any],
               (position["pageIndex"] as? NSNumber)?.intValue == pageIndex,
               (previous["color"] as? String) == color,
               abs(Double(number(position["width"]) ?? 0) - width) < 0.001,
               let previousPaths = position["paths"] as? [[Double]],
               bounds(of: paths(from: previousPaths), lineWidth: CGFloat(width)).insetBy(dx: -50, dy: -50).intersects(strokeBounds) {
                var annotation = previous
                position["paths"] = previousPaths + [path]
                annotation["position"] = position
                let before: [String: [String: Any]?] = [lastInk.key: previous]
                pendingInk[lastInk.key] = annotation
                self.lastInk = (lastInk.key, Date())
                apply(changes: [lastInk.key: annotation], before: before)
                continue
            }

            let annotation = newAnnotation(type: .ink, pageIndex: pageIndex, position: ["paths": [path], "width": width], sortRect: strokeBounds, color: color)
            let key = annotation["id"] as? String ?? ""
            pendingInk = [key: annotation]
            lastInk = (key, Date())
            apply(changes: [key: annotation])
        }

        // The stroke stays on the canvas until its annotation is rendered. Should that not happen, it's removed anyway.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.removeHandedOverInkStrokes()
        }
    }

    /// The ink annotation being drawn, as it was last saved, by key, until the state has this version. The state has it only after it was stored.
    private var pendingInk: [String: [String: Any]] = [:]

    /// Once the state has the version of the ink annotation being drawn which was last saved, the next stroke continues the state's version.
    /// If the annotation is gone from the state, the next stroke starts a new one.
    private func updateInkInProgress(state: HtmlEpubReaderState) {
        guard let lastInk else { return }
        guard let annotation = state.annotations[lastInk.key] else {
            if pendingInk[lastInk.key] == nil {
                forgetInkInProgress()
            }
            return
        }
        guard let pending = pendingInk[lastInk.key] else { return }
        let pendingPaths = paths(from: (pending["position"] as? [String: Any])?["paths"])
        if paths(from: annotation.position["paths"]).count >= pendingPaths.count {
            pendingInk = [:]
        }
    }

    /// After the annotations were changed by something else than drawing (undo, redo, eraser, reload), the next stroke starts a new ink annotation,
    /// so that it doesn't continue an outdated version of the last one.
    private func forgetInkInProgress() {
        lastInk = nil
        pendingInk = [:]
    }

    private func removeHandedOverInkStrokes() {
        guard handedOverStrokeCount > 0 else { return }
        // The annotation of a stroke can be rendered while the canvas is still reporting the stroke. A drawing set then is not shown, and the
        // stroke would stay on screen over its annotation, so the canvas is cleared once it's done.
        DispatchQueue.main.async { [weak self] in
            guard let self, handedOverStrokeCount > 0, let inkCanvasView else { return }
            let strokes = inkCanvasView.drawing.strokes
            let removed = min(handedOverStrokeCount, strokes.count)
            handedOverStrokeCount = 0
            inkCanvasView.drawing = PKDrawing(strokes: Array(strokes.dropFirst(removed)))
        }
    }

    // MARK: - Search

    private func search(term: String) {
        guard let document, term != searchTerm else { return }
        searchTerm = term
        document.cancelFindString()
        pendingSearchResults = []
        document.beginFindString(term, withOptions: [.caseInsensitive, .diacriticInsensitive])
    }

    override func selectSearchResult(index: Int) {
        guard index < searchResults.count else { return }
        let selection = searchResults[index]
        pdfView.setCurrentSelection(selection, animate: true)
        pdfView.go(to: selection)
    }

    override func clearSearch() {
        document?.cancelFindString()
        searchTerm = nil
        searchResults = []
        pdfView.highlightedSelections = nil
        pdfView.clearSelection()
    }

    // MARK: - Navigation

    override func zoomIn() {
        pdfView.zoomIn(nil)
    }

    override func zoomOut() {
        pdfView.zoomOut(nil)
    }

    override func zoomReset() {
        pdfView.scaleFactor = pdfView.scaleFactorForSizeToFit
        pdfView.autoScales = true
        applyFitScale()
    }

    override func show(location: [String: Any]) {
        guard let document else { return }
        if let key = location["annotationID"] as? String {
            show(annotationKey: key)
            return
        }
        if let position = location["position"] as? [String: Any],
           let pageIndex = number(position["pageIndex"]).flatMap({ Int($0) }),
           let page = document.page(at: pageIndex) {
            let rects = rects(from: position["rects"])
            if rects.isEmpty {
                pdfView.go(to: page)
            } else {
                pdfView.go(to: rects.reduce(rects[0], { $0.union($1) }).insetBy(dx: 0, dy: -120), on: page)
            }
            return
        }
        guard let pageIndex = number(location["pageIndex"]).flatMap({ Int($0) }), let page = document.page(at: max(0, min(pageIndex, document.pageCount - 1))) else { return }
        if let top = number(location["top"]) {
            pdfView.go(to: PDFDestination(page: page, at: CGPoint(x: 0, y: top)))
        } else {
            pdfView.go(to: page)
        }
    }

    override func navigateBack() {
        pdfView.goBack(nil)
    }

    override func navigateForward() {
        pdfView.goForward(nil)
    }

    // MARK: - Sidebar

    override func renderThumbnails(pageIndexes: [Int], maxHeight: CGFloat) {
        guard document != nil else { return }
        for pageIndex in pageIndexes {
            thumbnailHeights[pageIndex] = maxHeight
            DispatchQueue.main.async { [weak self] in
                self?.renderThumbnail(pageIndex: pageIndex, maxHeight: maxHeight)
            }
        }
    }

    private func renderThumbnail(pageIndex: Int, maxHeight: CGFloat) {
        guard let page = document?.page(at: pageIndex) else { return }
        let bounds = page.bounds(for: .cropBox)
        guard bounds.height > 0 else { return }
        let scale = traitCollection.displayScale
        let height = maxHeight * scale
        let image = withInkDrawnOnPages({ page.thumbnail(of: CGSize(width: height * bounds.width / bounds.height, height: height), for: .cropBox) })
        let scaled = image.cgImage.map({ UIImage(cgImage: shownLikePages($0), scale: scale, orientation: .up) }) ?? image
        thumbnailRendered.onNext((pageIndex, scaled))
    }

    override func annotationPreview(for key: String) -> UIImage? {
        if let image = annotationPreviews[key] {
            return image
        }
        // The preview is reported after the caller had a chance to observe it
        DispatchQueue.main.async { [weak self] in
            self?.renderPreview(for: key)
        }
        return nil
    }

    private func renderPreview(for key: String) {
        guard let annotation = viewModel.state.annotations[key],
              annotation.type == .ink || annotation.type == .image,
              let pageIndex = pageIndex(of: annotation),
              let page = document?.page(at: pageIndex),
              let bounds = boundingBox(of: annotation)
        else { return }
        let rect = bounds.insetBy(dx: -4, dy: -4).intersection(page.bounds(for: .cropBox))
        guard rect.width > 0, rect.height > 0 else { return }
        let scale = min(3, 900 / max(rect.width, rect.height))
        let size = CGSize(width: rect.width * scale, height: rect.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let cgContext = context.cgContext
            // Page coordinates start at the bottom left
            cgContext.translateBy(x: 0, y: size.height)
            cgContext.scaleBy(x: scale, y: -scale)
            cgContext.translateBy(x: -rect.minX, y: -rect.minY)
            withInkDrawnOnPages({ page.draw(with: .cropBox, to: cgContext) })
        }
        let preview = image.cgImage.map({ UIImage(cgImage: shownLikePages($0), scale: traitCollection.displayScale, orientation: .up) }) ?? image
        annotationPreviews[key] = preview
        annotationPreviewRendered.onNext((key, preview))
    }

    override func setTextAnnotationFontSize(key: String, size: CGFloat) {
        guard let annotation = viewModel.state.annotations[key], annotation.type == .freeText else { return }
        var json = json(for: annotation)
        var position = annotation.position
        position["fontSize"] = Double(size)
        if let rect = rects(from: position["rects"]).first {
            let textSize = (annotation.comment as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: size)])
            let newRect = CGRect(x: rect.minX, y: rect.maxY - ceil(textSize.height) - 4, width: ceil(textSize.width) + 8, height: ceil(textSize.height) + 4)
            position["rects"] = [array(from: newRect)]
        }
        json["position"] = position
        apply(changes: [key: json])
    }

    override func mergeAnnotations(keys: [String]) {
        let annotations = keys.compactMap({ viewModel.state.annotations[$0] }).filter({ $0.type == .ink })
        guard annotations.count > 1, let first = annotations.first else { return }
        var merged = json(for: first)
        var position = first.position
        var allPaths: [[Double]] = []
        for annotation in annotations {
            allPaths += paths(from: annotation.position["paths"]).map({ $0.flatMap({ [round3($0.x), round3($0.y)] }) })
        }
        position["paths"] = allPaths
        merged["position"] = position
        var changes: [String: [String: Any]?] = [first.key: merged]
        for annotation in annotations.dropFirst() {
            changes[annotation.key] = .some(nil)
        }
        apply(changes: changes)
    }

    override func disableAnnotationTools() {
        guard let tool = viewModel.state.activeTool else { return }
        viewModel.process(action: .toggleTool(tool))
    }

    // MARK: - Read aloud

    var currentPageIndex: Int {
        guard let document, let page = pdfView?.currentPage else { return 0 }
        return document.index(for: page)
    }

    var pageCount: Int {
        return document?.pageCount ?? 0
    }

    private func markup(type: AnnotationType, rects: [CGRect], color: UIColor) -> PDFKit.PDFAnnotation? {
        guard !rects.isEmpty else { return nil }
        let bounds = rects.reduce(rects[0], { $0.union($1) })
        let markup = PDFKit.PDFAnnotation(bounds: bounds, forType: type == .underline ? .underline : .highlight, withProperties: nil)
        markup.quadrilateralPoints = rects.flatMap({ rect -> [NSValue] in
            let rect = rect.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
            return [
                NSValue(cgPoint: CGPoint(x: rect.minX, y: rect.maxY)),
                NSValue(cgPoint: CGPoint(x: rect.maxX, y: rect.maxY)),
                NSValue(cgPoint: CGPoint(x: rect.minX, y: rect.minY)),
                NSValue(cgPoint: CGPoint(x: rect.maxX, y: rect.minY))
            ]
        })
        let shownColor = pageColor(color)
        markup.color = type == .underline ? shownColor : shownColor.withAlphaComponent(0.5)
        return markup
    }

    /// Marks the text which is being read aloud and keeps it on screen.
    func updateReadAloudHighlight(rects: [CGRect], pageIndex: Int) {
        clearReadAloudHighlight()
        guard let page = document?.page(at: pageIndex), let highlight = markup(type: .highlight, rects: rects, color: UIColor(hex: "#aaaaff")) else { return }
        page.addAnnotation(highlight)
        readAloudHighlight = highlight
        // Follow the text only while its page is the one being viewed, so that the user can look elsewhere
        guard currentPageIndex == pageIndex else { return }
        let visible = pdfView.convert(highlight.bounds, from: page)
        if !pdfView.bounds.insetBy(dx: 0, dy: 100).intersects(visible) {
            pdfView.go(to: highlight.bounds.insetBy(dx: 0, dy: -150), on: page)
        }
    }

    func clearReadAloudHighlight() {
        readAloudHighlight?.page?.removeAnnotation(readAloudHighlight!)
        readAloudHighlight = nil
    }

    /// Shows the annotation which read aloud would create.
    func updateAnnotationPreview(rects: [CGRect], pageIndex: Int, tool: AnnotationTool, color: String) {
        clearAnnotationPreview()
        guard let page = document?.page(at: pageIndex), let preview = markup(type: tool == .underline ? .underline : .highlight, rects: rects, color: UIColor(hex: color)) else { return }
        page.addAnnotation(preview)
        readAloudAnnotationPreview = preview
    }

    func clearAnnotationPreview() {
        readAloudAnnotationPreview?.page?.removeAnnotation(readAloudAnnotationPreview!)
        readAloudAnnotationPreview = nil
    }

    /// Stores an annotation of text which was read aloud.
    func createAnnotation(tool: AnnotationTool, rects: [CGRect], pageIndex: Int, color: String) {
        guard let page = document?.page(at: pageIndex), !rects.isEmpty, viewModel.state.library.metadataEditable else { return }
        let text = rects.compactMap({ page.selection(for: $0)?.string })
            .joined(separator: " ")
            .components(separatedBy: .newlines)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        let annotation = newAnnotation(
            type: tool == .underline ? .underline : .highlight,
            pageIndex: pageIndex,
            position: ["rects": rects.map({ array(from: $0) })],
            sortRect: rects[0],
            color: color,
            text: text
        )
        apply(changes: [(annotation["id"] as? String ?? ""): annotation])
    }

    // MARK: - Structured document text, which only the web reader can display

    override func waitForSDTPack(completion: @escaping (Bool) -> Void) -> Bool {
        return false
    }

    override func setSDTPack(bytes: Data, packVersion: Int, schemaMajorVersion: Int, completion: ((Bool) -> Void)? = nil) {
        completion?(true)
    }

    override func setReadingModeEnabled(_ enabled: Bool, completion: @escaping (Bool) -> Void) {
        completion(false)
    }

    override func getReadAloudStartBlockIndex(completion: @escaping (Int?) -> Void) {
        completion(nil)
    }

    override func setReadAloudAnnotation(type: AnnotationTool, color: String, sdtStart: [Int], sdtEnd: [Int]) { }

    override func endReadAloudAnnotationSession(store: Bool) { }

    override func setReadAloudSpotlight(sdtStart: [Int], sdtEnd: [Int]) { }

    override func clearReadAloudSpotlight() { }
}

extension PDFKitDocumentViewController: PKCanvasViewDelegate {
    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        handOverInkStrokes()
    }
}

extension PDFKitDocumentViewController: PDFKit.PDFDocumentDelegate {
    func didMatchString(_ instance: PDFSelection) {
        pendingSearchResults.append(instance)
    }

    func documentDidEndDocumentFind(_ notification: Notification) {
        searchResults = pendingSearchResults
        pendingSearchResults = []
        for selection in searchResults {
            selection.color = searchResultColor
        }
        pdfView.highlightedSelections = searchResults

        let snippets = searchResults.map({ selection -> String in
            guard let snippet = selection.copy() as? PDFSelection else { return selection.string ?? "" }
            snippet.extend(atStart: 30)
            snippet.extend(atEnd: 60)
            return (snippet.string ?? "").components(separatedBy: .newlines).joined(separator: " ")
        })
        viewModel.process(action: .processDocumentSearchResults(data: ["params": ["snippets": snippets]]))
    }
}

extension PDFKitDocumentViewController: PDFViewDelegate {
    func pdfViewWillClick(onLink sender: PDFView, with url: URL) {
        parentDelegate?.show(url: url)
    }
}

extension PDFKitDocumentViewController: PDFPageOverlayViewProvider {
    func pdfView(_ view: PDFView, overlayViewFor page: PDFPage) -> UIView? {
        let overlay = InkOverlayView()
        overlay.page = page
        inkOverlays.add(overlay)
        update(inkOverlay: overlay, of: page)
        return overlay
    }

    func pdfView(_ pdfView: PDFView, willEndDisplayingOverlayView overlayView: UIView, for page: PDFPage) {
        // The overlay stays among `inkOverlays` until it's released, so that it's up to date should PDFKit show it again
    }
}

extension PDFKitDocumentViewController: UIEditMenuInteractionDelegate {
    func editMenuInteraction(_ interaction: UIEditMenuInteraction, targetRectFor configuration: UIEditMenuConfiguration) -> CGRect {
        // The menu avoids covering the selection. Its actions come from the responder chain, as in the menu UIKit shows for touch.
        return selectionRect() ?? .null
    }
}

extension PDFKitDocumentViewController: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        // A drag with a tool is exclusive, the tap goes along with PDFKit's own recognizers
        return gestureRecognizer !== toolPanRecognizer
    }
}

/// An ink annotation which the reader draws itself, in an `InkOverlayView` over its page. PDFKit keeps the drawing of an annotation, of a standard
/// ink annotation and of a custom one alike, as an image with a pixel for each PDF point and scales it up to the page on screen, so strokes look
/// pixelated. The annotation draws only into images of pages which the reader makes itself (thumbnails, annotation previews).
private final class VectorInkAnnotation: PDFKit.PDFAnnotation {
    /// Set on the main thread while the reader renders an image of a page there, which has no overlay.
    static var drawsStrokes = false

    /// Points of the strokes, in page coordinates.
    var strokes: [[CGPoint]] = []
    var strokeWidth: CGFloat = 2

    /// A smooth line through the points of the strokes, which were sampled along them, as `transform` places them.
    static func path(of strokes: [[CGPoint]], transform: (CGPoint) -> CGPoint) -> CGPath {
        let path = CGMutablePath()
        for stroke in strokes where !stroke.isEmpty {
            let points = stroke.map(transform)
            path.move(to: points[0])
            if points.count < 3 {
                // A dot or a single segment
                path.addLine(to: points.count == 1 ? CGPoint(x: points[0].x + 0.1, y: points[0].y) : points[1])
                continue
            }
            // Curves through the middles of the segments, with the points as their control points, in place of the corners of a polyline
            for index in 1..<(points.count - 1) {
                let middle = CGPoint(x: (points[index].x + points[index + 1].x) / 2, y: (points[index].y + points[index + 1].y) / 2)
                path.addQuadCurve(to: middle, control: points[index])
            }
            path.addLine(to: points[points.count - 1])
        }
        return path
    }

    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        // PDFKit renders the pages on screen on other threads, also while the reader renders an image, and it must not get the strokes then
        guard Thread.isMainThread, Self.drawsStrokes, !strokes.isEmpty else { return }
        context.saveGState()
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(strokeWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.addPath(Self.path(of: strokes, transform: { $0 }))
        context.strokePath()
        context.restoreGState()
    }
}

/// Draws the ink annotations of a page over it, as shapes which stay sharp at any zoom.
private final class InkOverlayView: UIView {
    struct Ink {
        let strokes: [[CGPoint]]
        let width: CGFloat
        let color: UIColor
    }

    weak var page: PDFPage?
    private var inks: [Ink] = []
    /// Places a point of the page in this view.
    private var place: ((CGPoint) -> CGPoint)?
    private var shapeLayers: [CAShapeLayer] = []
    private var lastBounds: CGRect = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isOpaque = false
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func set(inks: [Ink], place: @escaping (CGPoint) -> CGPoint) {
        self.inks = inks
        self.place = place
        render()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds != lastBounds else { return }
        render()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        render()
    }

    /// Draws the shapes again for the current size and zoom of the page.
    func render() {
        guard window != nil, let place else { return }
        lastBounds = bounds
        // The page is zoomed by a transform of a view above this one, so the shapes are rasterized for the size they have on screen.
        let zoom = max(1, convert(CGRect(x: 0, y: 0, width: 1, height: 1), to: nil).width)
        let scale = (window?.screen.scale ?? 2) * zoom
        // Length of a PDF point in this view
        let origin = place(.zero)
        let unit = place(CGPoint(x: 1, y: 0))
        let pointLength = hypot(unit.x - origin.x, unit.y - origin.y)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        while shapeLayers.count > inks.count {
            shapeLayers.removeLast().removeFromSuperlayer()
        }
        while shapeLayers.count < inks.count {
            let shapeLayer = CAShapeLayer()
            shapeLayer.fillColor = nil
            shapeLayer.lineCap = .round
            shapeLayer.lineJoin = .round
            layer.addSublayer(shapeLayer)
            shapeLayers.append(shapeLayer)
        }
        for (ink, shapeLayer) in zip(inks, shapeLayers) {
            let lineWidth = ink.width * pointLength
            let path = VectorInkAnnotation.path(of: ink.strokes, transform: place)
            // The layer covers only its strokes, so that it's small however far the page is zoomed in
            let frame = path.boundingBoxOfPath.insetBy(dx: -lineWidth, dy: -lineWidth)
            var toLayer = CGAffineTransform(translationX: -frame.minX, y: -frame.minY)
            shapeLayer.frame = frame
            shapeLayer.path = path.copy(using: &toLayer)
            shapeLayer.lineWidth = lineWidth
            shapeLayer.strokeColor = ink.color.cgColor
            shapeLayer.contentsScale = scale
        }
        CATransaction.commit()
    }
}
