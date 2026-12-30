//
//  HtmlEpubDocumentViewController.swift
//  Zotero
//
//  Created by Michal Rentka on 05.09.2023.
//  Copyright © 2023 Corporation for Digital Scholarship. All rights reserved.
//

import PencilKit
import UIKit
import WebKit

import CocoaLumberjackSwift
import RxSwift

/// State of handing the structured-document-text pack over to the reader's view.
private enum SDTPackState {
    /// Not handed over.
    case none
    /// Requested before the view was created, handed over once it is.
    case waitingForView(ReaderSDTPack)
    /// Being handed over.
    case sending(ReaderSDTPack)
    /// Handed over, the reader's view has the pack.
    case set
}

private struct ReaderSDTPack {
    let bytes: Data
    let packVersion: Int
    let schemaMajorVersion: Int
}

class HtmlEpubDocumentViewController: ReaderDocumentViewController {
    enum JSHandlers: String, CaseIterable {
        case text = "textHandler"
        case log = "logHandler"
    }

    /// State of an active read-aloud highlight session. The annotation is created by the reader, so that the user sees it
    /// while the session is active, but it's stored in the database only when the session ends. The latest annotation
    /// reported by the reader is therefore kept here, because the reader's own (debounced) saves are ignored.
    private struct ReadAloudAnnotationSession {
        enum PendingEnd {
            case store
            case discard
        }

        /// Key assigned to the annotation by the reader. `nil` until the reader responds to the first request.
        var key: String?
        /// Latest annotation reported by the reader.
        var annotation: [String: Any]?
        /// Identifier of the request which is currently in flight, `nil` when the reader responded to all requests.
        var requestID: Int?
        /// Latest params requested while a request was in flight. Sent as soon as the reader responds.
        var pendingParams: [String: Any]?
        /// Set when the session ended while a request was in flight. Performed as soon as the reader responds.
        var pendingEnd: PendingEnd?
    }

    private let viewModel: ViewModel<HtmlEpubReaderActionHandler>
    private let disposeBag: DisposeBag
    /// Layout of PDF pages last applied. A change of it changes how wide the content is, so the pages are fitted again.
    private var lastPdfLayout: String?
    /// Images of ink and image annotations rendered by the reader, by annotation key.
    private var annotationPreviews: [String: UIImage] = [:]
    private var requestedAnnotationPreviews: Set<String> = []

    private weak var webView: WKWebView!
    /// Draws pen strokes of the ink tool in PDFs natively, for lower latency than the web view offers. A finished stroke is handed to the
    /// reader, which stores it as an ink annotation and renders it, and is then removed from the canvas.
    private weak var inkCanvasView: PKCanvasView?
    /// Whether the reader was told to leave pen strokes of the ink tool to `inkCanvasView`.
    private var isNativeInkEnabled = false
    /// Number of points of the web view a PDF point takes up, `nil` until reported by the reader.
    private var pdfPointSize: CGFloat?
    /// Number of strokes at the start of the canvas' drawing which were already handed to the reader.
    private var handedOverStrokeCount = 0
    private var webViewHandler: WebViewHandler!
    override var containerInsets: NSDirectionalEdgeInsets? {
        didSet {
            applyContainerInsetsIfInitialized()
        }
    }
    private var isReaderInitialized: Bool
    /// Pending read-aloud bridge requests, keyed by the `requestID` sent to the reader and resolved on the matching
    /// response event (e.g. `onReadAloudStartBlockIndex`).
    private var readAloudStartBlockIndexRequests: [Int: (Int?) -> Void] = [:]
    /// Pending reading mode toggle requests, resolved on the matching `onReadingModeEnabled` response event.
    private var readingModeRequests: [Int: (Bool) -> Void] = [:]
    private var nextReaderRequestID = 0
    private var readAloudAnnotationSession: ReadAloudAnnotationSession?
    /// Handover of the structured-document-text pack to the reader's current view. The reader resets its SDT session on
    /// every `setSDTPack`, discarding the materialized document, so the pack is handed over only once per view and shared
    /// by all its consumers (read aloud, reading mode).
    private var sdtPackState: SDTPackState = .none
    /// Completions waiting for the current handover, all called with its result.
    private var sdtPackCompletions: [(Bool) -> Void] = []
    /// Incremented whenever the view is created, so that results of handovers to a previous view are ignored.
    private var viewGeneration: Int = 0
    /// Indicates whether `createView` was already called, so that calls which need the view aren't made before it.
    private var didCreateView: Bool = false
    private var didAskForPassword = false

