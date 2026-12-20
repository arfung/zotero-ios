//
//  HtmlEpubReaderViewController.swift
//  Zotero
//
//  Created by Michal Rentka on 24.08.2023.
//  Copyright © 2023 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

import CocoaLumberjackSwift
import RxSwift

protocol HtmlEpubReaderContainerDelegate: AnyObject {
    var containerTopInset: CGFloat { get }
    var isSidebarVisible: Bool { get }
    var isReadAloudAvailable: Bool { get }

    /// Image of an ink or image annotation of a PDF. Nil until the reader rendered it, which `annotationPreviewRendered` reports.
    func annotationPreview(for key: String) -> UIImage?
    var annotationPreviewRendered: Observable<(String, UIImage)>? { get }
    /// Changes the font size of a text annotation of a PDF. The reader refits the box and saves the annotation.
    func setTextAnnotationFontSize(key: String, size: CGFloat)
    /// Merges ink annotations of a PDF into one.
    func mergeAnnotations(keys: [String])
    func show(url: URL)
    /// Reports that the reader created its view content, or failed to. In standalone reading mode a failure means the
    /// structured document text couldn't be displayed.
    func documentContentInitialized(didSucceed: Bool)
    func toggleInterfaceVisibility()
    /// Reports that the document was scrolled, by the user or otherwise.
    func documentDidScroll()
    func setReaderBackground(color: UIColor)
    /// Starts reading aloud at the text selection the action was invoked on, given as the source position the reader
    /// reported for it. Nil when there is no selection, in which case reading starts where the reader is.
    func startReadAloudFromSelection(sourcePosition: ReaderSourcePosition?)
    /// Copies selected text as a quotation followed by the citation of the document's item at `pageLabel`.
    func copyQuotation(text: String, pageLabel: String?)
}

/// Carried over from the reader which opened standalone reading mode, so that reading mode continues where that reader
/// left off instead of starting from its own defaults, and closing it returns all the way out of both.
struct ReadingModeSourceContext {
    let isSidebarVisible: Bool
    let toolbarState: AnnotationToolbarHandler.State
    /// Page of the source document the reader which opened reading mode was showing, so that reading mode starts at
    /// roughly the same place in the text.
    let initialPageIndex: Int?
    /// Annotation selected in the reader which opened reading mode, so that it stays selected and reading mode scrolls to it from
    /// `initialPageIndex`, unless read aloud is handed over. Ignored when reading mode can't show it.
    let selectedAnnotationKey: String?
    /// Password which unlocked the source document, `nil` if it's not encrypted. Reading mode opens the document again to extract its text.
    let documentPassword: String?
    /// Appearance of the reader which opened reading mode. Reading mode shows the same document, so it shares the setting instead of using its own.
    let appearance: ReaderSettings.Appearance
    /// Closes the reader which opened reading mode, and reading mode with it.
    let close: () -> Void
    /// Report changes made in reading mode, so that the reader which opened it is in the same state when it's shown
    /// again.
    let sidebarVisibilityChanged: (Bool) -> Void
    let toolbarStateChanged: (AnnotationToolbarHandler.State) -> Void
    let appearanceChanged: (ReaderSettings.Appearance) -> Void
    /// Reports the page of the source document which reading mode shows, so that the reading position isn't lost when reading mode is left.
    let pageChanged: (Int) -> Void
    /// Read aloud session (sentence and whether it was paused) when reading mode was opened, `nil` when there was none.
    /// Reading mode takes the session over, so that it both reads and highlights, and keeps it paused if it was.
    let readAloudHandOff: ReadAloudHandOff?
    /// Hands the session back when reading mode is turned off, so that the reader which opened it keeps reading.
    let readAloudHandedBack: (ReadAloudHandOff?) -> Void
}

class HtmlEpubReaderViewController: UIViewController, ReaderViewController {
    typealias DocumentController = ReaderDocumentViewController
    typealias SidebarController = HtmlEpubSidebarViewController

    private enum NavigationBarButton: Int {
        case share = 1
        case sidebar = 7
    }

    private let viewModel: ViewModel<HtmlEpubReaderActionHandler>
    private unowned let dbStorage: DbStorage
    private unowned let documentWorkerController: DocumentWorkerController
    private unowned let speechPlaybackOwnership: SpeechPlaybackOwnership
    private unowned let remoteVoicesController: RemoteVoicesController
    private unowned let documentPreviewController: DocumentPreviewController
    private var readAloudHandler: ReadAloudViewHandler<HtmlEpubReaderViewController>?
    private var readingModeHandler: ReadingModeHandler?
    /// Renders regions of the source document in standalone reading mode, `nil` for other documents.
    private let pageRegionRenderer: PDFPageRegionRenderer?
    /// Called when the user turns reading mode off in standalone reading mode, where there is nothing to switch back
    /// to - the reader of the source document shows the document itself.
    var onCloseStandaloneReadingMode: (() -> Void)?
    /// Set when reading mode continues another reader, see `ReadingModeSourceContext`.
    private let sourceContext: ReadingModeSourceContext?
    private var didApplySourceSidebarState = false
    /// Segment read aloud is currently speaking, `nil` when it isn't playing. Kept so that the spotlight can be drawn
    /// again on the view which replaces the current one when reading mode is switched.
    private var readAloudSpotlight: (sdtStart: [Int], sdtEnd: [Int])?
    private weak var speechHighlighterTopConstraint: NSLayoutConstraint?
    let disposeBag: DisposeBag

    weak var documentController: ReaderDocumentViewController?
    private weak var documentControllerTop: NSLayoutConstraint!
    private weak var topBarBackground: TopBarBackgroundView?
    private weak var topBarBackgroundHeight: NSLayoutConstraint?
    weak var documentControllerLeft: NSLayoutConstraint?
    private weak var pageIndicator: UIView?
    private weak var pageIndicatorLabel: UILabel?
    /// Document fills to the bottom of the screen; its constant lifts it above the read aloud toolbar when shown.
    private var documentBottom: NSLayoutConstraint?
    private var pageIndicatorBottom: NSLayoutConstraint?
    /// Hides the page indicator a while after it was shown.
    private var pageIndicatorHideWorkItem: DispatchWorkItem?
    private static let pageIndicatorDuration: TimeInterval = 3
    weak var annotationToolbarController: AnnotationToolbarViewController?
    var annotationToolbarHandler: AnnotationToolbarHandler?
    weak var sidebarController: HtmlEpubSidebarViewController?
    weak var sidebarControllerLeft: NSLayoutConstraint?
    private weak var sidebarControllerWidth: NSLayoutConstraint?
    private weak var sidebarResizeHandle: SidebarResizeHandleView?
    /// Width of the sidebar when the drag of its edge began.
    private var sidebarWidthBeforeResize: CGFloat = 0
    var navigationBarHeight: CGFloat {
        return self.navigationController?.navigationBar.frame.height ?? 0.0
    }
    private(set) var isCompactWidth: Bool {
        didSet {
            // A webpage snapshot's buttons fit the bar only where it's wide.
            guard isCompactWidth != oldValue, isWebpageSnapshot, viewIfLoaded != nil else { return }
            updateNavigationBarTrailingItems()
            applyNavigationBarButtons(windowSize: windowSize)
        }
    }
    var navigationBarLeadingItems: [UIBarButtonItem] = []
    var navigationBarTrailingFixedItems: [UIBarButtonItem] = []
    var navigationBarOverflowItems: [UIBarButtonItem] = []
    var statusBarHeight: CGFloat
    private var lastLayoutSize: CGSize?
    private var lastIsBarSharingRowWithStatusBar: Bool?
    private var lastContainerInsets: NSDirectionalEdgeInsets?
    private var lastContentTopInset: CGFloat?
    /// Whether the document runs up to the top of the screen, underneath the navigation bar, instead of ending below it.
    /// An EPUB can be paginated, and a page can't be scrolled out from under the bar.
    private var documentScrollsUnderTopBars: Bool {
        return viewModel.state.kind.isStandaloneReadingMode || viewModel.state.originalFile.ext.lowercased() != "epub"
    }
    private var isChangingInterfaceVisibility: Bool
    var containerTopInset: CGFloat {
        return lastContainerInsets?.top ?? currentContainerInsets().top
    }
    var key: String { return viewModel.state.key }
    