    init(viewModel: ViewModel<HtmlEpubReaderActionHandler>) {
        self.viewModel = viewModel
        disposeBag = DisposeBag()
        isReaderInitialized = false
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        view = UIView()
        view.backgroundColor = .systemBackground
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        observeViewModel()
        setupWebView()
        viewModel.process(action: .initialiseReader)

        func observeViewModel() {
            viewModel.stateObservable
                .observe(on: MainScheduler.instance)
                .subscribe(onNext: { [weak self] state in
                    self?.process(state: state)
                })
                .disposed(by: disposeBag)
        }

        func setupWebView() {
            let configuration = WKWebViewConfiguration()
            configuration.preferences.setValue(true, forKey: "allowFileAccessFromFileURLs")
            let webView = HtmlEpubWebView(configuration: configuration, customMenuBuilder: { [weak self] isPointer in
                guard let self else { return [] }
                var menuActions: [UIMenuElement] = []
                // A pointer gets a context menu, which shows the highlight colors as swatches, as Preview does
                if isPointer, #available(iOS 17.0, *) {
                    menuActions.append(SelectionAnnotationMenu.palette(
                        highlight: { [weak self] hex in self?.annotateSelection(type: .highlight, color: hex) },
                        underline: { [weak self] in self?.annotateSelection(type: .underline, color: nil) }
                    ))
                } else {
                    menuActions.append(UIAction(title: L10n.Pdf.highlight) { [weak self] _ in self?.annotateSelection(type: .highlight, color: nil) })
                    menuActions.append(UIAction(title: L10n.Pdf.underline) { [weak self] _ in self?.annotateSelection(type: .underline, color: nil) })
                }
                if viewModel.state.parentKey != nil {
                    menuActions.append(UIAction(title: L10n.Citation.copyWithCitation, image: UIImage(systemName: "quote.opening")) { [weak self] _ in
                        guard let self, let annotation = viewModel.state.selectedTextParams?["annotation"] as? [String: Any],
                              let text = annotation["text"] as? String, !text.isEmpty
                        else { return }
                        let pageLabel = (annotation["pageLabel"] as? String).flatMap({ $0.isEmpty ? nil : $0 })
                        parentDelegate?.copyQuotation(text: text, pageLabel: pageLabel)
                    })
                }
                if parentDelegate?.isReadAloudAvailable == true {
                    menuActions.append(UIAction(title: L10n.Speech.speak, image: UIImage(systemName: "speaker.wave.2")) { [weak self] _ in
                        guard let self else { return }
                        // The reader already reported the selection's source position with the selection popup; it's mapped
                        // to an SDT position later, once read aloud has handed the reader the SDT pack.
                        let annotation = viewModel.state.selectedTextParams?["annotation"] as? [String: Any]
                        parentDelegate?.startReadAloudFromSelection(sourcePosition: annotation?["position"] as? ReaderSourcePosition)
                        deselectText()
                    })
                }
                return menuActions
            })
            // WebKit selects the text at the point of a secondary click before showing its menu, even inside the selection
            webView.secondaryPressBegan = { [weak self] in
                guard let self else { return }
                webViewHandler.call(javascript: "window._view._view?.keepTextSelectionForContextMenu?.();").subscribe().disposed(by: disposeBag)
            }
            webView.translatesAutoresizingMaskIntoConstraints = false
            webView.isOpaque = false
            webView.scrollView.contentInsetAdjustmentBehavior = .never
            if #available(iOS 16.4, *) {
                webView.isInspectable = true
            }
            view.addSubview(webView)

            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: webView.topAnchor),
                view.bottomAnchor.constraint(equalTo: webView.bottomAnchor),
                view.safeAreaLayoutGuide.leadingAnchor.constraint(equalTo: webView.leadingAnchor),
                view.safeAreaLayoutGuide.trailingAnchor.constraint(equalTo: webView.trailingAnchor)
            ])
            // A pinch on a trackpad doesn't reach the web content as touch events, so the reader can't see it. Pinches on the screen are handled
            // by the reader itself.
            let trackpadPinchRecognizer = UIPinchGestureRecognizer(target: self, action: #selector(handleTrackpadPinch(_:)))
            trackpadPinchRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
            trackpadPinchRecognizer.delegate = self
            webView.addGestureRecognizer(trackpadPinchRecognizer)

            if #available(iOS 17.0, *) {
                // The canvas only shows the strokes. Its recognizer is attached to the container, so that fingers still reach the web view
                // and the web view's handling of touches doesn't get in the way of drawing.
                let canvasView = PKCanvasView()
                canvasView.translatesAutoresizingMaskIntoConstraints = false
                canvasView.backgroundColor = .clear
                canvasView.isOpaque = false
                canvasView.isUserInteractionEnabled = false
                canvasView.drawingPolicy = .pencilOnly
                // PencilKit adjusts ink colors in dark mode, but the stroke has to match what the reader renders afterwards
                canvasView.overrideUserInterfaceStyle = .light
                canvasView.delegate = self
                canvasView.drawingGestureRecognizer.isEnabled = false
                view.addSubview(canvasView)
                view.addGestureRecognizer(canvasView.drawingGestureRecognizer)
                NSLayoutConstraint.activate([
                    canvasView.topAnchor.constraint(equalTo: webView.topAnchor),
                    canvasView.bottomAnchor.constraint(equalTo: webView.bottomAnchor),
                    canvasView.leadingAnchor.constraint(equalTo: webView.leadingAnchor),
                    canvasView.trailingAnchor.constraint(equalTo: webView.trailingAnchor)
                ])
                inkCanvasView = canvasView
            }

            self.webView = webView
            webViewHandler = WebViewHandler(webView: webView, javascriptHandlers: JSHandlers.allCases.map({ $0.rawValue }))
            webViewHandler.receivedMessageHandler = { [weak self] handler, message in
                self?.process(handler: handler, message: message)
            }
        }
    }

    // MARK: - Actions

    override func zoomIn() {
        webViewHandler.call(javascript: "window._view.zoomIn();").subscribe().disposed(by: disposeBag)
    }

    override func zoomOut() {
        webViewHandler.call(javascript: "window._view.zoomOut();").subscribe().disposed(by: disposeBag)
    }

    override func zoomReset() {
        webViewHandler.call(javascript: "window._view.zoomReset();").subscribe().disposed(by: disposeBag)
    }

    @objc private func handleTrackpadPinch(_ recognizer: UIPinchGestureRecognizer) {
        let javascript: String
        switch recognizer.state {
        case .began:
            let location = recognizer.location(in: webView)
            javascript = "window._view.startPinchZoom(\(location.x), \(location.y)); window._view.updatePinchZoom(\(recognizer.scale));"

        case .changed:
            javascript = "window._view.updatePinchZoom(\(recognizer.scale));"

        case .ended, .cancelled, .failed:
            javascript = "window._view.endPinchZoom();"

        default:
            return
        }
        webViewHandler.call(javascript: javascript).subscribe().disposed(by: disposeBag)
    }

    override func show(location: [String: Any]) {
        webViewHandler.call(javascript: "navigate({ location: \(WebViewEncoder.encodeAsJSONForJavascript(location)) });").subscribe().disposed(by: disposeBag)
    }

    override func selectSearchResult(index: Int) {
        webViewHandler.call(javascript: "window._view.find({ index: \(index) });").subscribe().disposed(by: disposeBag)
    }

    override func clearSearch() {
        webViewHandler.call(javascript: "window._view.find();").subscribe().disposed(by: disposeBag)
    }

    /// Annotates the selected text in a color, or in its tool's color when nil.
    private func annotateSelection(type: AnnotationType, color: String?) {
        viewModel.process(action: .createAnnotationFromSelection(type, color: color))
        deselectText()
    }

    private func deselectText() {
        webViewHandler.call(javascript: "window._view.selectAnnotations([]);").subscribe().disposed(by: disposeBag)
    }

    // MARK: - Structured document text

    /// Waits for the structured-document-text pack which was already handed over, or is being handed over, to the reader.
    /// - parameter completion: Called with whether the reader has the pack. Not called if this returns `false`.
    /// - returns: `false` if the pack wasn't handed over, so the caller has to provide it with `setSDTPack`.
    override func waitForSDTPack(completion: @escaping (Bool) -> Void) -> Bool {
        switch sdtPackState {
        case .none:
            return false

        case .set:
            completion(true)

        case .waitingForView, .sending:
            sdtPackCompletions.append(completion)
        }
        return true
    }

    /// Hands the structured-document-text pack to the reader so it can map positions, create annotations from SDT
    /// positions and render reading mode.
    ///
    /// The pack is handed over only for the first consumer which asks for it, the rest wait for the same handover.
    /// `completion` reports whether the reader has the pack, so a consumer can wait for it before making a call which
    /// needs it.
    override func setSDTPack(bytes: Data, packVersion: Int, schemaMajorVersion: Int, completion: ((Bool) -> Void)? = nil) {
        switch sdtPackState {
        case .set:
            completion?(true)

        case .waitingForView, .sending:
            if let completion {
                sdtPackCompletions.append(completion)
            }

        case .none:
            if let completion {
                sdtPackCompletions.append(completion)
            }
            let pack = ReaderSDTPack(bytes: bytes, packVersion: packVersion, schemaMajorVersion: schemaMajorVersion)
            if didCreateView {
                send(pack: pack)
            } else {
                // The reader has no view to store the pack in yet. In standalone reading mode the pack is what creates
                // it, so the extraction can finish before the view is requested.
                sdtPackState = .waitingForView(pack)
            }
        }
    }

    private func send(pack: ReaderSDTPack) {
        sdtPackState = .sending(pack)
        let generation = viewGeneration
        webViewHandler.call(javascript: "setSDTPack({ bytes: \(WebViewEncoder.encodeForJavascript(pack.bytes)), packVersion: \(pack.packVersion), schemaMajorVersion: \(pack.schemaMajorVersion) });")
            .observe(on: MainScheduler.instance)
            .subscribe(
                onSuccess: { [weak self] _ in
                    self?.finishSending(generation: generation, didSet: true)
                },
                onFailure: { [weak self] error in
                    DDLogError("HtmlEpubDocumentViewController: setting SDT pack failed - \(error)")
                    self?.finishSending(generation: generation, didSet: false)
                }
            )
            .disposed(by: disposeBag)
    }

    private func finishSending(generation: Int, didSet: Bool) {
        // The view was created again in the meantime, the pack is handed over to the new view.
        guard generation == viewGeneration else { return }
        // A failed handover can be retried, the reader has no pack.
        sdtPackState = didSet ? .set : .none
        let completions = sdtPackCompletions
        sdtPackCompletions = []
        for completion in completions {
            completion(didSet)
        }
    }

    /// Hands the pack over to a newly created view. A new view starts with a fresh SDT session, so a pack which is set
    /// is handed over again only when its consumers ask for it. A pack which wasn't set yet is handed over to the new view,
    /// so that its waiting consumers get the result for it.
    private func viewCreated() {
        viewGeneration += 1
        didCreateView = true
        // The reader can't apply the insets before it has a view, the new view needs them.
        applyContainerInsetsIfInitialized()
        switch sdtPackState {
        case .none:
            break

        case .set:
            sdtPackState = .none

        case .waitingForView(let pack), .sending(let pack):
            send(pack: pack)
        }
    }

    // MARK: - Reading Mode

    /// Answers an `onRequestPageRegionImages` request of standalone reading mode with one image per requested region.
    private func sendPageRegionImages(requestID: Int, pageIndex: Int, rects: [[Double]], scale: Double) {
        guard let pageRegionRenderer else {
            DDLogWarn("HtmlEpubDocumentViewController: no page region renderer, reporting empty images")
            // Always respond, the reader waits for an image per requested region.
            send(pageRegionImages: [String](repeating: "", count: rects.count), requestID: requestID)
            return
        }

        pageRegionRenderer.renderPageRegions(pageIndex: pageIndex, rects: rects, scale: scale) { [weak self] images in
            // Images are reported on a background queue. They're encoded there too, since the payload can be several MB.
            let script = Self.pageRegionImagesScript(images: images, requestID: requestID)
            DispatchQueue.main.async {
                self?.call(pageRegionImagesScript: script)
            }
        }
    }

    private func send(pageRegionImages images: [String], requestID: Int) {
        call(pageRegionImagesScript: Self.pageRegionImagesScript(images: images, requestID: requestID))
    }

    private static func pageRegionImagesScript(images: [String], requestID: Int) -> String {
        // The reader hands these straight to the view instead of decoding them, so they're inlined as a JSON array.
        let payload = WebViewEncoder.encodeAsInlineJSONForJavascript(images)
        return "setPageRegionImages({ requestID: \(requestID), images: \(payload) });"
    }

    private func call(pageRegionImagesScript script: String) {
        webViewHandler.call(javascript: script)
            .observe(on: MainScheduler.instance)
            .subscribe(onFailure: { error in
                DDLogError("HtmlEpubDocumentViewController: setting page region images failed - \(error)")
            })
            .disposed(by: disposeBag)
    }

    /// Enables or disables reading mode, which renders the document's structured text as reflowable HTML over the
    /// (hidden) base view inside the same web view. Enabling needs the SDT pack, so `setSDTPack` has to have run first.
    ///
    /// Resolved asynchronously via the `onReadingModeEnabled` event, keyed by `requestID`. The reader reports whether
    /// reading mode is enabled *after* the attempt, so `completion` can report `false` for an enable request which
    /// failed, for example when the structured text is unavailable.
    override func setReadingModeEnabled(_ enabled: Bool, completion: @escaping (Bool) -> Void) {
        let requestID = nextReaderRequestID
        nextReaderRequestID += 1
        readingModeRequests[requestID] = completion
        webViewHandler.call(javascript: "setReadingModeEnabled({ enabled: \(enabled), requestID: \(requestID) });")
            .observe(on: MainScheduler.instance)
            .subscribe(onFailure: { [weak self] error in
                DDLogError("HtmlEpubDocumentViewController: setting reading mode enabled failed - \(error)")
                self?.readingModeRequests.removeValue(forKey: requestID)?(false)
            })
            .disposed(by: disposeBag)
    }

    /// Fetches the structured-document-text block index currently in view (read fresh, so read-aloud can start where the
    /// reader is). Resolved asynchronously via the `onReadAloudStartBlockIndex` event, keyed by `requestID`.
    override func getReadAloudStartBlockIndex(completion: @escaping (Int?) -> Void) {
        let requestID = nextReaderRequestID
        nextReaderRequestID += 1
        readAloudStartBlockIndexRequests[requestID] = completion
        webViewHandler.call(javascript: "getReadAloudStartBlockIndex({ requestID: \(requestID) });")
            .observe(on: MainScheduler.instance)
            .subscribe(onFailure: { [weak self] error in
                DDLogError("HtmlEpubDocumentViewController: getting read aloud start block index failed - \(error)")
                self?.readAloudStartBlockIndexRequests.removeValue(forKey: requestID)?(nil)
            })
            .disposed(by: disposeBag)
    }

    /// Creates or resizes/restyles the highlight-session annotation spanning `sdtStart`…`sdtEnd`. The annotation is only
    /// rendered in the document while the session is active, it's stored in the database when the session ends
    /// (`endReadAloudAnnotationSession(store: true)`).
    ///
    /// The first call of a session starts it. Only one request can be in flight at a time, because the reader assigns the
    /// annotation key and it has to be known before the annotation can be resized instead of created again. While a
    /// request is in flight only the latest requested range is remembered and sent when the reader responds.
    override func setReadAloudAnnotation(type: AnnotationTool, color: String, sdtStart: [Int], sdtEnd: [Int]) {
        let readerType: String
        switch type {
        case .highlight:
            readerType = "highlight"

        case .underline:
            readerType = "underline"

        case .eraser, .image, .ink, .freeText, .note:
            return
        }
        // The reader uses `startPosition.start` and `endPosition.end`; the two inner endpoints are unused.
        let params: [String: Any] = [
            "type": readerType,
            "color": color,
            "startPosition": ["start": sdtStart, "end": sdtStart],
            "endPosition": ["start": sdtEnd, "end": sdtEnd]
        ]

        if var session = readAloudAnnotationSession {
            guard session.pendingEnd == nil else { return }
            if session.requestID != nil {
                session.pendingParams = params
                readAloudAnnotationSession = session
                return
            }
            send(readAloudAnnotationParams: params)
            return
        }

        // The session has to be started in the view model before the reader is asked to create the annotation, so that
        // its saves are ignored. The reader can report them synchronously, before it responds with the annotation.
        readAloudAnnotationSession = ReadAloudAnnotationSession()
        viewModel.process(action: .startReadAloudAnnotationSession)
        send(readAloudAnnotationParams: params)
    }

    private func send(readAloudAnnotationParams params: [String: Any]) {
        guard var session = readAloudAnnotationSession else { return }
        var params = params
        if let key = session.key {
            params["id"] = key
        }
        let requestID = nextReaderRequestID
        nextReaderRequestID += 1
        session.requestID = requestID
        readAloudAnnotationSession = session
        webViewHandler.call(javascript: "setReadAloudAnnotation({ params: \(WebViewEncoder.encodeAsJSONForJavascript(params)), requestID: \(requestID) });")
            .observe(on: MainScheduler.instance)
            .subscribe(onFailure: { [weak self] error in
                DDLogError("HtmlEpubDocumentViewController: setting read aloud annotation failed - \(error)")
                self?.process(readAloudAnnotation: nil, requestID: requestID)
            })
            .disposed(by: disposeBag)
    }

    /// Ends the highlight session. `store: true` stores the annotation reported by the reader in the database (the single
    /// write of a session), `store: false` discards it and removes it from the document.
    ///
    /// Called for both a confirmed and a discarded session, in this order, so the first call decides the outcome.
    override func endReadAloudAnnotationSession(store: Bool) {
        guard var session = readAloudAnnotationSession, session.pendingEnd == nil else { return }

        if session.requestID != nil {
            // Wait for the reader to respond, otherwise the last change would be lost and the key of the annotation
            // which has to be removed from the document may not be known yet.
            session.pendingEnd = store ? .store : .discard
            session.pendingParams = nil
            readAloudAnnotationSession = session
            return
        }

        readAloudAnnotationSession = nil

        if !store, let key = session.key {
            webViewHandler.call(javascript: "unsetReadAloudAnnotation({ key: '\(key)' });")
                .subscribe(onFailure: { error in
                    DDLogError("HtmlEpubDocumentViewController: unsetting read aloud annotation failed - \(error)")
                })
                .disposed(by: disposeBag)
        }

        viewModel.process(action: .endReadAloudAnnotationSession(annotation: store ? session.annotation : nil, key: session.key))
    }

    /// Processes the reader's response to `setReadAloudAnnotation` - caches the annotation, so that it can be stored when
    /// the session ends, and performs whatever was requested while the request was in flight.
    private func process(readAloudAnnotation annotation: [String: Any]?, requestID: Int) {
        guard var session = readAloudAnnotationSession, session.requestID == requestID else { return }
        session.requestID = nil
        if let annotation, let key = annotation["id"] as? String {
            session.key = key
            session.annotation = annotation
        } else {
            DDLogWarn("HtmlEpubDocumentViewController: reader didn't create read aloud annotation")
        }
        readAloudAnnotationSession = session

        if let pendingEnd = session.pendingEnd {
            readAloudAnnotationSession?.pendingEnd = nil
            endReadAloudAnnotationSession(store: pendingEnd == .store)
            return
        }

        if let params = session.pendingParams {
            readAloudAnnotationSession?.pendingParams = nil
            send(readAloudAnnotationParams: params)
        }
    }

    /// Spotlights the currently-read segment (`sdtStart`…`sdtEnd`) in the reader. The reader maps the SDT position to a
    /// selector, draws the spotlight, and scrolls it into view if needed. Fire-and-forget.
    override func setReadAloudSpotlight(sdtStart: [Int], sdtEnd: [Int]) {
        let anchor: [String: Any] = ["start": sdtStart, "end": sdtEnd]
        webViewHandler.call(javascript: "setReadAloudSpotlight({ anchor: \(WebViewEncoder.encodeAsJSONForJavascript(anchor)) });")
            .observe(on: MainScheduler.instance)
            .subscribe(onFailure: { error in
                DDLogError("HtmlEpubDocumentViewController: setting read aloud spotlight failed - \(error)")
            })
            .disposed(by: disposeBag)
    }

    /// Clears the read-aloud spotlight in the reader.
    override func clearReadAloudSpotlight() {
        // Read aloud reports it's stopped as the reader is set up, before the page has loaded, when there is nothing to clear yet
        webViewHandler.call(javascript: "window.setReadAloudSpotlight?.({});")
            .subscribe(onFailure: { error in
                DDLogError("HtmlEpubDocumentViewController: clearing read aloud spotlight failed - \(error)")
            })
            .disposed(by: disposeBag)
    }

    private func process(state: HtmlEpubReaderState) {
        if state.changes.contains(.readerInitialised) {
            setWebViewInterfaceStyle(to: state.settings.appearance, userInterfaceStyle: state.interfaceStyle)
            webViewHandler.load(fileUrl: state.readerFile.createUrl()).subscribe().disposed(by: disposeBag)
            return
        }

        if let data = state.documentData {
            load(documentData: data)
            return
        }

        if let update = state.documentUpdate {
            updateView(modifications: update.modifications, insertions: update.insertions, deletions: update.deletions)
        }

        if state.changes.contains(.annotations), let keys = state.changedAnnotationKeys {
            // A changed annotation looks different, so render the previews which were shown again.
            let outdated = keys.filter({ annotationPreviews[$0] != nil })
            requestAnnotationPreviews(for: outdated)
        }

        if let term = state.documentSearchTerm {
            search(term: term)
        }

        if let key = state.focusDocumentKey {
            selectInDocument(key: key)
        } else if state.changes.contains(.selection), state.selectedAnnotationKey == nil, !state.selectionFromDocument {
            // Deselected outside of the document, e.g. in the sidebar or when sidebar editing starts, so the document deselects as well.
            deselectText()
        }

        if state.changes.contains(.activeTool) || state.changes.contains(.toolColor) {
            set(tool: state.activeTool, color: state.activeTool.flatMap({ state.toolColors[$0] }), size: state.activeTool.flatMap({ state.toolSizes[$0] }))
        }

        if state.changes.contains(.activeTool) || state.changes.contains(.toolColor) {
            updateNativeInk(state: state)
        }

        if state.changes.contains(.appearance) {
            updateInterface(to: state.settings.appearance, userInterfaceStyle: state.interfaceStyle)
        }

        if state.changes.contains(.zoomReset) {
            if state.isPdfDocument {
                setPdfLayout(settings: state.settings, applyFitting: true)
            } else {
                webViewHandler.call(javascript: "window._view.zoomReset();").subscribe().disposed(by: disposeBag)
            }
        }

        if state.changes.contains(.settings) && state.isPdfDocument {
            let layout = pdfLayoutId(of: state.settings)
            setPdfLayout(settings: state.settings, applyFitting: layout != lastPdfLayout)
            lastPdfLayout = layout
            webViewHandler.call(javascript: "setPenExclusive({ penExclusive: \(!state.settings.drawWithFinger) });").subscribe().disposed(by: disposeBag)
        }

        if state.changes.contains(.settings) && state.isEpubDocument && didCreateView {
            // The reader ignores a mode it's already in and keeps the place in the text when it changes.
            webViewHandler.call(javascript: "window._view.setFlowMode('\(state.settings.epubPageTransition.readerValue)');").subscribe().disposed(by: disposeBag)
        }

        func search(term: String) {
            webViewHandler.call(javascript: "search({ term: \(WebViewEncoder.encodeForJavascript(term.data(using: .utf8))) });")
                .observe(on: MainScheduler.instance)
                .subscribe(onFailure: { error in
                    DDLogError("HtmlEpubDocumentViewController: searching document failed - \(error)")
                })
                .disposed(by: disposeBag)
        }

        func selectInDocument(key: String) {
            webViewHandler.call(javascript: "select({ key: '\(key)' });")
                .observe(on: MainScheduler.instance)
                .subscribe(onFailure: { error in
                    DDLogError("HtmlEpubDocumentViewController: navigating to \(key) failed - \(error)")
                })
                .disposed(by: disposeBag)
        }

        func updateView(modifications: [[String: Any]], insertions: [[String: Any]], deletions: [String]) {
            let encodedDeletions = WebViewEncoder.encodeAsJSONForJavascript(deletions)
            let encodedInsertions = WebViewEncoder.encodeAsJSONForJavascript(insertions)
            let encodedModifications = WebViewEncoder.encodeAsJSONForJavascript(modifications)
            webViewHandler.call(javascript: "updateAnnotations({ deletions: \(encodedDeletions), insertions: \(encodedInsertions), modifications: \(encodedModifications)});")
                .observe(on: MainScheduler.instance)
                .subscribe(onFailure: { error in
                    DDLogError("HtmlEpubDocumentViewController: updating document failed - \(error)")
                })
                .disposed(by: disposeBag)
        }

        func load(documentData data: HtmlEpubReaderState.DocumentData) {
            DDLogInfo("HtmlEpubDocumentViewController: try creating view for \(data.type); page = \(String(describing: data.page))")
            DDLogInfo("URL: \(data.url?.absoluteString ?? "none")")
            didCreateView = false
            let appearance = Appearance.from(appearanceMode: state.settings.appearance, interfaceStyle: state.interfaceStyle)
            setWebViewInterfaceStyle(to: state.settings.appearance, userInterfaceStyle: state.interfaceStyle)
            var javascript = "createView({ type: '\(data.type)'"
            if let sourceType = data.sourceType {
                javascript += ", sourceType: '\(sourceType)'"
            }
            // Standalone reading mode displays the structured document text pack, handed over by `setSDTPack`, so it
            // has no document to load.
            if let url = data.url {
                javascript += ", url: '\(url.absoluteString.replacingOccurrences(of: "'", with: #"\'"#))'"
            }
            javascript += ", annotations: \(data.annotationsJson), colorScheme: '\(appearance.htmlEpubValue)', \(appearance.htmlEpubThemeOption)"
            // A PDF is scaled by PDF.js, which starts with the page fitted to the width of the view.
            var viewState: String
            if data.type == "pdf" {
                // With "Draw with Finger" off only a pencil draws, and a finger scrolls instead.
                javascript += ", penExclusive: \(!state.settings.drawWithFinger)"
                lastPdfLayout = pdfLayoutId(of: state.settings)
                let fitting = "'\(state.settings.pdfPageFitting.readerValue)'"
                viewState = "scale: \(data.scale > 0 ? "\(data.scale)" : fitting), scrollMode: \(state.settings.pdfScrollMode), spreadMode: \(state.settings.pdfSpreadMode)"
            } else if data.type == "epub" {
                viewState = "scale: \(data.scale), flowMode: '\(state.settings.epubPageTransition.readerValue)'"
            } else {
                viewState = "scale: \(data.scale)"
            }
            if let page = data.page {
                switch page {
                case .pdf(let pageIndex):
                    viewState += ", pageIndex: \(pageIndex)"
                    // The page is synced, the place within it is remembered by this device. It applies only while the page is still the same.
                    if let position = PdfScrollPositionStore.position(key: state.key, libraryId: state.library.identifier), position.pageIndex == pageIndex {
                        viewState += ", top: \(position.top), left: \(position.left)"
                    }

                case .html(let scrollYPercent):
                    viewState += ", scrollYPercent: \(scrollYPercent)"

                case .epub(let cfi):
                    viewState += ", cfi: '\(cfi)'"
                }
            }
            javascript += ", viewState: {\(viewState)}"
            if let key = data.selectedAnnotationKey {
                javascript += ", selectedAnnotationIDs: ['\(key)']"
            }
            if let pageIndex = data.initialPageIndex, let rects = data.initialPreviewRects, !rects.isEmpty {
                // The reader scrolls to the position and highlights it briefly.
                let rectsJson = rects.map({ "[\($0.minX),\($0.minY),\($0.maxX),\($0.maxY)]" }).joined(separator: ",")
                javascript += ", location: {position: {pageIndex: \(pageIndex), rects: [\(rectsJson)]}}"
            } else if let pageIndex = data.initialPageIndex {
                // Standalone reading mode opens at the page the reader of the source document was showing, so the text
                // starts roughly where the user was. A selected annotation is scrolled to only once the view is initialized
                // (`HtmlEpubReaderViewController.documentContentInitialized`), because it doesn't have to be in the
                // structured text (a note, text left out of it) and the view would then stay at the start of the document.
                javascript += ", location: {pageIndex: \(pageIndex)}"
            } else if let key = data.selectedAnnotationKey {
                javascript += ", location: {annotationID: '\(key)'}"
            }
            javascript += "});"

            webViewHandler.call(javascript: javascript)
                .observe(on: MainScheduler.instance)
                .subscribe(onFailure: { error in
                    DDLogError("HtmlEpubDocumentViewController: loading document failed - \(error)")
                })
                .disposed(by: disposeBag)
            viewCreated()
        }
    }

    private func updateInterface(to appearanceMode: ReaderSettings.Appearance, userInterfaceStyle: UIUserInterfaceStyle) {
        setWebViewInterfaceStyle(to: appearanceMode, userInterfaceStyle: userInterfaceStyle)
        let appearance = Appearance.from(appearanceMode: appearanceMode, interfaceStyle: userInterfaceStyle)
        webView.call(javascript: appearanceJavascript(for: appearance)).subscribe().disposed(by: disposeBag)

        func appearanceJavascript(for appearance: Appearance) -> String {
            return "window._view.setColorScheme('\(appearance.htmlEpubValue)');window._view.setTheme('\(appearance.htmlEpubTheme)');"
        }
    }

    private func setWebViewInterfaceStyle(to appearanceMode: ReaderSettings.Appearance, userInterfaceStyle: UIUserInterfaceStyle) {
        let appearance = Appearance.from(appearanceMode: appearanceMode, interfaceStyle: userInterfaceStyle)
        switch appearanceMode {
        case .automatic:
            webView.overrideUserInterfaceStyle = userInterfaceStyle

        case .light, .sepia:
            webView.overrideUserInterfaceStyle = .light

        case .dark:
            webView.overrideUserInterfaceStyle = .dark
        }
        setReaderBackgroundColor(appearance.htmlEpubThemeColor)

        func setReaderBackgroundColor(_ color: UIColor) {
            view.backgroundColor = color
            webView?.backgroundColor = color
            webView?.scrollView.backgroundColor = color
            parentDelegate?.setReaderBackground(color: color)
        }
    }

    /// Asks the reader to render thumbnails of PDF pages. They arrive in `thumbnailRendered`, also again when annotations on a rendered page change.
    override func renderThumbnails(pageIndexes: [Int], maxHeight: CGFloat) {
        guard !pageIndexes.isEmpty else { return }
        let indexes = pageIndexes.map({ "\($0)" }).joined(separator: ",")
        webViewHandler.call(javascript: "renderThumbnails([\(indexes)], { maxHeight: \(Int(maxHeight)) });").subscribe().disposed(by: disposeBag)
    }

    /// Returns the image of an ink or image annotation, and asks the reader for it when it wasn't rendered yet.
    override func annotationPreview(for key: String) -> UIImage? {
        if let image = annotationPreviews[key] {
            return image
        }
        requestAnnotationPreviews(for: [key])
        return nil
    }

    private func requestAnnotationPreviews(for keys: [String]) {
        guard viewModel.state.isPdfDocument, didCreateView else { return }
        let keys = keys.filter({ key in
            guard !requestedAnnotationPreviews.contains(key), let type = viewModel.state.annotation(for: key)?.type else { return false }
            return type == .ink || type == .image
        })
        guard !keys.isEmpty else { return }
        requestedAnnotationPreviews.formUnion(keys)
        let ids = keys.map({ "'\($0)'" }).joined(separator: ",")
        webViewHandler.call(javascript: "renderAnnotationImages([\(ids)]);").subscribe().disposed(by: disposeBag)
    }

    override func setTextAnnotationFontSize(key: String, size: CGFloat) {
        webViewHandler.call(javascript: "setTextAnnotationFontSize({id: '\(key)', fontSize: \(size)});").subscribe().disposed(by: disposeBag)
    }

    override func mergeAnnotations(keys: [String]) {
        let ids = keys.map({ "'\($0)'" }).joined(separator: ", ")
        webViewHandler.call(javascript: "mergeAnnotations([\(ids)]);").subscribe().disposed(by: disposeBag)
    }

    /// Password last entered for a locked PDF. The reader asks again when it was wrong, so once the document is shown this is the one which unlocked it.

    private func pdfLayoutId(of settings: HtmlEpubSettings) -> String {
        return "\(settings.pdfPageFitting.readerValue)-\(settings.pdfScrollMode)-\(settings.pdfSpreadMode)"
    }

    override func navigateBack() {
        webViewHandler.call(javascript: "navigateBack();").subscribe().disposed(by: disposeBag)
    }

    override func navigateForward() {
        webViewHandler.call(javascript: "navigateForward();").subscribe().disposed(by: disposeBag)
    }

    /// Applies the layout of PDF pages. The fitting replaces the current zoom, so it's applied only when it was changed.
    private func setPdfLayout(settings: HtmlEpubSettings, applyFitting: Bool) {
        var options = "scrollMode: \(settings.pdfScrollMode), spreadMode: \(settings.pdfSpreadMode)"
        if applyFitting {
            options += ", fitting: '\(settings.pdfPageFitting.readerValue)'"
        }
        webViewHandler.call(javascript: "setLayout({ \(options) });").subscribe().disposed(by: disposeBag)
    }

    override func undo() {
        webViewHandler.call(javascript: "undo();").subscribe().disposed(by: disposeBag)
    }

    /// Asks for the password of a locked PDF. The reader asks again when the password was wrong.
    private func showPasswordPrompt() {
        let message = didAskForPassword ? L10n.Pdf.Locked.failed : L10n.Pdf.Locked.enterPassword
        didAskForPassword = true
        let controller = UIAlertController(title: L10n.Pdf.Locked.locked, message: message, preferredStyle: .alert)
        controller.addTextField { textField in
            textField.isSecureTextEntry = true
        }
        controller.addAction(UIAlertAction(title: L10n.cancel, style: .cancel))
        controller.addAction(UIAlertAction(title: L10n.ok, style: .default, handler: { [weak self, weak controller] _ in
            guard let self, let password = controller?.textFields?.first?.text else { return }
            enteredPassword = password
            let encoded = WebViewEncoder.encodeForJavascript(password.data(using: .utf8))
            webViewHandler.call(javascript: "enterPassword({ password: \(encoded) });").subscribe().disposed(by: disposeBag)
        }))
        present(controller, animated: true)
    }

    override func redo() {
        webViewHandler.call(javascript: "redo();").subscribe().disposed(by: disposeBag)
    }

    private func set(tool: AnnotationTool?, color: UIColor?, size: CGFloat?) {
        guard let tool else {
            webViewHandler.call(javascript: "clearTool();").subscribe().disposed(by: disposeBag)
            return
        }

        let toolName: String
        switch tool {
        case .highlight:
            toolName = "highlight"

        case .note:
            toolName = "note"

        case .underline:
            toolName = "underline"

        case .eraser:
            toolName = "eraser"

        case .image:
            toolName = "image"

        case .ink:
            toolName = "ink"

        case .freeText:
            toolName = "text"
        }
        var options = "type: '\(toolName)'"
        if let color {
            options += ", color: '\(color.hexString)'"
        }
        if let size {
            options += ", size: \(size)"
        }
        webViewHandler.call(javascript: "setTool({ \(options) });").subscribe().disposed(by: disposeBag)
    }

    // MARK: - Native ink

    /// Lets the canvas draw pen strokes while the ink tool is active in a PDF.
    private func updateNativeInk(state: HtmlEpubReaderState) {
        guard let inkCanvasView else { return }
        let enabled = state.isPdfDocument && state.activeTool == .ink
        inkCanvasView.drawingGestureRecognizer.isEnabled = enabled
        if enabled {
            updateInkTool()
        }
        guard enabled != isNativeInkEnabled else { return }
        isNativeInkEnabled = enabled
        webViewHandler.call(javascript: "setNativeInk({ nativeInk: \(enabled) });")
            .observe(on: MainScheduler.instance)
            .subscribe(onSuccess: { [weak self] result in
                guard let self, let pointSize = result as? Double, pointSize > 0 else { return }
                pdfPointSize = pointSize
                updateInkTool()
            })
            .disposed(by: disposeBag)
    }

    /// Matches the canvas' tool to how the reader renders ink of the active color and size at the current zoom.
    private func updateInkTool() {
        guard #available(iOS 17.0, *), let inkCanvasView else { return }
        let state = viewModel.state
        let color = state.toolColors[.ink] ?? .black
        let size = state.toolSizes[.ink] ?? 2
        let range = PKInkingTool.InkType.monoline.validWidthRange
        let width = min(max(size * (pdfPointSize ?? 1), range.lowerBound), range.upperBound)
        inkCanvasView.tool = PKInkingTool(.monoline, color: color, width: width)
    }

    private func handOverInkStrokes() {
        guard let inkCanvasView else { return }
        let strokes = inkCanvasView.drawing.strokes
        guard strokes.count > handedOverStrokeCount else { return }
        let newStrokes = strokes[handedOverStrokeCount...]
        handedOverStrokeCount = strokes.count

        var calls: [String] = []
        for stroke in newStrokes {
            var points: [String] = []
            for point in stroke.path.interpolatedPoints(by: .distance(2)) {
                let location = point.location.applying(stroke.transform)
                points.append(String(format: "%.2f,%.2f", location.x, location.y))
            }
            guard !points.isEmpty else { continue }
            calls.append("addInkStroke({ points: [\(points.joined(separator: ","))] });")
        }
        let count = newStrokes.count
        webViewHandler.call(javascript: calls.joined(separator: " ") + " true;")
            .observe(on: MainScheduler.instance)
            // The reader renders the annotation in its next frame, keep the stroke until then to avoid a flicker
            .delay(.milliseconds(120), scheduler: MainScheduler.instance)
            .subscribe(onSuccess: { [weak self] _ in
                self?.removeHandedOverInkStrokes(count: count)
            }, onFailure: { [weak self] error in
                DDLogError("HtmlEpubDocumentViewController: can't hand over ink strokes - \(error)")
                self?.removeHandedOverInkStrokes(count: count)
            })
            .disposed(by: disposeBag)
    }

    private func removeHandedOverInkStrokes(count: Int) {
        guard let inkCanvasView else { return }
        let strokes = inkCanvasView.drawing.strokes
        let removed = min(count, handedOverStrokeCount, strokes.count)
        handedOverStrokeCount -= removed
        inkCanvasView.drawing = PKDrawing(strokes: Array(strokes.dropFirst(removed)))
    }

    /// Sends the insets once the reader has a view, which applies the content top inset. Calls made before it fail part way.
    private func applyContainerInsetsIfInitialized() {
        guard let containerInsets, isReaderInitialized, didCreateView else { return }
        let javascript = "setContainerInsets({ top: \(containerInsets.top), contentTop: \(contentTopInset), right: \(containerInsets.trailing), bottom: \(containerInsets.bottom), left: \(containerInsets.leading) });"
        webViewHandler.call(javascript: javascript)
            .observe(on: MainScheduler.instance)
            .subscribe(onFailure: { error in
                DDLogError("HtmlEpubDocumentViewController: setting container insets failed - \(error)")
            })
            .disposed(by: disposeBag)
    }

    private func process(handler: String, message: Any) {
        switch handler {
        case JSHandlers.log.rawValue:
            DDLogInfo("HtmlEpubDocumentViewController: JSLOG \(message)")

        case JSHandlers.text.rawValue:
            guard let data = message as? [String: Any], let event = data["event"] as? String else {
                DDLogWarn("HtmlEpubDocumentViewController: unknown message - \(message)")
                return
            }

            DDLogInfo("HtmlEpubDocumentViewController event: \(event)")

            switch event {
            case "onInitialized":
                isReaderInitialized = true
                viewModel.process(action: .loadDocument)

            case "onSaveAnnotations":
                guard let params = data["params"] as? [String: Any] else {
                    DDLogWarn("HtmlEpubDocumentViewController: event \(event) missing params - \(message)")
                    return
                }
                DDLogInfo("HtmlEpubDocumentViewController: \(params)")
                viewModel.process(action: .saveAnnotations(params))

            case "onDeleteAnnotations":
                guard let params = data["params"] as? [String: Any], let ids = params["ids"] as? [String] else {
                    DDLogWarn("HtmlEpubDocumentViewController: event \(event) missing params - \(message)")
                    return
                }
                viewModel.process(action: .removeAnnotationsFromDocument(ids))

            case "onChangeUndoHistory":
                guard let params = data["params"] as? [String: Any] else { return }
                viewModel.process(action: .setUndoState(canUndo: (params["canUndo"] as? Bool) ?? false, canRedo: (params["canRedo"] as? Bool) ?? false))

            case "onReadAloudAnnotation":
                // Reader responded to a `setReadAloudAnnotation` request with the resulting annotation.
                guard let params = data["params"] as? [String: Any], let requestID = params["requestID"] as? Int else {
                    DDLogWarn("HtmlEpubDocumentViewController: event \(event) missing requestID - \(message)")
                    return
                }
                process(readAloudAnnotation: params["annotation"] as? [String: Any], requestID: requestID)

            case "onSetAnnotationPopup":
                guard let params = data["params"] as? [String: Any] else {
                    DDLogWarn("HtmlEpubDocumentViewController: event \(event) missing params - \(message)")
                    return
                }
                
                if params.isEmpty {
                    return
                }

                if params["hide"] as? Bool == true {
                    viewModel.process(action: .hideAnnotationPopover)
                    return
                }

                guard let rectArray = params["rect"] as? [CGFloat], let key = (params["annotation"] as? [String: Any])?["id"] as? String else {
                    DDLogError("HtmlEpubDocumentViewController: incorrect params for document selection - \(params)")
                    return
                }

                let topInset = parentDelegate?.containerTopInset ?? 0
                let rect = CGRect(x: rectArray[0], y: rectArray[1] + topInset, width: rectArray[2] - rectArray[0], height: rectArray[3] - rectArray[1])
                viewModel.process(action: .showAnnotationPopover(key: key, rect: rect))

            case "onSelectAnnotations":
                guard let params = data["params"] as? [String: Any], let ids = params["ids"] as? [String] else {
                    DDLogWarn("HtmlEpubDocumentViewController: event \(event) missing params - \(message)")
                    return
                }
                if let key = ids.first {
                    viewModel.process(action: .selectAnnotationFromDocument(key: key))
                } else {
                    viewModel.process(action: .deselectSelectedAnnotationFromDocument)
                }

            case "onSetSelectionPopup":
                guard let params = data["params"] as? [String: Any] else {
                    return
                }
                viewModel.process(action: .setSelectedTextParams(params))

            case "onChangeViewState":
                guard let params = data["params"] as? [String: Any] else {
                    DDLogWarn("HtmlEpubDocumentViewController: event \(event) missing params - \(message)")
                    return
                }
                if isNativeInkEnabled, let scale = (params["state"] as? [String: Any])?["scale"] as? Double, scale > 0 {
                    // The reader's scale is in CSS pixels per 1/96 in, a PDF point is 1/72 in
                    pdfPointSize = scale * 96 / 72
                    updateInkTool()
                }
                viewModel.process(action: .setViewState(params))
                // The reader saves its view state when the document is scrolled
                parentDelegate?.documentDidScroll()

            case "onChangeViewStats":
                guard let params = data["params"] as? [String: Any], let stats = params["stats"] as? [String: Any] else {
                    DDLogWarn("HtmlEpubDocumentViewController: event \(event) missing params - \(message)")
                    return
                }
                viewModel.process(action: .setViewStats(stats))

            case "onRequestPassword":
                showPasswordPrompt()

            case "onInitThumbnails":
                break

            case "onSetPageLabels":
                guard let params = data["params"] as? [String: Any], let labels = params["pageLabels"] as? [String] else { return }
                pageLabels = labels

            case "onRenderAnnotationImage":
                guard let params = data["params"] as? [String: Any], let key = params["id"] as? String else { return }
                requestedAnnotationPreviews.remove(key)
                guard let dataUrl = params["image"] as? String,
                      let base64 = dataUrl.split(separator: ",", maxSplits: 1).last,
                      let imageData = Data(base64Encoded: String(base64)),
                      let image = UIImage(data: imageData, scale: traitCollection.displayScale)
                else { return }
                annotationPreviews[key] = image
                annotationPreviewRendered.on(.next((key, image)))

            case "onRenderThumbnail":
                guard let params = data["params"] as? [String: Any],
                      let thumbnail = params["thumbnail"] as? [String: Any],
                      let pageIndex = thumbnail["pageIndex"] as? Int,
                      let dataUrl = thumbnail["image"] as? String,
                      let base64 = dataUrl.split(separator: ",", maxSplits: 1).last,
                      let imageData = Data(base64Encoded: String(base64)),
                      let image = UIImage(data: imageData, scale: traitCollection.displayScale)
                else {
                    DDLogWarn("HtmlEpubDocumentViewController: event \(event) has invalid thumbnail")
                    return
                }
                thumbnailRendered.on(.next((pageIndex, image)))

            case "onOpenLink":
                guard let params = data["params"] as? [String: Any], let urlString = params["url"] as? String, let url = URL(string: urlString) else {
                    DDLogWarn("HtmlEpubDocumentViewController: event \(event) missing params - \(message)")
                    return
                }
                parentDelegate?.show(url: url)

            case "onSetOutline":
                viewModel.process(action: .parseOutline(data: data))

            case "onFindResult":
                viewModel.process(action: .processDocumentSearchResults(data: data))

            case "onBackdropTap":
                parentDelegate?.toggleInterfaceVisibility()

            case "onReadAloudStartBlockIndex":
                guard let params = data["params"] as? [String: Any], let requestID = params["requestID"] as? Int else {
                    DDLogWarn("HtmlEpubDocumentViewController: event \(event) missing requestID - \(message)")
                    return
                }
                let completion = readAloudStartBlockIndexRequests.removeValue(forKey: requestID)
                completion?((params["blockIndex"] as? NSNumber)?.intValue)

            case "onViewContentInitialized":
                parentDelegate?.documentContentInitialized(didSucceed: true)

            case "onViewContentInitializeFailed":
                // Standalone reading mode only - the structured document text couldn't be displayed.
                DDLogError("HtmlEpubDocumentViewController: view content failed to initialize")
                parentDelegate?.documentContentInitialized(didSucceed: false)

            case "onRequestPageRegionImages":
                // Standalone reading mode asks for regions of the source document to show as figures.
                guard let params = data["params"] as? [String: Any],
                      let requestID = params["requestID"] as? Int,
                      let pageIndex = (params["pageIndex"] as? NSNumber)?.intValue,
                      let rects = params["rects"] as? [[Double]],
                      let scale = (params["scale"] as? NSNumber)?.doubleValue
                else {
                    DDLogWarn("HtmlEpubDocumentViewController: event \(event) missing params - \(message)")
                    return
                }
                sendPageRegionImages(requestID: requestID, pageIndex: pageIndex, rects: rects, scale: scale)

            case "onReadingModeEnabled":
                // Reader responded to a `setReadingModeEnabled` request with the state it ended up in; resolve the
                // matching pending completion.
                guard let params = data["params"] as? [String: Any], let requestID = params["requestID"] as? Int else {
                    DDLogWarn("HtmlEpubDocumentViewController: event \(event) missing requestID - \(message)")
                    return
                }
                let readingModeCompletion = readingModeRequests.removeValue(forKey: requestID)
                readingModeCompletion?((params["enabled"] as? Bool) ?? false)

            default:
                break
            }

        default:
            break
        }
    }
}

extension HtmlEpubDocumentViewController {
    override func disableAnnotationTools() {
        guard let tool = viewModel.state.activeTool else { return }
        viewModel.process(action: .toggleTool(tool))
    }
}

extension HtmlEpubDocumentViewController: PKCanvasViewDelegate {
    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        handOverInkStrokes()
    }
}

extension HtmlEpubDocumentViewController: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        return true
    }
}