    weak var coordinatorDelegate: HtmlEpubReaderCoordinatorDelegate?
    @CodableUserDefault(
        key: "HtmlEpubReaderToolbarState",
        defaultValue: AnnotationToolbarHandler.State(position: .leading, visible: true),
        encoder: Defaults.jsonEncoder,
        decoder: Defaults.jsonDecoder
    )
    private var storedToolbarState: AnnotationToolbarHandler.State
    /// Toolbar state while reading mode continues another reader. Kept separately so that it starts as that reader
    /// left it, and so that changes here don't overwrite the state remembered for HTML/EPUB documents.
    private var sourceToolbarState: AnnotationToolbarHandler.State?
    var toolbarState: AnnotationToolbarHandler.State {
        get {
            return sourceToolbarState ?? storedToolbarState
        }

        set {
            guard sourceToolbarState != nil else {
                storedToolbarState = newValue
                return
            }
            sourceToolbarState = newValue
            sourceContext?.toolbarStateChanged(newValue)
        }
    }
    @UserDefault(key: "HtmlEpubReaderStatusBarVisible", defaultValue: true)
    var statusBarVisible: Bool {
        didSet {
            (self.navigationController as? NavigationViewController)?.statusBarVisible = self.statusBarVisible
        }
    }
    var isSidebarVisible: Bool { return self.sidebarControllerLeft?.constant == 0 }
    var isDocumentLocked: Bool { return false }
    private(set) var activeAnnotationTool: AnnotationTool?
    lazy var toolbarButton: UIBarButtonItem = {
        return createToolbarButton()
    }()
    private lazy var settingsButton: UIBarButtonItem = {
        return ReaderSettingsMenu.createBarButtonItem { [weak self] in
            self?.createSettingsMenu() ?? UIMenu()
        }
    }()
    /// Citation of the parent item and export of the file. PDF only.
    private lazy var shareButton: UIBarButtonItem = {
        let share = UIBarButtonItem(image: UIImage(systemName: "square.and.arrow.up"), style: .plain, target: nil, action: nil)
        share.accessibilityLabel = L10n.Accessibility.Pdf.share
        share.title = L10n.Accessibility.Pdf.share
        share.tag = NavigationBarButton.share.rawValue
        let deferredMenu = UIDeferredMenuElement.uncached { [weak self] elementProvider in
            var elements: [UIMenuElement] = []
            defer {
                elementProvider(elements)
            }
            guard let self else { return }

            if let parentKey = viewModel.state.parentKey {
                elements.append(ItemAction.citeMenu { [weak self] kind in
                    guard let self, let coordinatorDelegate else { return }
                    let libraryId = viewModel.state.library.identifier
                    switch kind {
                    case .copyCitation:
                        coordinatorDelegate.copyCitation(using: self, for: parentKey, libraryId: libraryId)

                    case .copyBibliography:
                        coordinatorDelegate.copyBibliography(using: self, for: parentKey, libraryId: libraryId)

                    case .citeWithPage:
                        coordinatorDelegate.showCitation(for: parentKey, libraryId: libraryId, pageLabel: viewModel.state.currentPage?.label, attachmentKey: viewModel.state.key)

                    default:
                        coordinatorDelegate.showCiteExport(using: self, for: parentKey, libraryId: libraryId)
                    }
                })
            }

            let exportOriginal = UIAction(title: L10n.Pdf.Export.export, image: .init(systemName: "square.and.arrow.up")) { [weak self] _ in
                self?.viewModel.process(action: .export(includeAnnotations: false, password: nil))
            }
            exportOriginal.accessibilityValue = L10n.Accessibility.Pdf.export
            elements.append(exportOriginal)

            if !viewModel.state.annotations.isEmpty {
                let exportAnnotated = UIAction(title: L10n.Pdf.Export.exportAnnotated, image: .init(systemName: "square.and.arrow.up")) { [weak self] _ in
                    self?.viewModel.process(action: .export(includeAnnotations: true, password: self?.documentController?.enteredPassword))
                }
                exportAnnotated.accessibilityValue = L10n.Accessibility.Pdf.exportAnnotated
                elements.append(exportAnnotated)
            }
        }
        share.menu = UIMenu(children: [deferredMenu])
        return share
    }()
    private var intraDocumentNavigationHandler: IntraDocumentNavigationButtonsHandler?
    private lazy var searchButton: UIBarButtonItem = {
        let search = UIBarButtonItem(image: UIImage(systemName: "magnifyingglass"), style: .plain, target: nil, action: nil)
        search.accessibilityLabel = L10n.Accessibility.Pdf.searchPdf
        switch viewModel.state.originalFile.ext.lowercased() {
        case "epub":
            search.title = L10n.Accessibility.Htmlepub.searchEpub

        case "pdf":
            // Standalone reading mode, where the reader shows the structured text of a PDF.
            search.title = L10n.Accessibility.Pdf.searchPdf

        default:
            search.title = L10n.Accessibility.Htmlepub.searchHtml
        }
        search.rx.tap
            .subscribe(onNext: { [weak self] _ in
                guard let self, let documentController else { return }
                coordinatorDelegate?.showSearch(
                    viewModel: viewModel,
                    documentController: documentController,
                    text: nil,
                    sender: searchButton,
                    userInterfaceStyle: presentedUserInterfaceStyle(for: viewModel.state.settings.appearance)
                )
            })
            .disposed(by: disposeBag)
        return search
    }()
    /// Whether the document is a snapshot of a webpage, which has buttons to zoom, copy the page's link and open the page in the browser.
    private var isWebpageSnapshot: Bool {
        return !viewModel.state.kind.isStandaloneReadingMode && ["html", "htm"].contains(viewModel.state.originalFile.ext.lowercased())
    }
    /// The URL of the webpage the snapshot was saved from: the attachment's, or its parent item's.
    private lazy var webpageUrl: URL? = {
        guard isWebpageSnapshot else { return nil }
        let libraryId = viewModel.state.library.identifier
        let keys = [viewModel.state.key] + (viewModel.state.parentKey.flatMap({ [$0] }) ?? [])
        for key in keys {
            guard let item = try? dbStorage.perform(request: ReadItemDbRequest(libraryId: libraryId, key: key), on: .main),
                  let string = item.urlString?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let url = URL(string: string),
                  let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme)
            else { continue }
            return url
        }
        return nil
    }()
    private lazy var zoomButton: UIBarButtonItem = {
        let button = UIBarButtonItem(
            image: UIImage(systemName: "plus.magnifyingglass"),
            menu: UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] completion in
                completion(self.flatMap({ [$0.createZoomMenu()] }) ?? [])
            }])
        )
        button.title = L10n.Reader.zoom
        button.accessibilityLabel = L10n.Reader.zoom
        return button
    }()
    private lazy var copyLinkButton: UIBarButtonItem = {
        let action = createCopyLinkAction()
        let button = UIBarButtonItem(image: action.image, primaryAction: action)
        button.title = action.title
        button.accessibilityLabel = action.title
        return button
    }()
    private lazy var openInBrowserButton: UIBarButtonItem = {
        let action = createOpenInBrowserAction()
        let button = UIBarButtonItem(image: action.image, primaryAction: action)
        button.title = action.title
        button.accessibilityLabel = action.title
        return button
    }()
    /// Zooming, copying the link and opening the page in one menu, where the bar is too narrow for a button each.
    private lazy var webpageButton: UIBarButtonItem = {
        let button = UIBarButtonItem(
            image: UIImage(systemName: "safari"),
            menu: UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] completion in
                guard let self else {
                    completion([])
                    return
                }
                var elements: [UIMenuElement] = [createZoomMenu()]
                if webpageUrl != nil {
                    elements.append(UIMenu(options: .displayInline, children: [createCopyLinkAction(), createOpenInBrowserAction()]))
                }
                completion(elements)
            }])
        )
        button.title = L10n.Reader.webpage
        button.accessibilityLabel = L10n.Reader.webpage
        return button
    }()

    // MARK: - Lifecycle

    init(
        viewModel: ViewModel<HtmlEpubReaderActionHandler>,
        compactSize: Bool,
        dbStorage: DbStorage,
        documentWorkerController: DocumentWorkerController,
        speechPlaybackOwnership: SpeechPlaybackOwnership,
        remoteVoicesController: RemoteVoicesController,
        documentPreviewController: DocumentPreviewController,
        pageRegionRenderer: PDFPageRegionRenderer? = nil,
        sourceContext: ReadingModeSourceContext? = nil
    ) {
        self.viewModel = viewModel
        self.dbStorage = dbStorage
        self.documentWorkerController = documentWorkerController
        self.speechPlaybackOwnership = speechPlaybackOwnership
        self.remoteVoicesController = remoteVoicesController
        self.documentPreviewController = documentPreviewController
        self.pageRegionRenderer = pageRegionRenderer
        self.sourceContext = sourceContext
        sourceToolbarState = sourceContext?.toolbarState
        isCompactWidth = compactSize
        disposeBag = DisposeBag()
        isChangingInterfaceVisibility = false
        // Read from the reader's own scene once the view is in a window
        statusBarHeight = 0
        super.init(nibName: nil, bundle: nil)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        setActivity()
        setupObserving()
        viewModel.process(action: .changeIdleTimerDisabled(true))
        view.backgroundColor = .systemBackground
        if #available(iOS 17.0, *) {
            registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (self: HtmlEpubReaderViewController, _: UITraitCollection) in
                self.viewModel.process(action: .userInterfaceStyleChanged(self.currentSystemUserInterfaceStyle))
            }
        }
        observeViewModel()
        setupNavigationBar()
        navigationItem.title = itemTitle
        // The title follows the leading buttons, like in the system document viewers, instead of being centered
        navigationItem.style = .editor
        setupViews()
        setupReadingModeIfNeeded()
        setupReadAloudIfNeeded()
        updateInterface(to: viewModel.state.settings)
        updateNavigationBarTrailingItems()

        /// Reading mode renders the structured text of the document. It's an overlay on top of snapshots - EPUBs are
        /// reflowable already, so they don't need it and the reader refuses to enable it for them - and the whole
        /// content of the reader in standalone reading mode.
        func setupReadingModeIfNeeded() {
            guard FeatureGates.enabled.contains(.readingMode) else { return }
            guard let documentController, let file = viewModel.state.documentFile as? FileData else {
                DDLogWarn("HtmlEpubReaderViewController: no reading mode, document controller or file unavailable")
                return
            }
            let mode: ReadingModeHandler.Mode
            switch viewModel.state.kind {
            case .document:
                if viewModel.state.isPdfDocument {
                    // A PDF has no overlay for its structured text. Like in the previous PDF reader, reading mode is another reader presented over this one.
                    let button = ReadingModeBarButton { [weak self] in
                        self?.showPdfReadingMode()
                    }
                    navigationBarLeadingItems.append(button.item)
                    return
                }
                guard ["html", "htm"].contains(file.ext.lowercased()) else {
                    DDLogInfo("HtmlEpubReaderViewController: no reading mode for '\(file.ext)' document")
                    return
                }
                mode = .overlay

            case .standaloneReadingMode:
                mode = .standalone
            }
            let handler = ReadingModeHandler(
                mode: mode,
                file: file,
                password: sourceContext?.documentPassword,
                documentController: documentController,
                documentWorkerController: documentWorkerController
            )
            handler.onEnableFailed = { [weak self] in
                guard let self else { return }
                // In standalone reading mode there is nothing else to show, so the reported error closes the reader.
                let error: HtmlEpubReaderState.Error = viewModel.state.kind.isStandaloneReadingMode ? .cantShowReadingMode : .cantEnableReadingMode
                coordinatorDelegate?.show(error: error)
            }
            handler.onRequestClose = { [weak self] in
                guard let self else { return }
                // Reading mode is going away while the reader which opened it stays, so playback continues there.
                sourceContext?.readAloudHandedBack(readAloudHandler?.stopForHandOff())
                onCloseStandaloneReadingMode?()
            }
            // Switching replaces the view the user reads, so the spotlight of the segment being read aloud, which was
            // drawn on the previous one, is drawn again on the new one.
            handler.onDidSwitchView = { [weak self] in
                guard let self, let spotlight = readAloudSpotlight else { return }
                self.documentController?.setReadAloudSpotlight(sdtStart: spotlight.sdtStart, sdtEnd: spotlight.sdtEnd)
            }
            readingModeHandler = handler
            navigationBarLeadingItems.append(handler.createReadingModeButton())
            handler.start()
        }

        func setupReadAloudIfNeeded() {
            guard FeatureGates.enabled.contains(.speech), let documentController else { return }
            let handler = ReadAloudViewHandler(
                key: viewModel.state.key,
                libraryId: viewModel.state.library.identifier,
                viewController: self,
                documentContainer: documentController.view,
                delegate: self,
                dbStorage: dbStorage,
                speechPlaybackOwnership: speechPlaybackOwnership,
                remoteVoicesController: remoteVoicesController,
                documentWorkerController: documentWorkerController,
                documentPreviewController: documentPreviewController
            )
            handler.delegate = self
            readAloudHandler = handler
            navigationBarLeadingItems.append(handler.createReadAloudButton(isSelected: false))
        }

        func observeViewModel() {
            viewModel.stateObservable
                .observe(on: MainScheduler.instance)
                .subscribe(onNext: { [weak self] state in
                    self?.process(state: state)
                })
                .disposed(by: disposeBag)
        }

        func setupNavigationBar() {
            let closeButton = UIBarButtonItem(image: UIImage(systemName: "chevron.left"), style: .plain, target: nil, action: nil)
            closeButton.title = L10n.close
            closeButton.accessibilityLabel = L10n.close
            closeButton.rx.tap.subscribe(onNext: { [weak self] _ in self?.close() }).disposed(by: disposeBag)

            let sidebarButton = UIBarButtonItem(image: UIImage(systemName: "sidebar.left"), style: .plain, target: nil, action: nil)
            setupAccessibility(forSidebarButton: sidebarButton)
            sidebarButton.tag = NavigationBarButton.sidebar.rawValue
            sidebarButton.rx.tap.subscribe(onNext: { [weak self] _ in self?.toggleSidebar(animated: true) }).disposed(by: disposeBag)

            navigationBarLeadingItems = [closeButton, sidebarButton]
        }

        func setupViews() {
            let documentController: ReaderDocumentViewController
            if FeatureGates.enabled.contains(.pdfkitReader) && viewModel.state.isPdfDocument {
                documentController = PDFKitDocumentViewController(viewModel: viewModel)
            } else {
                documentController = HtmlEpubDocumentViewController(viewModel: viewModel)
            }
            documentController.parentDelegate = self
            documentController.pageRegionRenderer = pageRegionRenderer
            documentController.view.translatesAutoresizingMaskIntoConstraints = false

            let annotationToolbar = AnnotationToolbarViewController(
                tools: (viewModel.state.isPdfDocument ? Defaults.shared.pdfAnnotationTools : Defaults.shared.htmlEpubAnnotationTools).map({ $0.type }),
                undoRedoEnabled: viewModel.state.isPdfDocument,
                size: navigationBarHeight
            )
            annotationToolbar.delegate = self

            let pageIndicator = UIView()
            pageIndicator.translatesAutoresizingMaskIntoConstraints = false
            if #available(iOS 26.0.0, *) {
                // The page label floats over the document, on a glass capsule like other floating controls
                pageIndicator.addGlassBackground(cornerConfiguration: .capsule())
            } else {
                pageIndicator.backgroundColor = .systemGray6
                pageIndicator.layer.cornerRadius = 6
                pageIndicator.layer.masksToBounds = true
            }
            pageIndicator.alpha = 0
            let pageIndicatorLabel = UILabel()
            pageIndicatorLabel.translatesAutoresizingMaskIntoConstraints = false
            pageIndicatorLabel.textColor = .label
            pageIndicatorLabel.font = .preferredFont(forTextStyle: .body)
            pageIndicatorLabel.textAlignment = .center
            pageIndicator.addSubview(pageIndicatorLabel)

            add(controller: documentController)
            add(controller: annotationToolbar)
            view.addSubview(documentController.view)
            view.addSubview(annotationToolbar.view)
            view.addSubview(pageIndicator)

            if viewModel.state.isPdfDocument {
                // Buttons to return from a followed link or a jump to another page.
                let handler = IntraDocumentNavigationButtonsHandler(
                    back: { [weak self] in
                        self?.documentController?.navigateBack()
                        self?.intraDocumentNavigationHandler?.backActionExecuted()
                    },
                    forward: { [weak self] in
                        self?.documentController?.navigateForward()
                        self?.intraDocumentNavigationHandler?.forwardActionExecuted()
                    },
                    delegate: self
                )
                handler.interfaceIsVisible = statusBarVisible
                let backButton = handler.backButton
                let forwardButton = handler.forwardButton
                view.addSubview(backButton)
                view.addSubview(forwardButton)
                NSLayoutConstraint.activate([
                    backButton.leadingAnchor.constraint(equalTo: documentController.view.leadingAnchor, constant: 20),
                    documentController.view.bottomAnchor.constraint(equalTo: backButton.bottomAnchor, constant: 40),
                    forwardButton.trailingAnchor.constraint(equalTo: documentController.view.trailingAnchor, constant: -20),
                    forwardButton.heightAnchor.constraint(equalTo: backButton.heightAnchor),
                    forwardButton.centerYAnchor.constraint(equalTo: backButton.centerYAnchor)
                ])
                handler.set(hasBackActions: false, hasForwardActions: false)
                intraDocumentNavigationHandler = handler
            }

            let documentLeftConstraint = documentController.view.leadingAnchor.constraint(equalTo: view.leadingAnchor)
            let documentTopConstraint = documentController.view.topAnchor.constraint(equalTo: view.topAnchor)
            // The document always fills down to the bottom of the screen - the page indicator floats above it - and is
            // only lifted for the read aloud toolbar, which the text can't be allowed to run under.
            let documentBottom = view.bottomAnchor.constraint(equalTo: documentController.view.bottomAnchor)
            let pageIndicatorBottom = view.safeAreaLayoutGuide.bottomAnchor.constraint(equalTo: pageIndicator.bottomAnchor, constant: 0)

            NSLayoutConstraint.activate([
                documentTopConstraint,
                documentBottom,
                view.safeAreaLayoutGuide.trailingAnchor.constraint(equalTo: documentController.view.trailingAnchor),
                documentLeftConstraint,
                pageIndicator.centerXAnchor.constraint(equalTo: documentController.view.centerXAnchor),
                pageIndicatorBottom,
                pageIndicatorLabel.topAnchor.constraint(equalTo: pageIndicator.topAnchor, constant: 6),
                pageIndicator.bottomAnchor.constraint(equalTo: pageIndicatorLabel.bottomAnchor, constant: 6),
                pageIndicatorLabel.leadingAnchor.constraint(equalTo: pageIndicator.leadingAnchor, constant: 12),
                pageIndicator.trailingAnchor.constraint(equalTo: pageIndicatorLabel.trailingAnchor, constant: 12)
            ])

            // The status bar and the navigation bar lie on a translucent background with a line along its bottom edge. A document which
            // runs under the bars shows faintly through it.
            let barBackground = TopBarBackgroundView()
            barBackground.pageColor = view.backgroundColor
            barBackground.translatesAutoresizingMaskIntoConstraints = false
            view.insertSubview(barBackground, aboveSubview: documentController.view)
            let barBackgroundHeight = barBackground.heightAnchor.constraint(equalToConstant: statusBarHeight + navigationBarHeight)
            NSLayoutConstraint.activate([
                barBackground.topAnchor.constraint(equalTo: view.topAnchor),
                barBackground.leadingAnchor.constraint(equalTo: documentController.view.leadingAnchor),
                barBackground.trailingAnchor.constraint(equalTo: documentController.view.trailingAnchor),
                barBackgroundHeight
            ])
            topBarBackground = barBackground
            topBarBackgroundHeight = barBackgroundHeight

            self.documentController = documentController
            annotationToolbarController = annotationToolbar
            documentControllerTop = documentTopConstraint
            documentControllerLeft = documentLeftConstraint
            self.pageIndicator = pageIndicator
            self.pageIndicatorLabel = pageIndicatorLabel
            self.documentBottom = documentBottom
            self.pageIndicatorBottom = pageIndicatorBottom
            annotationToolbarHandler = AnnotationToolbarHandler(controller: annotationToolbar, delegate: self)
            annotationToolbarHandler!.performInitialLayout()
        }

        func setActivity() {
            let kind: OpenItem.Kind
            switch viewModel.state.documentFile.ext.lowercased() {
            case "epub":
                kind = .epub(libraryId: viewModel.state.library.identifier, key: viewModel.state.key)

            case "html", "htm":
                kind = .html(libraryId: viewModel.state.library.identifier, key: viewModel.state.key)

            case "pdf":
                kind = .pdf(libraryId: viewModel.state.library.identifier, key: viewModel.state.key)

            default:
                return
            }
            let openItem = OpenItem(kind: kind, userIndex: 0)
            set(userActivity: .contentActivity(with: [openItem], libraryId: viewModel.state.library.identifier, collectionId: Defaults.shared.selectedCollectionId).set(title: viewModel.state.title))
        }

        func setupObserving() {
            NotificationCenter.default.rx
                .notification(UIApplication.willResignActiveNotification)
                .observe(on: MainScheduler.instance)
                .subscribe(onNext: { [weak self] _ in
                    guard let self else { return }
                    readAloudHandler?.confirmActiveHighlightSession()
                })
                .disposed(by: disposeBag)
        }
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        updateStatusBarHeight()
        annotationToolbarHandler?.viewIsAppearing(editingEnabled: viewModel.state.library.metadataEditable)
        updateContainerInsets(force: true)
        applyNavigationBarButtons(windowSize: windowSize)
        applySourceSidebarStateIfNeeded()
    }

    /// Opens the sidebar when the reader which opened reading mode had it open. Done once the navigation bar items
    /// exist, because opening it also updates the sidebar button.
    private func applySourceSidebarStateIfNeeded() {
        guard let sourceContext, !didApplySourceSidebarState else { return }
        didApplySourceSidebarState = true
        guard sourceContext.isSidebarVisible != isSidebarVisible else { return }
        toggleSidebar(animated: false)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        readAloudHandler?.confirmActiveHighlightSession()
    }

    deinit {
        viewModel.process(action: .changeIdleTimerDisabled(false))
        viewModel.process(action: .deinitialiseReader)
        DDLogInfo("HtmlEpubReaderViewController deinitialized")
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()

        updateNavigationBarButtonsForStatusBarIfNeeded()

        let layoutSize = view.bounds.size
        let isSizeChange = lastLayoutSize != layoutSize
        lastLayoutSize = layoutSize
        if isSizeChange {
            isCompactWidth = traitCollection.isCompactReaderWidth(size: layoutSize)
            layoutSidebar(forViewWidth: layoutSize.width)
        }
        updateStatusBarHeight(allowZero: isSizeChange)
        if isSizeChange || !isChangingInterfaceVisibility || isTopToolbarVisible(forToolbarState: toolbarState) {
            updateContainerInsets()
        }

        guard let documentController else { return }

        if documentController.view.frame.width < AnnotationToolbarHandler.minToolbarWidth && toolbarState.visible && toolbarState.position == .top {
            closeAnnotationToolbar()
        }

        // The space for the toolbar can change while its own size doesn't, like when iPhone Duo folds in landscape, so it checks again how
        // many tools fit.
        if toolbarState.visible {
            annotationToolbarController?.view.setNeedsLayout()
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        // From iOS 17 the trait change registration in `viewDidLoad()` handles this.
        if #available(iOS 17.0, *) { return }
        guard traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) else { return }
        viewModel.process(action: .userInterfaceStyleChanged(currentSystemUserInterfaceStyle))
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        updateNavigationBarButtonsForStatusBarIfNeeded()
    }

    /// The status bar moves beside the navigation bar or above it as the window changes, like when iPhone Duo folds or unfolds or
    /// rotates, which changes how many buttons fit in the bar.
    private func updateNavigationBarButtonsForStatusBarIfNeeded() {
        let isBarSharingRowWithStatusBar = isNavigationBarSharingRowWithStatusBar
        guard lastIsBarSharingRowWithStatusBar != isBarSharingRowWithStatusBar else { return }
        lastIsBarSharingRowWithStatusBar = isBarSharingRowWithStatusBar
        applyNavigationBarButtons(windowSize: windowSize)
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)

        isCompactWidth = traitCollection.isCompactReaderWidth(size: size)

        guard viewIfLoaded != nil else { return }

        layoutSidebar(forViewWidth: size.width)
        // The sidebar covers the document in a compact layout, so it closes the annotation toolbar like opening it does.
        if isSidebarVisible && isCompactWidth && toolbarState.visible {
            closeAnnotationToolbar()
        }
        applyNavigationBarButtons(windowSize: size)
        // The window still has its old size and safe area here, so where the status bar goes is checked again once it has the new ones.
        lastIsBarSharingRowWithStatusBar = nil

        coordinator.animate(alongsideTransition: { [weak self] _ in
            guard let self else { return }
            updateStatusBarHeight(allowZero: true)
            annotationToolbarHandler?.viewWillTransitionToNewSize()
            updateContainerInsets(force: true)
        }, completion: { [weak self] _ in
            guard let self else { return }
            updateNavigationBarButtonsForStatusBarIfNeeded()
            updateStatusBarHeight(allowZero: true)
            updateContainerInsets(force: true)
        })
    }

    override var keyCommands: [UIKeyCommand]? {
        // Command-Plus, Command-Minus and Command-0 are in the View menu of the menu bar, these are other keys for zooming in.
        let commands: [UIKeyCommand] = [
            .init(action: #selector(zoomIn), input: "=", modifierFlags: .command),
            .init(action: #selector(zoomIn), input: "=", modifierFlags: [.command, .shift])
        ]
        // The system uses these combinations for text size, which doesn't apply here
        commands.forEach({ $0.wantsPriorityOverSystemBehavior = true })
        return commands
    }

    @objc private func zoomIn() {
        documentController?.zoomIn()
    }

    override var prefersStatusBarHidden: Bool {
        return !statusBarVisible
    }

    /// Keeps the bar items and the status bar at the top on devices where the system would otherwise move part of them to a vertical bar at the
    /// side (e.g. a landscape iPhone Duo), so that the reader looks the same in every orientation.
    @available(iOS 27.1, *)
    override var preferredVerticalBarBehavior: UIVerticalBarBehavior {
        return .disabled
    }

    // MARK: - State

    private func process(state: HtmlEpubReaderState) {
        if let error = state.error {
            coordinatorDelegate?.show(error: error)
        }

        if state.changes.contains(.toolColor), let color = state.activeTool.flatMap({ state.toolColors[$0] }) {
            annotationToolbarController?.set(activeColor: color)
        }

        if state.changes.contains(.undoState) {
            annotationToolbarController?.didChange(undoState: state.canUndo, redoState: state.canRedo)
        }

        if state.changes.contains(.activeTool) {
            if state.activeTool != nil {
                readAloudHandler?.confirmActiveHighlightSession()
            }
            select(activeTool: state.activeTool)
        }

        if state.changes.contains(.appearance) {
            updateInterface(to: state.settings)
        }

        if state.changes.contains(.settings) || state.changes.contains(.canZoomReset) {
            settingsButton.menu = createSettingsMenu()
        }

        if state.changes.contains(.navigation) {
            intraDocumentNavigationHandler?.set(hasBackActions: state.canNavigateBack, hasForwardActions: state.canNavigateForward)
        }

        if state.changes.contains(.export) {
            update(exportState: state.exportState)
        }

        if state.changes.contains(.lastReadAloudPosition) {
            readAloudHandler?.set(storedPosition: state.lastReadAloudPosition)
        }

        if state.changes.contains(.md5) {
            coordinatorDelegate?.showDocumentChangedAlert { [weak self] in
                self?.close()
            }
            return
        }

        if state.changes.contains(.library) {
            let hidden = !state.library.metadataEditable || !toolbarState.visible
            annotationToolbarHandler?.set(hidden: hidden, animated: true)
            toolbarButton.isToggleOn = toolbarState.visible
            updateNavigationBarTrailingItems()
            applyNavigationBarButtons(windowSize: windowSize)
        }

        if state.changes.contains(.pages) {
            updatePageIndicator(from: state)
            if let pageIndex = state.currentPage?.index {
                sourceContext?.pageChanged(pageIndex)
            }
        }

        if state.changes.contains(.popover) {
            if let key = state.annotationPopoverKey, let rect = state.annotationPopoverRect {
                showPopover(forKey: key, rect: rect)
            } else {
                hidePopover()
            }
        }

        func select(activeTool tool: AnnotationTool?) {
            if let tool = activeAnnotationTool {
                annotationToolbarController?.set(selected: false, to: tool, color: nil)
                activeAnnotationTool = nil
            }

            if let tool {
                let color = viewModel.state.toolColors[tool]
                annotationToolbarController?.set(selected: true, to: tool, color: color)
                activeAnnotationTool = tool
            }
        }

        func showPopover(forKey key: String, rect: CGRect) {
            // With the list of annotations open the annotation is edited there. The outline and thumbnails offer no way to edit it.
            guard !isSidebarVisible || sidebarController?.isShowingAnnotations == false else { return }
            let observable = coordinatorDelegate?.showAnnotationPopover(
                state: viewModel.state,
                sourceRect: rect,
                popoverDelegate: self,
                userInterfaceStyle: viewModel.state.settings.appearance.userInterfaceStyle
            )
            observe(key: key, popoverObservable: observable)
        }

        func hidePopover() {
            // The popover is always wrapped in a navigation controller, whose root is the popover even when a sub-screen is pushed. Dismissing
            // from the presenter also dismisses anything the popover itself has presented.
            guard let presented = navigationController?.presentedViewController as? UINavigationController,
                  !presented.isBeingDismissed,
                  presented.viewControllers.first is AnnotationPopover
            else { return }
            navigationController?.dismiss(animated: true)
        }

        func observe(key: String, popoverObservable observable: PublishSubject<AnnotationPopoverState>?) {
            guard let observable else { return }
            observable.subscribe { [weak self] state in
                guard let self else { return }
                if state.changes.contains(.color) {
                    viewModel.process(action: .setColor(key: key, color: state.color))
                }
                if state.changes.contains(.comment) {
                    viewModel.process(action: .setComment(key: key, comment: state.comment))
                }
                if state.changes.contains(.deletion) {
                    viewModel.process(action: .removeAnnotation(key))
                }
                if state.changes.contains(.tags) {
                    viewModel.process(action: .setTags(key: key, tags: state.tags))
                }
                if state.changes.contains(.highlight) || state.changes.contains(.type) || state.changes.contains(.lineWidth) {
                    viewModel.process(action:
                        .updateAnnotationProperties(
                            key: key,
                            type: state.type,
                            color: state.color,
                            lineWidth: state.lineWidth,
                            highlightText: state.highlightText,
                            highlightFont: state.highlightFont
                        )
                    )
                }
            }
            .disposed(by: disposeBag)
        }
    }

    /// Title of the item the document belongs to, as shown in the library, or of the attachment itself if it has no parent. The name
    /// of the file is used when neither can be read.
    private var itemTitle: String? {
        let request = ReadItemDbRequest(libraryId: viewModel.state.library.identifier, key: viewModel.state.parentKey ?? viewModel.state.key)
        if let title = (try? dbStorage.perform(request: request, on: .main))?.displayTitle.strippedRichTextTags, !title.isEmpty {
            return title
        }
        return viewModel.state.title
    }

    private func updatePageIndicator(from state: HtmlEpubReaderState) {
        if let page = state.currentPage, let pagesCount = state.pagesCount {
            pageIndicatorLabel?.text = "\(page.index + 1) of \(pagesCount)"
        }
        showPageIndicatorBriefly()
    }

    /// Shows the page indicator, which then fades away after a few seconds. It floats above the document rather than shortening it, so
    /// only its visibility changes.
    private func showPageIndicatorBriefly() {
        guard let pageIndicator, viewModel.state.currentPage != nil && viewModel.state.pagesCount != nil else { return }
        pageIndicatorHideWorkItem?.cancel()
        if pageIndicator.alpha < 1 {
            UIView.animate(withDuration: 0.15, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                pageIndicator.alpha = 1
            }
        }
        let workItem = DispatchWorkItem { [weak self] in
            UIView.animate(withDuration: 0.4, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self?.pageIndicator?.alpha = 0
            }
        }
        pageIndicatorHideWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.pageIndicatorDuration, execute: workItem)
    }

    // MARK: - Actions

    private func updateInterface(to settings: HtmlEpubSettings) {
        navigationController?.overrideUserInterfaceStyle = readerUserInterfaceStyle(for: settings.appearance)
        updatePresentedReaderInterface(to: settings)

        func readerUserInterfaceStyle(for appearance: ReaderSettings.Appearance) -> UIUserInterfaceStyle {
            switch appearance {
            case .automatic:
                return .unspecified

            case .light, .sepia:
                return .light

            case .dark:
                return .dark
            }
        }
    }

    private func presentedUserInterfaceStyle(for appearance: ReaderSettings.Appearance) -> UIUserInterfaceStyle {
        switch appearance {
        case .automatic:
            return currentSystemUserInterfaceStyle

        case .light, .sepia:
            return .light

        case .dark:
            return .dark
        }
    }

    private func updatePresentedReaderInterface(to settings: HtmlEpubSettings) {
        navigationController?.presentedViewController?.overrideUserInterfaceStyle = presentedUserInterfaceStyle(for: settings.appearance)
    }

    private var currentSystemUserInterfaceStyle: UIUserInterfaceStyle {
        let windowSceneStyle = view.window?.windowScene?.traitCollection.userInterfaceStyle
        let traitStyle = traitCollection.userInterfaceStyle
        return windowSceneStyle ?? traitStyle
    }

    private func toggleSidebar(animated: Bool) {
        toggleSidebar(animated: animated, sidebarButtonTag: NavigationBarButton.sidebar.rawValue)
        sourceContext?.sidebarVisibilityChanged(isSidebarVisible)
    }

    /// Shows the progress of an export in place of the share button, and the share sheet once the file is ready.
    private func update(exportState: PDFExportState?) {
        var items = navigationBarOverflowItems
        guard let shareId = items.firstIndex(where: { $0.tag == NavigationBarButton.share.rawValue }), let exportState else { return }

        switch exportState {
        case .preparing:
            let button = UIBarButtonItem.activityIndicator()
            button.tag = NavigationBarButton.share.rawValue
            items[shareId] = button

        case .exported(let file):
            DDLogInfo("HtmlEpubReaderViewController: share pdf file - \(file.createUrl().absoluteString)")
            items[shareId] = shareButton
            coordinatorDelegate?.share(url: file.createUrl(), barButton: shareButton)

        case .failed(let error):
            DDLogError("HtmlEpubReaderViewController: could not export pdf - \(error)")
            coordinatorDelegate?.show(error: error)
            items[shareId] = shareButton
        }

        navigationBarOverflowItems = items
        applyNavigationBarButtons(windowSize: view.window?.bounds.size ?? .zero)
    }

    /// Zooming out, back to the actual size and in, in one row.
    private func createZoomMenu() -> UIMenu {
        let zoomOut = UIAction(title: L10n.Menu.View.zoomOut, image: UIImage(systemName: "minus.magnifyingglass"), attributes: .keepsMenuPresented) { [weak self] _ in
            self?.documentController?.zoomOut()
        }
        // Always available, as the menu stays open while zooming and doesn't update.
        let reset = UIAction(title: L10n.Reader.Settings.Zoom.reset, image: UIImage(systemName: "1.magnifyingglass"), attributes: .keepsMenuPresented) { [weak self] _ in
            self?.viewModel.process(action: .resetZoom)
        }
        let zoomIn = UIAction(title: L10n.Menu.View.zoomIn, image: UIImage(systemName: "plus.magnifyingglass"), attributes: .keepsMenuPresented) { [weak self] _ in
            self?.documentController?.zoomIn()
        }
        let menu = UIMenu(title: L10n.Reader.zoom, options: .displayInline, children: [zoomOut, reset, zoomIn])
        menu.preferredElementSize = .small
        return menu
    }

    private func createCopyLinkAction() -> UIAction {
        return UIAction(title: L10n.WebpageBrowser.copyLink, image: UIImage(systemName: "link")) { [weak self] _ in
            guard let url = self?.webpageUrl else { return }
            UIPasteboard.general.url = url
        }
    }

    private func createOpenInBrowserAction() -> UIAction {
        return UIAction(title: L10n.WebpageBrowser.openInBrowser, image: UIImage(systemName: "safari")) { [weak self] _ in
            guard let url = self?.webpageUrl else { return }
            UIApplication.shared.open(url)
        }
    }

    private func createSettingsMenu() -> UIMenu {
        let sections = viewModel.state.settings.createMenuSections(isPdf: viewModel.state.isPdfDocument, isEpub: viewModel.state.isEpubDocument) { [weak self] settings in
            self?.set(settings: settings)
        }
        var resetZoomAttributes: UIMenuElement.Attributes = .keepsMenuPresented
        if !viewModel.state.canZoomReset {
            resetZoomAttributes.insert(.disabled)
        }
        let resetZoom = UIAction(title: L10n.Reader.Settings.Zoom.reset, image: UIImage(systemName: "arrow.left.and.right"), attributes: resetZoomAttributes) { [weak self] _ in
            self?.viewModel.process(action: .resetZoom)
        }
        return ReaderSettingsMenu.createMenu(sections: sections, actions: [resetZoom])
    }

    private func set(settings: HtmlEpubSettings) {
        if settings.appearance == .automatic {
            viewModel.process(action: .userInterfaceStyleChanged(currentSystemUserInterfaceStyle))
        }
        viewModel.process(action: .setSettings(settings))
        sourceContext?.appearanceChanged(settings.appearance)
    }

    /// Presents the structured text of this PDF in its own reader, full screen over this one. Turning reading mode off there returns here, closing
    /// the document there closes this reader as well.
    private func showPdfReadingMode() {
        guard let coordinatorDelegate, (navigationController ?? self).presentedViewController == nil else { return }
        coordinatorDelegate.showReadingMode(
            userInterfaceStyle: viewModel.state.settings.appearance.userInterfaceStyle,
            sourceContext: ReadingModeSourceContext(
                isSidebarVisible: isSidebarVisible,
                toolbarState: toolbarState,
                initialPageIndex: viewModel.state.currentPage?.index,
                selectedAnnotationKey: viewModel.state.selectedAnnotationKey,
                documentPassword: documentController?.enteredPassword,
                appearance: viewModel.state.settings.appearance,
                close: { [weak self] in self?.close() },
                sidebarVisibilityChanged: { _ in },
                toolbarStateChanged: { [weak self] state in self?.toolbarState = state },
                appearanceChanged: { [weak self] appearance in
                    guard let self, viewModel.state.settings.appearance != appearance else { return }
                    var settings = viewModel.state.settings
                    settings.appearance = appearance
                    set(settings: settings)
                },
                // The page read in reading mode is where this reader continues.
                pageChanged: { [weak self] page in
                    guard let self, viewModel.state.currentPage?.index != page else { return }
                    documentController?.show(location: ["pageIndex": page])
                },
                readAloudHandOff: readAloudHandler?.stopForHandOff(),
                readAloudHandedBack: { _ in }
            )
        )
    }

    private func close() {
        guard let sourceContext else {
            navigationController?.presentingViewController?.dismiss(animated: true)
            return
        }
        // Reading mode continues another reader, which is still open behind it. Closing the document means leaving
        // both, while turning reading mode off (the reading mode button) returns to that reader.
        sourceContext.close()
    }

    private func updateStatusBarHeight(allowZero: Bool = false) {
        guard let newStatusBarHeight = (view.scene as? UIWindowScene)?.statusBarManager?.statusBarFrame.height else { return }
        let shouldUpdate = newStatusBarHeight > 0 || allowZero
        guard shouldUpdate else { return }
        statusBarHeight = newStatusBarHeight
    }

    private func currentContainerInsets(forToolbarState state: AnnotationToolbarHandler.State? = nil) -> NSDirectionalEdgeInsets {
        let state = state ?? toolbarState
        let toolbarHeight = isTopToolbarVisible(forToolbarState: state) ? (annotationToolbarController?.size ?? 0) : 0
        // A hidden navigation bar keeps its height, so it can't be part of the inset while the interface is hidden -
        // the document fills the screen and only the toolbar, if it's still shown, insets the content.
        let top = isNavigationBarHidden ? toolbarHeight : (statusBarHeight + navigationBarHeight + toolbarHeight)
        let side = sideToolbarInsets(forToolbarState: state)

        return NSDirectionalEdgeInsets(top: documentScrollsUnderTopBars ? 0 : top, leading: side.leading, bottom: 0, trailing: side.trailing)
    }

    /// Room which the annotation toolbar takes up at the side of the document, so that the content is laid out beside it rather than under it.
    private func sideToolbarInsets(forToolbarState state: AnnotationToolbarHandler.State) -> (leading: CGFloat, trailing: CGFloat) {
        guard state.visible, viewModel.state.library.metadataEditable, let size = annotationToolbarController?.size else { return (0, 0) }
        let inset = isCompactSize(for: .vertical) ? AnnotationToolbarHandler.toolbarCompactInset : AnnotationToolbarHandler.toolbarFullInset

        switch state.position {
        case .leading:
            // Placed by `AnnotationToolbarHandler` from the leading edge of the view, while the document starts after the sidebar beside it.
            let toolbarLeading = inset + max(view.safeAreaInsets.left, additionalToolbarInsets.leading)
            return (max(0, toolbarLeading + size + inset - (documentControllerLeft?.constant ?? 0)), 0)

        case .trailing:
            // Placed by `AnnotationToolbarHandler` from the trailing safe area, where the document ends.
            return (0, inset + size + inset)

        case .top, .pinned:
            return (0, 0)
        }
    }

    /// Height of the bars which cover the top of a document that scrolls under them. It stays the same while the bars are hidden, so that
    /// hiding them doesn't move the document.
    private func currentContentTopInset(forToolbarState state: AnnotationToolbarHandler.State? = nil) -> CGFloat {
        guard documentScrollsUnderTopBars else { return 0 }
        let toolbarHeight = isTopToolbarVisible(forToolbarState: state ?? toolbarState) ? (annotationToolbarController?.size ?? 0) : 0
        return statusBarHeight + navigationBarHeight + toolbarHeight
    }

    private func isTopToolbarVisible(forToolbarState state: AnnotationToolbarHandler.State) -> Bool {
        return state.visible && viewModel.state.library.metadataEditable && state.position == .top
    }

    private func updateContainerInsets(forToolbarState state: AnnotationToolbarHandler.State? = nil, force: Bool = false) {
        if !isNavigationBarHidden {
            topBarBackgroundHeight?.constant = statusBarHeight + navigationBarHeight
        }
        if !isChangingInterfaceVisibility {
            // The background belongs to the bars, wherever they were hidden or shown
            topBarBackground?.alpha = isNavigationBarHidden ? 0 : 1
        }
        let insets = currentContainerInsets(forToolbarState: state)
        let contentTopInset = currentContentTopInset(forToolbarState: state)
        guard force || (insets != lastContainerInsets) || (contentTopInset != lastContentTopInset) else { return }

        lastContainerInsets = insets
        lastContentTopInset = contentTopInset
        documentController?.contentTopInset = contentTopInset
        documentController?.containerInsets = insets
    }

    /// Populates the trailing navigation bar items. `search` and `settings` go into the overflow group (so they
    /// collapse into a "•••" menu when space is tight, in visual order search · settings), while the annotation
    /// toolbar toggle stays fixed inboard of them.
    private func updateNavigationBarTrailingItems() {
        var overflowItems = viewModel.state.isPdfDocument ? [shareButton, searchButton, settingsButton] : [searchButton, settingsButton]
        if isWebpageSnapshot {
            // Zoom, copy link and open in browser, as a button each where the bar is wide and in one menu where it isn't.
            let webpageItems = isCompactWidth ? [webpageButton] : [zoomButton] + (webpageUrl != nil ? [copyLinkButton, openInBrowserButton] : [])
            overflowItems.insert(contentsOf: webpageItems, at: 0)
        }
        navigationBarOverflowItems = overflowItems
        navigationBarTrailingFixedItems = viewModel.state.library.metadataEditable ? [toolbarButton] : []
    }
}

extension HtmlEpubReaderViewController: IntraDocumentNavigationButtonsHandlerDelegate {
    var sidebarView: UIView? {
        return sidebarController?.view
    }
}

extension HtmlEpubReaderViewController: AnnotationToolbarHandlerDelegate {
    var additionalToolbarInsets: NSDirectionalEdgeInsets {
        let leading = isSidebarVisible ? (documentControllerLeft?.constant ?? 0) : 0
        return NSDirectionalEdgeInsets(top: documentControllerTop.constant, leading: leading, bottom: 0, trailing: 0)
    }

    var isNavigationBarHidden: Bool {
        navigationController?.navigationBar.isHidden ?? false
    }

    var containerView: UIView {
        return view
    }

    func layoutIfNeeded() {
        view.layoutIfNeeded()
    }

    func setNeedsLayout() {
        view.setNeedsLayout()
    }

    func hideSidebarIfNeeded(forPosition position: AnnotationToolbarHandler.State.Position, isToolbarSmallerThanMinWidth: Bool, animated: Bool) {
        guard isSidebarVisible && (position == .pinned || (position == .top && isToolbarSmallerThanMinWidth)) else { return }
        toggleSidebar(animated: animated)
    }

    func setNavigationBar(hidden: Bool, animated: Bool) {
        navigationController?.setNavigationBarHidden(hidden, animated: animated)
        topBarBackground?.alpha = hidden ? 0 : 1
    }

    func setNavigationBar(alpha: CGFloat) {
        navigationController?.navigationBar.alpha = alpha
        topBarBackground?.alpha = alpha
    }

    func setDocumentInterface(hidden: Bool) {
    }
    
    func annotationToolbarWillChange(state: AnnotationToolbarHandler.State, statusBarVisible: Bool) {
        updateContainerInsets(forToolbarState: state)
    }

    func topDidChange(forToolbarState state: AnnotationToolbarHandler.State) {
        documentControllerTop.constant = 0
        if isChangingInterfaceVisibility && !isTopToolbarVisible(forToolbarState: state) {
            return
        }
        updateContainerInsets(forToolbarState: state)
    }

    func updateStatusBar() {
        navigationController?.setNeedsStatusBarAppearanceUpdate()
        setNeedsStatusBarAppearanceUpdate()
    }
}

extension HtmlEpubReaderViewController: AnnotationToolbarDelegate {
    var rotation: AnnotationToolbarViewController.Rotation {
        return .horizontal
    }

    var canUndo: Bool {
        return viewModel.state.canUndo
    }

    var canRedo: Bool {
        return viewModel.state.canRedo
    }

    var maxAvailableToolbarSize: CGFloat {
        switch toolbarState.position {
        case .top, .pinned:
            return view.frame.width

        case .leading, .trailing:
            // The toolbar stands at the side from below the bars, so its room is the height left, which in landscape on an iPhone, e.g. a folded
            // iPhone Duo, is much less than the width.
            let inset = isCompactSize(for: .vertical) ? AnnotationToolbarHandler.toolbarCompactInset : AnnotationToolbarHandler.toolbarFullInset
            let top = inset + (annotationToolbarHandler?.topOffsets(statusBarVisible: statusBarVisible).total ?? 0)
            var bottom = view.bounds.height - view.safeAreaInsets.bottom
            if let intraDocumentNavigationHandler {
                if toolbarState.position == .leading, intraDocumentNavigationHandler.showsBackButton {
                    bottom = min(intraDocumentNavigationHandler.backButton.convert(intraDocumentNavigationHandler.backButton.bounds, to: view).minY, bottom)
                } else if toolbarState.position == .trailing, intraDocumentNavigationHandler.showsForwardButton {
                    bottom = min(intraDocumentNavigationHandler.forwardButton.convert(intraDocumentNavigationHandler.forwardButton.bounds, to: view).minY, bottom)
                }
            }
            return bottom - top - inset
        }
    }

    func isCompactSize(for rotation: AnnotationToolbarViewController.Rotation) -> Bool {
        switch rotation {
        case .horizontal:
            return isCompactWidth

        case .vertical:
            return view.frame.height <= 650
        }
    }

    func toggle(tool: AnnotationTool, options: AnnotationToolOptions) {
        viewModel.process(action: .toggleTool(tool))
    }

    func showToolOptions(sourceItem: UIPopoverPresentationControllerSourceItem) {
        guard let tool = viewModel.state.activeTool else { return }
        let colorHex = viewModel.state.toolColors[tool]?.hexString

        coordinatorDelegate?.showToolSettings(
            tool: tool,
            colorHex: colorHex,
            sizeValue: viewModel.state.toolSizes[tool].flatMap(Float.init),
            sourceItem: sourceItem,
            userInterfaceStyle: viewModel.state.settings.appearance.userInterfaceStyle
        ) { [weak self] newColor, newSize in
            self?.viewModel.process(action: .setToolOptions(color: newColor, size: newSize.flatMap(CGFloat.init), tool: tool))
        }
    }

    func performUndo() {
        documentController?.undo()
    }

    func performRedo() {
        documentController?.redo()
    }
}

extension HtmlEpubReaderViewController: UIPopoverPresentationControllerDelegate {
    func popoverPresentationControllerDidDismissPopover(_ popoverPresentationController: UIPopoverPresentationController) {
        viewModel.process(action: .annotationPopoverDismissed)
    }
}

extension HtmlEpubReaderViewController: HtmlEpubReaderContainerDelegate {
    func annotationPreview(for key: String) -> UIImage? {
        return documentController?.annotationPreview(for: key)
    }

    var annotationPreviewRendered: Observable<(String, UIImage)>? {
        return documentController?.annotationPreviewRendered.asObservable()
    }

    func setTextAnnotationFontSize(key: String, size: CGFloat) {
        documentController?.setTextAnnotationFontSize(key: key, size: size)
    }

    func mergeAnnotations(keys: [String]) {
        documentController?.mergeAnnotations(keys: keys)
    }

    var isReadAloudAvailable: Bool {
        readAloudHandler != nil
    }

    func documentContentInitialized(didSucceed: Bool) {
        readingModeHandler?.documentContentInitialized(didSucceed: didSucceed)
        guard didSucceed, let sourceContext else { return }
        guard let handOff = sourceContext.readAloudHandOff else {
            // Standalone reading mode opens at the page of the source reader. The selected annotation is scrolled to from there, so that the page
            // stays when the annotation isn't in the structured text.
            viewModel.process(action: .focusSelectedAnnotationInDocument)
            return
        }
        // The structured text is displayed, so the sentence can be looked up in it and read on from there. The view stays at the page of the source
        // reader, which follows read aloud, instead of moving to the selected annotation, because read aloud continues where it was.
        readAloudHandler?.continueHandedOffSession(handOff)
    }

    func show(url: URL) {
        coordinatorDelegate?.show(url: url)
    }

    func copyQuotation(text: String, pageLabel: String?) {
        guard let parentKey = viewModel.state.parentKey else { return }
        coordinatorDelegate?.copyQuotation(using: self, text: text, pageLabel: pageLabel, itemId: parentKey, libraryId: viewModel.state.library.identifier)
    }

    func startReadAloudFromSelection(sourcePosition: ReaderSourcePosition?) {
        guard let readAloudHandler else { return }
        if let sourcePosition {
            readAloudHandler.speechManager.start(.readerSelection(sourcePosition))
        } else {
            readAloudHandler.startOrResumeSpeech()
        }
    }

    func documentDidScroll() {
        showPageIndicatorBriefly()
    }

    func setReaderBackground(color: UIColor) {
        view.backgroundColor = color
        topBarBackground?.pageColor = color
    }

    func toggleInterfaceVisibility() {
        let isHidden = !(navigationController?.navigationBar.isHidden ?? false)
        let shouldChangeNavigationBarVisibility = !toolbarState.visible || toolbarState.position != .pinned

        if !isHidden && shouldChangeNavigationBarVisibility && navigationController?.navigationBar.isHidden == true {
            navigationController?.setNavigationBarHidden(false, animated: false)
            navigationController?.navigationBar.alpha = 0
        }

        isChangingInterfaceVisibility = true
        statusBarVisible = !isHidden
        intraDocumentNavigationHandler?.interfaceIsVisible = !isHidden
        annotationToolbarHandler?.interfaceVisibilityDidChange()
        updateContainerInsets(force: true)

        UIView.animate(withDuration: 0.15, animations: { [weak self] in
            guard let self else { return }
            updateStatusBar()
            view.layoutIfNeeded()
            if shouldChangeNavigationBarVisibility {
                navigationController?.navigationBar.alpha = isHidden ? 0 : 1
                navigationController?.setNavigationBarHidden(isHidden, animated: false)
                topBarBackground?.alpha = isHidden ? 0 : 1
            }
            view.layoutIfNeeded()
            annotationToolbarHandler?.interfaceVisibilityDidChange()
            updateContainerInsets(force: true)
        }, completion: { [weak self] _ in
            guard let self else { return }
            isChangingInterfaceVisibility = false
            updateContainerInsets(force: true)
        })

        if isHidden && isSidebarVisible {
            toggleSidebar(animated: true)
        }

        readAloudHandler?.readAloudControlsShouldChange(isNavbarHidden: isHidden)
    }
}

extension HtmlEpubReaderViewController: ParentWithSidebarController {
    func initializeSidebarIfNeeded() {
        guard sidebarController == nil, let annotationToolbarController else { return }
        let sidebarController = HtmlEpubSidebarViewController(viewModel: viewModel)
        sidebarController.parentDelegate = self
        sidebarController.coordinatorDelegate = coordinatorDelegate
        sidebarController.view.translatesAutoresizingMaskIntoConstraints = false

        let separator = UIView()
        separator.translatesAutoresizingMaskIntoConstraints = false
        separator.backgroundColor = Asset.Colors.annotationSidebarBorderColor.color

        add(controller: sidebarController)
        view.insertSubview(sidebarController.view, aboveSubview: annotationToolbarController.view)
        view.insertSubview(separator, aboveSubview: sidebarController.view)

        let sidebarLeftConstraint = sidebarController.view.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: -sidebarWidth)
        let sidebarWidthConstraint = sidebarController.view.widthAnchor.constraint(equalToConstant: sidebarWidth)
        NSLayoutConstraint.activate([
            sidebarController.view.topAnchor.constraint(equalTo: view.topAnchor),
            sidebarController.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            sidebarWidthConstraint,
            sidebarLeftConstraint,
            view.pixelConstraint(separator.widthAnchor),
            separator.leadingAnchor.constraint(equalTo: sidebarController.view.trailingAnchor),
            separator.topAnchor.constraint(equalTo: view.topAnchor),
            separator.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        // The edge of the sidebar is dragged to resize it, and double tapped to give it back its standard width.
        let resizeHandle = SidebarResizeHandleView()
        resizeHandle.translatesAutoresizingMaskIntoConstraints = false
        resizeHandle.isEnabled = { [weak self] in
            guard let self else { return false }
            return isSidebarVisible && !isCompactWidth
        }
        let resizePan = UIPanGestureRecognizer(target: self, action: #selector(resizeSidebar(_:)))
        resizePan.allowedScrollTypesMask = []
        resizeHandle.addGestureRecognizer(resizePan)
        let resizeReset = UITapGestureRecognizer(target: self, action: #selector(resetSidebarWidth(_:)))
        resizeReset.numberOfTapsRequired = 2
        resizeHandle.addGestureRecognizer(resizeReset)
        view.insertSubview(resizeHandle, aboveSubview: separator)
        NSLayoutConstraint.activate([
            resizeHandle.centerXAnchor.constraint(equalTo: separator.centerXAnchor),
            resizeHandle.widthAnchor.constraint(equalToConstant: SidebarResizeHandleView.width),
            resizeHandle.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            resizeHandle.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        sidebarResizeHandle = resizeHandle

        self.sidebarController = sidebarController
        intraDocumentNavigationHandler?.updateButtonsZPosition()
        sidebarControllerLeft = sidebarLeftConstraint
        sidebarControllerWidth = sidebarWidthConstraint
        view.layoutIfNeeded()
    }
}

extension HtmlEpubReaderViewController {
    /// Follows the view rather than the screen the app started on, so that the sidebar still fits when the window changes size, like
    /// when iPhone Duo folds or unfolds or iPhone rotates.
    var sidebarWidth: CGFloat {
        return sidebarWidth(forViewWidth: view.bounds.width)
    }

    /// Width of the sidebar in a view of the given width: the one the person gave it by dragging its edge, where it's beside the document,
    /// and the standard one otherwise.
    private func sidebarWidth(forViewWidth width: CGFloat) -> CGFloat {
        let resizedWidth = Defaults.shared.readerSidebarWidth
        guard resizedWidth > 0, !traitCollection.isCompactReaderWidth(size: CGSize(width: width, height: 0)) else {
            return PDFReaderLayout.sidebarWidth(forViewWidth: width, traitCollection: traitCollection)
        }
        return PDFReaderLayout.resizedSidebarWidth(resizedWidth, forViewWidth: width)
    }

    @objc private func resizeSidebar(_ recognizer: UIPanGestureRecognizer) {
        switch recognizer.state {
        case .began:
            sidebarWidthBeforeResize = sidebarControllerWidth?.constant ?? sidebarWidth
            sidebarResizeHandle?.isHighlighted = true

        case .changed:
            // The sidebar is on the leading side, which is the right one in a right-to-left language.
            let direction: CGFloat = view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1
            let width = sidebarWidthBeforeResize + recognizer.translation(in: view).x * direction
            Defaults.shared.readerSidebarWidth = Double(PDFReaderLayout.resizedSidebarWidth(width, forViewWidth: view.bounds.width))
            applySidebarWidth(animated: false)

        case .ended, .cancelled, .failed:
            sidebarResizeHandle?.isHighlighted = false

        default:
            break
        }
    }

    @objc private func resetSidebarWidth(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        Defaults.shared.readerSidebarWidth = 0
        applySidebarWidth(animated: true)
    }

    /// Lays out the visible sidebar and the document beside it after the width of the sidebar changed.
    private func applySidebarWidth(animated: Bool) {
        layoutSidebar(forViewWidth: view.bounds.width)
        if toolbarState.visible {
            annotationToolbarHandler?.recalculateConstraints()
        }
        let layout: () -> Void = { [weak self] in
            guard let self else { return }
            annotationToolbarController?.prepareForSizeChange()
            view.layoutIfNeeded()
            annotationToolbarController?.sizeDidChange()
        }
        if animated {
            UIView.animate(withDuration: 0.25, animations: layout)
        } else {
            layout()
        }
    }

    /// Fits the sidebar to a view of the given width, as it changes between covering the document and sitting beside it.
    fileprivate func layoutSidebar(forViewWidth width: CGFloat) {
        guard let sidebarControllerWidth else { return }
        let sidebarWidth = sidebarWidth(forViewWidth: width)
        sidebarControllerWidth.constant = sidebarWidth
        if isSidebarVisible {
            documentControllerLeft?.constant = isCompactWidth ? 0 : sidebarWidth
        } else {
            sidebarControllerLeft?.constant = -sidebarWidth
        }
    }
}

extension HtmlEpubReaderViewController: ReaderAnnotationsDelegate {
    func parseAndCacheIfNeededAttributedText(for annotation: ReaderAnnotation, with font: UIFont) -> NSAttributedString? {
        guard let text = annotation.text, !text.isEmpty else { return nil }

        if let attributedText = viewModel.state.texts[annotation.key]?.1[font] {
            return attributedText
        }

        viewModel.process(action: .parseAndCacheText(key: annotation.key, text: text, font: font))
        return viewModel.state.texts[annotation.key]?.1[font]
    }

    func parseAndCacheIfNeededAttributedComment(for annotation: ReaderAnnotation) -> NSAttributedString? {
        let comment = annotation.comment
        guard !comment.isEmpty else { return nil }

        if let attributedComment = viewModel.state.comments[annotation.key] {
            return attributedComment
        }

        viewModel.process(action: .parseAndCacheComment(key: annotation.key, comment: comment))
        return viewModel.state.comments[annotation.key]
    }
}

extension HtmlEpubReaderViewController: HtmlEpubSidebarDelegate {
    var thumbnailRendered: Observable<(Int, UIImage)>? {
        return documentController?.thumbnailRendered.asObservable()
    }

    var pageLabels: [String] {
        return documentController?.pageLabels ?? []
    }

    var canModifyPages: Bool {
        let library = viewModel.state.library
        return viewModel.state.isPdfDocument && library.metadataEditable && library.filesEditable && documentController?.canModifyPages == true
    }

    func modifyPages(_ modification: PdfPageModification) {
        viewModel.process(action: .modifyPages(modification, password: documentController?.enteredPassword))
    }

    func renderThumbnails(pageIndexes: [Int], maxHeight: CGFloat) {
        documentController?.renderThumbnails(pageIndexes: pageIndexes, maxHeight: maxHeight)
    }

    func tableOfContentsSelected(location: [String: Any]) {
        documentController?.show(location: location)
        if isSidebarVisible && sidebarController?.view.frame.width == view.frame.width {
            toggleSidebar(animated: true)
        }
    }
}

extension HtmlEpubReaderViewController: SpeechManagerDelegate {
    var documentTitle: String? {
        return viewModel.state.title
    }

    /// The controller which displays a PDF with PDFKit, if it's in use. Read aloud then works with pages and their geometry, like in the
    /// previous PDF reader, instead of positions in the structured text, which only the web reader can resolve.
    private var pdfKitController: PDFKitDocumentViewController? {
        return documentController as? PDFKitDocumentViewController
    }

    var documentFile: FileData? {
        if pdfKitController != nil {
            // PDFKit displays the attachment itself, there is no temporary copy
            return viewModel.state.originalFile as? FileData
        }
        return viewModel.state.documentFile as? FileData
    }

    var documentSidecarFile: FileData? {
        // `documentFile` is a temporary copy deleted when the reader closes, so derived data is stored next to the attachment.
        return viewModel.state.originalFile as? FileData
    }

    var documentPassword: String? {
        // The password entered in the reader for a locked PDF, whether PDFKit or the web reader displays it.
        if let password = documentController?.enteredPassword {
            return password
        }
        // HTML/EPUB documents are never locked/encrypted. The source document of standalone reading mode (a PDF) can be.
        return sourceContext?.documentPassword
    }

    // Read-aloud treats the whole HTML/EPUB document as a single structured-document-text page (index 0): its content
    // has no page geometry (DomAnchor), so all read-aloud paragraphs live on page 0. The reader's reflowable view pages
    // don't map to SDT pages, so these report the single page 0 (playback starts at the document beginning; page-follow
    // is not supported — see `moved(to:from:)`).
    func getCurrentPageIndex() -> Int {
        return pdfKitController?.currentPageIndex ?? 0
    }

    func getNextPageIndex(from currentPageIndex: Int) -> Int? {
        guard let pdfKitController, currentPageIndex + 1 < pdfKitController.pageCount else { return nil }
        return currentPageIndex + 1
    }

    func getPreviousPageIndex(from currentPageIndex: Int) -> Int? {
        guard pdfKitController != nil, currentPageIndex > 0 else { return nil }
        return currentPageIndex - 1
    }

    func pageIndex(forStructuredDocumentTextPage page: Int) -> Int? {
        if let pdfKitController {
            return page >= 0 && page < pdfKitController.pageCount ? page : nil
        }
        return page == 0 ? 0 : nil
    }

    func structuredDocumentTextPage(forPageIndex pageIndex: Int) -> Int? {
        if let pdfKitController {
            return pageIndex >= 0 && pageIndex < pdfKitController.pageCount ? pageIndex : nil
        }
        return pageIndex == 0 ? 0 : nil
    }

    func moved(to pageIndex: Int, from previousPageIndex: Int) {
        if let pdfKitController {
            // Follow only if the user is still viewing the page which was being read
            if pdfKitController.currentPageIndex == previousPageIndex {
                pdfKitController.show(location: ["pageIndex": pageIndex])
            }
            return
        }
        // Visual page-follow during playback is not yet supported for HTML/EPUB (there is no structured-document-text
        // page → reader-location mapping). No-op for now; audio playback still advances through the whole document.
    }

    func focusPage(_ pageIndex: Int) {
        pdfKitController?.show(location: ["pageIndex": pageIndex])
        // See `moved(to:from:)`. No-op for now.
    }

    var readAloudUsesSDTSegments: Bool {
        return pdfKitController == nil
    }

    func readAloudLoaded(sdtPackData: Data, packVersion: Int, schemaMajorVersion: Int) {
        guard pdfKitController == nil else { return }
        guard let documentController else {
            DDLogError("HtmlEpubReaderViewController: can't hand SDT pack to reader, document controller missing")
            return
        }
        // Segments and positions are built and mapped natively from the same pack (`SDTReadAloudSegments`,
        // `SDTPositionMapper`), but the reader needs it too, to spotlight the text being read and to create annotations.
        documentController.setSDTPack(bytes: sdtPackData, packVersion: packVersion, schemaMajorVersion: schemaMajorVersion)
    }

    func readAloudVisibleStartBlockIndex(completion: @escaping (Int?) -> Void) {
        guard let documentController else {
            completion(nil)
            return
        }
        documentController.getReadAloudStartBlockIndex(completion: completion)
    }

    func readAloudHighlightChanged(position: ReadAloudPosition, pageIndex: Int) {
        if case .pdf(let rects) = position {
            pdfKitController?.updateReadAloudHighlight(rects: rects, pageIndex: pageIndex)
            return
        }
        // Spotlight the currently-spoken segment in the web view via its reader SDT position.
        guard case .htmlEpub(let sdtStart, let sdtEnd) = position else { return }
        readAloudSpotlight = (sdtStart, sdtEnd)
        documentController?.setReadAloudSpotlight(sdtStart: sdtStart, sdtEnd: sdtEnd)
    }

    func annotationPreviewChanged(position: ReadAloudPosition, pageIndex: Int, tool: AnnotationTool, color: String) {
        if case .pdf(let rects) = position {
            if let pdfKitController, pdfKitController.currentPageIndex != pageIndex {
                pdfKitController.show(location: ["pageIndex": pageIndex])
            }
            pdfKitController?.updateAnnotationPreview(rects: rects, pageIndex: pageIndex, tool: tool, color: color)
            return
        }
        // Render/resize/restyle the preview annotation in the document. It's stored in the database when the session is confirmed.
        guard case .htmlEpub(let sdtStart, let sdtEnd) = position else { return }
        documentController?.setReadAloudAnnotation(type: tool, color: color, sdtStart: sdtStart, sdtEnd: sdtEnd)
    }

    func createAnnotation(ofType tool: AnnotationTool, color: String, position: ReadAloudPosition, onPage pageIndex: Int) {
        if case .pdf(let rects) = position {
            pdfKitController?.createAnnotation(tool: tool, rects: rects, pageIndex: pageIndex, color: color)
            return
        }
        // Confirmed highlight session: store the preview annotation reported by the document (single DB write).
        documentController?.endReadAloudAnnotationSession(store: true)
    }

    func clearAnnotationPreview() {
        // Session ended. This is also called right after `createAnnotation` when the session was confirmed, in which case the session is already ended and nothing is discarded.
        documentController?.endReadAloudAnnotationSession(store: false)
        pdfKitController?.clearAnnotationPreview()
    }
}

extension HtmlEpubReaderViewController: ReadAloudViewDelegate {
    func readAloudToolbarChanged(height: CGFloat) {
        let toolbarHeightAboveSafeArea = max(0, height - view.safeAreaInsets.bottom)
        documentBottom?.constant = height
        pageIndicatorBottom?.constant = toolbarHeightAboveSafeArea + 8
        view.layoutIfNeeded()
    }

    func presentReadAloudOnboarding(language: String?, detectedLanguage: String, completion: @escaping (SpeechVoice?) -> Void) {
        coordinatorDelegate?.showReadAloudOnboarding(
            from: self,
            language: language,
            detectedLanguage: detectedLanguage,
            userInterfaceStyle: viewModel.state.settings.appearance.userInterfaceStyle,
            completion: completion
        )
    }

    func presentReadAloudVoicePicker(currentVoice: SpeechVoice, language: String?, detectedLanguage: String, selectionChanged: @escaping (ReadAloudVoiceChange) -> Void) {
        coordinatorDelegate?.showVoicePicker(
            for: currentVoice,
            language: language,
            detectedLanguage: detectedLanguage,
            userInterfaceStyle: viewModel.state.settings.appearance.userInterfaceStyle,
            selectionChanged: selectionChanged
        )
    }

    func presentReadAloudAddMoreTime() {
        coordinatorDelegate?.showReadAloudAddMoreTime(from: self)
    }

    func addReadAloudControlsViewToAnnotationToolbar(view: AnnotationToolbarLeadingView) {
        annotationToolbarHandler?.setLeadingView(view: view)
    }

    func removeReadAloudControlsViewFromAnnotationToolbar() {
        annotationToolbarHandler?.setLeadingView(view: nil)
    }

    func clearSpeechHighlight() {
        // Clear the read-aloud spotlight when playback stops.
        readAloudSpotlight = nil
        documentController?.clearReadAloudSpotlight()
        pdfKitController?.clearReadAloudHighlight()
    }

    func showSpeechHighlighterOverlay(_ overlay: ReadAloudHighlighterOverlayView, isCompact: Bool, speechControlsView: UIView?, animated: Bool) {
        view.addSubview(overlay)
        setupConstraints()
        if !animated {
            view.layoutIfNeeded()
        } else {
            overlay.alpha = 0
            view.layoutIfNeeded()
            UIView.animate(withDuration: 0.15, delay: 0, options: .curveEaseOut) {
                overlay.alpha = 1
            }
        }

        func setupConstraints() {
            if isCompact {
                let bottomAnchor: NSLayoutYAxisAnchor
                if let speechControlsView, speechControlsView.superview != nil {
                    bottomAnchor = speechControlsView.topAnchor
                } else {
                    bottomAnchor = view.safeAreaLayoutGuide.bottomAnchor
                }
                NSLayoutConstraint.activate([
                    overlay.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
                    overlay.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
                    overlay.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8)
                ])
            } else {
                let topConstraint = overlay.topAnchor.constraint(equalTo: view.topAnchor, constant: max(containerTopInset, lastContentTopInset ?? 0) + 20)
                speechHighlighterTopConstraint = topConstraint
                NSLayoutConstraint.activate([
                    topConstraint,
                    overlay.centerXAnchor.constraint(equalTo: documentController?.view.centerXAnchor ?? view.centerXAnchor),
                    overlay.widthAnchor.constraint(greaterThanOrEqualToConstant: 320),
                    overlay.widthAnchor.constraint(lessThanOrEqualToConstant: 500)
                ])
            }
        }
    }

    func hideSpeechHighlighterOverlay(_ overlay: ReadAloudHighlighterOverlayView) {
        speechHighlighterTopConstraint = nil
        UIView.animate(withDuration: 0.15, delay: 0, options: .curveEaseIn, animations: {
            overlay.alpha = 0
        }, completion: { _ in
            overlay.removeFromSuperview()
        })
    }

    func updateSpeechHighlightStyle(tool: AnnotationTool, color: String) {
        // Re-style the preview annotation (same range, new tool/color) mid-session.
        guard let sdt = readAloudHandler?.speechManager.currentHighlightSDTRange else { return }
        documentController?.setReadAloudAnnotation(type: tool, color: color, sdtStart: sdt.start, sdtEnd: sdt.end)
    }
}

/// Background of the status bar and the navigation bar: the color of the page, through which a document that runs under the bars shows
/// faintly, with a line along the bottom edge which separates the bars from the document.
private final class TopBarBackgroundView: UIView {
    /// Background color of the document.
    var pageColor: UIColor? {
        didSet {
            backgroundColor = pageColor?.withAlphaComponent(0.8)
        }
    }

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        let separator = UIView()
        separator.backgroundColor = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        addSubview(separator)
        NSLayoutConstraint.activate([
            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: bottomAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1 / max(traitCollection.displayScale, 1))
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

// MARK: - Menu bar

extension HtmlEpubReaderViewController: MainMenuActions {
    private var isPdf: Bool {
        return viewModel.state.isPdfDocument
    }

    /// Page shown and the number of pages, for the Go menu. PDFs only.
    private var pageNavigation: (current: Int, count: Int)? {
        guard isPdf, let current = viewModel.state.currentPage?.index, let count = viewModel.state.pagesCount, count > 0 else { return nil }
        return (current, count)
    }

    private var canShowReadingMode: Bool {
        guard FeatureGates.enabled.contains(.readingMode) else { return false }
        if readingModeHandler != nil {
            return true
        }
        return isPdf && !viewModel.state.kind.isStandaloneReadingMode && viewModel.state.documentFile is FileData
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        let state = viewModel.state
        switch action {
        case MainMenu.performClose:
            // `performClose(_:)` is only overridden on iOS 26, where the File menu has Close.
            if #available(iOS 26.0, *) {
                return true
            }
            return super.canPerformAction(action, withSender: sender)

        case #selector(toggleSidebar(_:)), #selector(zoteroZoomIn(_:)), #selector(zoteroZoomOut(_:)):
            return true

        case MainMenu.undo:
            // While text is edited, the undo of the text is meant.
            return isPdf && state.canUndo && !MainMenu.isEditingText

        case MainMenu.redo:
            return isPdf && state.canRedo && !MainMenu.isEditingText

        case #selector(zoteroResetZoom(_:)):
            return state.canZoomReset

        case #selector(find(_:)):
            return documentController != nil

        case #selector(zoteroExportPdf(_:)):
            return isPdf && !state.kind.isStandaloneReadingMode

        case #selector(zoteroExportAnnotatedPdf(_:)):
            return isPdf && !state.kind.isStandaloneReadingMode && !state.annotations.isEmpty

        case #selector(zoteroCopyCitation(_:)), #selector(zoteroCopyBibliography(_:)):
            return state.parentKey != nil

        case #selector(zoteroSetReaderSetting(_:)):
            guard let (kind, _) = MainMenu.readerSetting(from: sender) else { return true }
            switch kind {
            case .appearance:
                return true

            case .pageFitting, .pageMode, .scrollDirection:
                return isPdf && !state.kind.isStandaloneReadingMode

            case .pageTransition:
                return state.isEpubDocument

            case .pageSpreads:
                return isPdf && !state.kind.isStandaloneReadingMode && state.settings.pdfPageMode == .double
            }

        case #selector(zoteroToggleAnnotationToolbar(_:)):
            return state.library.metadataEditable

        case #selector(zoteroToggleReadingMode(_:)):
            return canShowReadingMode

        case #selector(zoteroToggleReadAloud(_:)):
            return readAloudHandler != nil

        case #selector(zoteroGoBack(_:)):
            return state.canNavigateBack

        case #selector(zoteroGoForward(_:)):
            return state.canNavigateForward

        case #selector(zoteroPreviousPage(_:)), #selector(zoteroFirstPage(_:)):
            return (pageNavigation?.current ?? 0) > 0

        case #selector(zoteroNextPage(_:)), #selector(zoteroLastPage(_:)):
            guard let pageNavigation else { return false }
            return pageNavigation.current + 1 < pageNavigation.count

        case #selector(zoteroGoToPage(_:)):
            return (pageNavigation?.count ?? 0) > 1

        default:
            return super.canPerformAction(action, withSender: sender)
        }
    }

    override func validate(_ command: UICommand) {
        super.validate(command)
        switch command.action {
        case MainMenu.performClose:
            if #available(iOS 26.0, *) {
                command.title = L10n.Menu.File.closeDocument
            }

        case #selector(toggleSidebar(_:)):
            command.title = isSidebarVisible ? L10n.Menu.View.hideSidebar : L10n.Menu.View.showSidebar

        case #selector(zoteroToggleAnnotationToolbar(_:)):
            command.title = toolbarState.visible ? L10n.Menu.View.hideAnnotationToolbar : L10n.Menu.View.showAnnotationToolbar

        case #selector(zoteroToggleReadingMode(_:)):
            command.state = viewModel.state.kind.isStandaloneReadingMode ? .on : .off

        case #selector(zoteroSetReaderSetting(_:)):
            guard let (kind, value) = MainMenu.readerSetting(from: command) else { return }
            let settings = viewModel.state.settings
            let current: UInt
            switch kind {
            case .appearance: current = settings.appearance.rawValue
            case .pageFitting: current = settings.pdfPageFitting.rawValue
            case .pageMode: current = settings.pdfPageMode.rawValue
            case .pageSpreads: current = settings.pdfFirstPageSingle ? 0 : 1
            case .scrollDirection: current = settings.pdfScrollDirection.rawValue
            case .pageTransition: current = settings.epubPageTransition.rawValue
            }
            command.state = current == value ? .on : .off

        default:
            break
        }
    }

    // File

    /// Close of the File menu closes the document rather than the window.
    @available(iOS 26.0, *)
    override func performClose(_ sender: Any?) {
        close()
    }

    @objc func zoteroExportPdf(_ sender: Any?) {
        viewModel.process(action: .export(includeAnnotations: false, password: nil))
    }

    @objc func zoteroExportAnnotatedPdf(_ sender: Any?) {
        viewModel.process(action: .export(includeAnnotations: true, password: documentController?.enteredPassword))
    }

    // Edit

    @objc func undo(_ sender: Any?) {
        performUndo()
    }

    @objc func redo(_ sender: Any?) {
        performRedo()
    }

    @objc func zoteroCopyCitation(_ sender: Any?) {
        guard let parentKey = viewModel.state.parentKey else { return }
        coordinatorDelegate?.copyCitation(using: self, for: parentKey, libraryId: viewModel.state.library.identifier)
    }

    @objc func zoteroCopyBibliography(_ sender: Any?) {
        guard let parentKey = viewModel.state.parentKey else { return }
        coordinatorDelegate?.copyBibliography(using: self, for: parentKey, libraryId: viewModel.state.library.identifier)
    }

    override func find(_ sender: Any?) {
        guard let documentController else { return }
        coordinatorDelegate?.showSearch(
            viewModel: viewModel,
            documentController: documentController,
            text: nil,
            sender: searchButton,
            userInterfaceStyle: presentedUserInterfaceStyle(for: viewModel.state.settings.appearance)
        )
    }

    // View

    @objc func zoteroZoomIn(_ sender: Any?) {
        documentController?.zoomIn()
    }

    @objc func zoteroZoomOut(_ sender: Any?) {
        documentController?.zoomOut()
    }

    @objc func zoteroResetZoom(_ sender: Any?) {
        documentController?.zoomReset()
    }

    @objc func zoteroSetReaderSetting(_ sender: Any?) {
        guard let (kind, value) = MainMenu.readerSetting(from: sender) else { return }
        var settings = viewModel.state.settings
        switch kind {
        case .appearance:
            guard let appearance = ReaderSettings.Appearance(rawValue: value) else { return }
            settings.appearance = appearance

        case .pageFitting:
            guard let fitting = HtmlEpubSettings.PdfPageFitting(rawValue: value) else { return }
            settings.pdfPageFitting = fitting

        case .pageMode:
            guard let mode = HtmlEpubSettings.PdfPageMode(rawValue: value) else { return }
            settings.pdfPageMode = mode

        case .pageSpreads:
            settings.pdfFirstPageSingle = value == 0

        case .scrollDirection:
            guard let direction = HtmlEpubSettings.PdfScrollDirection(rawValue: value) else { return }
            settings.pdfScrollDirection = direction

        case .pageTransition:
            guard let transition = HtmlEpubSettings.EpubPageTransition(rawValue: value) else { return }
            settings.epubPageTransition = transition
        }
        set(settings: settings)
    }

    override func toggleSidebar(_ sender: Any?) {
        toggleSidebar(animated: true)
    }

    @objc func zoteroToggleAnnotationToolbar(_ sender: Any?) {
        setAnnotationToolbar(hidden: toolbarState.visible)
    }

    @objc func zoteroToggleReadingMode(_ sender: Any?) {
        if let readingModeHandler {
            readingModeHandler.toggle()
        } else {
            showPdfReadingMode()
        }
    }

    @objc func zoteroToggleReadAloud(_ sender: Any?) {
        readAloudHandler?.toggleReadAloud()
    }

    // Go

    @objc func zoteroGoBack(_ sender: Any?) {
        documentController?.navigateBack()
    }

    @objc func zoteroGoForward(_ sender: Any?) {
        documentController?.navigateForward()
    }

    private func show(pageIndex: Int) {
        documentController?.show(location: ["pageIndex": pageIndex])
    }

    @objc func zoteroPreviousPage(_ sender: Any?) {
        guard let pageNavigation, pageNavigation.current > 0 else { return }
        show(pageIndex: pageNavigation.current - 1)
    }

    @objc func zoteroNextPage(_ sender: Any?) {
        guard let pageNavigation, pageNavigation.current + 1 < pageNavigation.count else { return }
        show(pageIndex: pageNavigation.current + 1)
    }

    @objc func zoteroFirstPage(_ sender: Any?) {
        show(pageIndex: 0)
    }

    @objc func zoteroLastPage(_ sender: Any?) {
        guard let pageNavigation else { return }
        show(pageIndex: pageNavigation.count - 1)
    }

    @objc func zoteroGoToPage(_ sender: Any?) {
        guard let pageNavigation else { return }
        let count = pageNavigation.count
        let controller = UIAlertController(title: L10n.Menu.Go.goToPage.replacingOccurrences(of: "…", with: ""), message: L10n.Menu.Go.goToPageMessage(count), preferredStyle: .alert)
        controller.addTextField { field in
            field.keyboardType = .numberPad
            field.placeholder = "\(pageNavigation.current + 1)"
        }
        controller.addAction(UIAlertAction(title: L10n.cancel, style: .cancel))
        let go = UIAlertAction(title: L10n.ok, style: .default) { [weak self, weak controller] _ in
            guard let text = controller?.textFields?.first?.text, let page = Int(text.trimmingCharacters(in: .whitespaces)) else { return }
            self?.show(pageIndex: min(max(page, 1), count) - 1)
        }
        controller.addAction(go)
        controller.preferredAction = go
        present(controller, animated: true)
    }
}
