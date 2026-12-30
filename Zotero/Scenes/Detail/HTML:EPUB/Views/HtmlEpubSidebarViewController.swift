//
//  HtmlEpubSidebarViewController.swift
//  Zotero
//
//  Created by Michal Rentka on 10.02.2025.
//  Copyright © 2025 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

import RxSwift

protocol HtmlEpubSidebarDelegate: AnyObject {
    func tableOfContentsSelected(location: [String: Any])
    /// Rendered PDF page thumbnails, `nil` when there's no document view yet.
    var thumbnailRendered: Observable<(Int, UIImage)>? { get }
    func renderThumbnails(pageIndexes: [Int], maxHeight: CGFloat)
    /// Labels of the pages of a PDF, empty if the reader hasn't reported them.
    var pageLabels: [String] { get }
    /// Whether pages of the PDF can be rotated and deleted from their thumbnails.
    var canModifyPages: Bool { get }
    func modifyPages(_ modification: PdfPageModification)
}

class HtmlEpubSidebarViewController: UIViewController {
    enum Tab {
        case annotations
        case outline
        case thumbnails

        var title: String {
            switch self {
            case .annotations:
                return "Annotations"

            case .thumbnails:
                return "Thumbnails"

            case .outline:
                return "Outline"
            }
        }
    }

    /// Page thumbnails exist only for PDFs.
    private var sortedTabs: [Tab] {
        return viewModel.state.isPdfDocument ? [.thumbnails, .annotations, .outline] : [.annotations, .outline]
    }

    /// Whether the list of annotations is the tab shown. When it is, a selected annotation is edited in the list.
    var isShowingAnnotations: Bool {
        guard isViewLoaded, sortedTabs.indices.contains(picker.selectedSegmentIndex) else { return true }
        return sortedTabs[picker.selectedSegmentIndex] == .annotations
    }

    private unowned let viewModel: ViewModel<HtmlEpubReaderActionHandler>
    private let disposeBag: DisposeBag

    private weak var picker: UISegmentedControl!
    private weak var controllerContainer: UIView!
    private weak var currentController: UIViewController?
    private var controllerDisposeBag: DisposeBag?
    weak var parentDelegate: (HtmlEpubReaderContainerDelegate & ReaderAnnotationsDelegate & HtmlEpubSidebarDelegate)?
    weak var coordinatorDelegate: ReaderSidebarCoordinatorDelegate?

    required init?(coder: NSCoder) {
        fatalError()
    }

    init(viewModel: ViewModel<HtmlEpubReaderActionHandler>) {
        self.viewModel = viewModel
        self.disposeBag = DisposeBag()
        super.init(nibName: nil, bundle: nil)
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        view.isHidden = true
        view.backgroundColor = .systemGray6
        definesPresentationContext = true

        setupViews()
        // PDFs open on their page thumbnails, other documents on annotations.
        select(tab: sortedTabs.first ?? .annotations)
    }

    private func select(tab: Tab) {
        guard let index = sortedTabs.firstIndex(of: tab) else { return }
        picker.selectedSegmentIndex = index
        show(tab: tab)
    }

    private func show(tab: Tab) {
        view.endEditing(true)

        if tab != .annotations {
            // Showing a tab other than annotations, so setting sidebar editing to false, in case annotations were edited previously.
            viewModel.process(action: .setSidebarEditingEnabled(false))
        }

        if let controller = currentController {
            controllerDisposeBag = nil
            controller.willMove(toParent: nil)
            controller.view.removeFromSuperview()
            controller.removeFromParent()
            controller.didMove(toParent: nil)
        }

        let controller: UIViewController
        switch tab {
        case .annotations:
            controller = createAnnotationsController()

        case .outline:
            controller = createToCController()

        case .thumbnails:
            let thumbnailsController = HtmlEpubThumbnailsViewController(viewModel: viewModel)
            thumbnailsController.parentDelegate = parentDelegate
            controller = thumbnailsController
        }

        controller.view.translatesAutoresizingMaskIntoConstraints = false
        controller.view.setContentHuggingPriority(.defaultLow, for: .vertical)
        controller.willMove(toParent: self)
        addChild(controller)
        view.addSubview(controller.view)
        controller.didMove(toParent: self)
        currentController = controller

        NSLayoutConstraint.activate([
            controllerContainer.topAnchor.constraint(equalTo: controller.view.topAnchor),
            controllerContainer.bottomAnchor.constraint(equalTo: controller.view.bottomAnchor),
            controllerContainer.leadingAnchor.constraint(equalTo: controller.view.leadingAnchor),
            controllerContainer.trailingAnchor.constraint(equalTo: controller.view.trailingAnchor)
        ])

        func createAnnotationsController() -> HtmlEpubAnnotationsViewController {
            let initialState = viewModel.state
            let annotationsViewModel = ViewModel(
                initialState: HtmlEpubAnnotationsState(
                    userId: initialState.userId,
                    username: initialState.username,
                    // Ink annotations of a PDF can be merged, as in the PDF reader.
                    configuration: ReaderAnnotationsSidebarConfiguration(mergingEnabled: initialState.isPdfDocument),
                    source: initialState.annotationsSource,
                    library: initialState.library,
                    appearance: initialState.settings.appearance,
                    interfaceStyle: initialState.interfaceStyle,
                    selectedAnnotationKey: initialState.selectedAnnotationKey,
                    selectedAnnotationCommentActive: initialState.selectedAnnotationCommentActive,
                    sidebarEditingEnabled: initialState.sidebarEditingEnabled,
                    searchTerm: initialState.annotationSearchTerm,
                    filter: initialState.annotationFilter,
                    databaseAnnotations: initialState.databaseAnnotations
                ),
                handler: HtmlEpubAnnotationsActionHandler()
            )
            annotationsViewModel.process(action: .initializeSortedKeys)
            let disposeBag = DisposeBag()
            controllerDisposeBag = disposeBag

            viewModel
                .stateObservable
                .subscribe(onNext: { [weak annotationsViewModel] state in
                    guard let annotationsViewModel else { return }
                    if state.changes.contains(.annotations) {
                        let updatesSelection = state.changes.contains(.selection) && state.selectionFromDocument
                        annotationsViewModel.process(action: .setAnnotations(
                            changedAnnotationKeys: state.changedAnnotationKeys,
                            selectedAnnotationKey: updatesSelection ? state.selectedAnnotationKey : nil,
                            selectionFromDocument: updatesSelection,
                            databaseAnnotations: state.databaseAnnotations,
                            annotationPages: IndexSet()
                        ))
                    } else if state.changes.contains(.selection), state.selectionFromDocument {
                        annotationsViewModel.process(action: .setSelection(
                            selectedAnnotationKey: state.selectedAnnotationKey,
                            selectionFromDocument: state.selectionFromDocument
                        ))
                    }
                    if state.changes.contains(.library) {
                        annotationsViewModel.process(action: .setLibrary(state.library))
                    }
                    if state.changes.contains(.appearance) {
                        annotationsViewModel.process(action: .setAppearance(appearance: state.settings.appearance, interfaceStyle: state.interfaceStyle))
                    }
                })
                .disposed(by: disposeBag)

            annotationsViewModel
                .stateObservable
                .subscribe(onNext: { [weak self, weak viewModel] state in
                    guard let viewModel else { return }
                    if state.changes.contains(.activeComment) {
                        viewModel.process(action: .setCommentActive(state.selectedAnnotationCommentActive))
                    }
                    if state.changes.contains(.sidebarEditing) {
                        viewModel.process(action: .setSidebarEditingEnabled(state.sidebarEditingEnabled))
                    }
                    if state.changes.contains(.filter) {
                        viewModel.process(action: .filterAnnotations(searchTerm: state.searchTerm, filter: state.filter))
                    }
                    if state.changes.contains(.selection), state.selectionFromSidebar {
                        if let selectedAnnotationKey = state.selectedAnnotationKey {
                            viewModel.process(action: .selectAnnotationFromSidebar(key: selectedAnnotationKey))
                        } else {
                            viewModel.process(action: .deselectSelectedAnnotation)
                        }
                    }
                    guard let action = state.outgoingAction else { return }
                    switch action {
                    case .setTags(let key, let tags):
                        viewModel.process(action: .setTags(key: key, tags: tags))

                    case .updateAnnotationProperties(let key, let type, let color, let lineWidth, _, _, let highlightText, let highlightFont):
                        // Font size and page label are not supported by HTML/EPUB annotations.
                        viewModel.process(action: .updateAnnotationProperties(
                            key: key,
                            type: type,
                            color: color,
                            lineWidth: lineWidth,
                            highlightText: highlightText,
                            highlightFont: highlightFont
                        ))

                    case .removeAnnotation(let key):
                        viewModel.process(action: .removeAnnotation(key))

                    case .setComment(let key, let comment):
                        viewModel.process(action: .setComment(key: key, comment: comment))

                    case .removeAnnotations(let keys):
                        viewModel.process(action: .removeAnnotations(keys))

                    case .mergeAnnotations(let keys):
                        // Enabled only for PDFs. Only annotations the user can edit are merged.
                        let readerState = viewModel.state
                        let editable = keys.allSatisfy({
                            readerState.annotation(for: $0)?.editability(currentUserId: readerState.userId, library: readerState.library) == .editable
                        })
                        guard editable else { return }
                        self?.parentDelegate?.mergeAnnotations(keys: Array(keys))
                    }
                })
                .disposed(by: disposeBag)

            let annotationsController = HtmlEpubAnnotationsViewController(viewModel: annotationsViewModel)
            annotationsController.parentDelegate = parentDelegate
            annotationsController.coordinatorDelegate = coordinatorDelegate
            return annotationsController
        }

        func createToCController() -> TableOfContentsViewController<HtmlEpubOutline> {
            let outlines = viewModel.state.outlines.map(HtmlEpubOutline.init)
            let tocState = TableOfContentsState<HtmlEpubOutline>(outlines: outlines, currentOutlineId: viewModel.state.currentOutline?.id)
            let tocViewModel = ViewModel(initialState: tocState, handler: TableOfContentsActionHandler<HtmlEpubOutline>())

            let bag = DisposeBag()
            viewModel.stateObservable
                .observe(on: MainScheduler.instance)
                .subscribe(onNext: { [weak tocViewModel] state in
                    if state.changes.contains(.outline) {
                        tocViewModel?.process(action: .setOutlines(state.outlines.map(HtmlEpubOutline.init)))
                    }
                    if state.changes.contains(.currentOutline) {
                        tocViewModel?.process(action: .setCurrentOutline(state.currentOutline?.id))
                    }
                })
                .disposed(by: bag)
            controllerDisposeBag = bag

            return TableOfContentsViewController<HtmlEpubOutline>(viewModel: tocViewModel, selectionAction: { [weak self] outline in
                guard let self else { return }
                viewModel.process(action: .setCurrentOutline(id: outline.id))
                parentDelegate?.tableOfContentsSelected(location: outline.location)
            })
        }
    }

    private func setupViews() {
        let picker = UISegmentedControl(items: sortedTabs.map({ $0.title }))
        picker.translatesAutoresizingMaskIntoConstraints = false
        // Fits the longer titles in a narrow sidebar, like beside the document on iPhone in portrait, instead of truncating them.
        picker.apportionsSegmentWidthsByContent = true

        picker.rx.controlEvent(.valueChanged).subscribe(onNext: { [weak self] _ in
            guard let self else { return }
            show(tab: sortedTabs[picker.selectedSegmentIndex])
        })
        .disposed(by: disposeBag)
        view.addSubview(picker)
        self.picker = picker

        let container = UIView()
        container.clipsToBounds = true
        container.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(container)
        controllerContainer = container

        picker.setContentHuggingPriority(.defaultHigh, for: .vertical)
        container.setContentHuggingPriority(.defaultLow, for: .vertical)

        NSLayoutConstraint.activate([
            picker.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 20),
            container.topAnchor.constraint(equalTo: picker.bottomAnchor, constant: 4),
            picker.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 15),
            view.trailingAnchor.constraint(equalTo: picker.trailingAnchor, constant: 15),
            view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: container.trailingAnchor)
        ])
    }
}

/// Page thumbnails of a PDF displayed by the reader (PDF.js), which also renders them.
final class HtmlEpubThumbnailsViewController: UICollectionViewController {
    private unowned let viewModel: ViewModel<HtmlEpubReaderActionHandler>
    private let disposeBag: DisposeBag
    private let cache: NSCache<NSNumber, UIImage>

    private var dataSource: UICollectionViewDiffableDataSource<Int, Int>!
    private var requestedPages: Set<Int> = []
    private weak var activityIndicator: UIActivityIndicatorView!
    weak var parentDelegate: HtmlEpubSidebarDelegate?

    init(viewModel: ViewModel<HtmlEpubReaderActionHandler>) {
        self.viewModel = viewModel
        disposeBag = DisposeBag()
        cache = NSCache()

        let layout = UICollectionViewCompositionalLayout { _, environment in
            var configuration = UICollectionLayoutListConfiguration(appearance: .insetGrouped)
            configuration.showsSeparators = false
            let section = NSCollectionLayoutSection.list(using: configuration, layoutEnvironment: environment)
            section.contentInsets = PDFThumbnailsLayout.contentInsets
            return section
        }
        super.init(collectionViewLayout: layout)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        view.backgroundColor = .systemGray6
        collectionView.backgroundColor = .systemGray6

        let activityIndicator = UIActivityIndicatorView(style: .large)
        activityIndicator.translatesAutoresizingMaskIntoConstraints = false
        activityIndicator.hidesWhenStopped = true
        view.addSubview(activityIndicator)
        NSLayoutConstraint.activate([
            activityIndicator.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            activityIndicator.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor)
        ])
        self.activityIndicator = activityIndicator

        let registration = UICollectionView.CellRegistration<PDFThumbnailsCell, Int> { [weak self] cell, _, pageIndex in
            guard let self else { return }
            let image = cache.object(forKey: NSNumber(value: pageIndex))
            if image == nil && !requestedPages.contains(pageIndex) {
                requestedPages.insert(pageIndex)
                parentDelegate?.renderThumbnails(pageIndexes: [pageIndex], maxHeight: PDFThumbnailsLayout.cellImageHeight)
            }
            let labels = parentDelegate?.pageLabels ?? []
            let label = labels.indices.contains(pageIndex) ? labels[pageIndex] : "\(pageIndex + 1)"
            cell.contentConfiguration = PDFThumbnailsCell.ContentConfiguration(label: label, image: image)
        }
        dataSource = UICollectionViewDiffableDataSource(collectionView: collectionView, cellProvider: { collectionView, indexPath, pageIndex in
            return collectionView.dequeueConfiguredReusableCell(using: registration, for: indexPath, item: pageIndex)
        })
        collectionView.dataSource = dataSource

        parentDelegate?.thumbnailRendered?
            .observe(on: MainScheduler.instance)
            .subscribe(onNext: { [weak self] pageIndex, image in
                self?.set(image: image, pageIndex: pageIndex)
            })
            .disposed(by: disposeBag)

        viewModel.stateObservable
            .observe(on: MainScheduler.instance)
            .subscribe(onNext: { [weak self] state in
                guard let self else { return }
                if state.changes.contains(.pageModification) {
                    update(isModifyingPages: state.isModifyingPages)
                }
                if state.changes.contains(.pagesModified) {
                    // The document view reloads the document for this state too, thumbnails are rendered once it has
                    DispatchQueue.main.async { [weak self] in
                        self?.reloadThumbnails()
                    }
                }
                if state.changes.contains(.pages) {
                    update(pagesCount: state.pagesCount ?? 0, selectedPage: state.currentPage?.index, animated: true)
                }
            })
            .disposed(by: disposeBag)
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        update(pagesCount: viewModel.state.pagesCount ?? 0, selectedPage: viewModel.state.currentPage?.index, animated: false)
        update(isModifyingPages: viewModel.state.isModifyingPages)
    }

    private func update(isModifyingPages: Bool) {
        collectionView.isUserInteractionEnabled = !isModifyingPages
        collectionView.alpha = isModifyingPages ? 0.5 : 1
        if isModifyingPages {
            activityIndicator.startAnimating()
        } else {
            activityIndicator.stopAnimating()
        }
    }

    /// Drops thumbnails of pages which were rotated or deleted and renders them again.
    private func reloadThumbnails() {
        cache.removeAllObjects()
        requestedPages = []
        var snapshot = dataSource.snapshot()
        snapshot.reconfigureItems(snapshot.itemIdentifiers)
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    private func update(pagesCount: Int, selectedPage: Int?, animated: Bool) {
        if dataSource.snapshot().numberOfItems != pagesCount {
            var snapshot = NSDiffableDataSourceSnapshot<Int, Int>()
            snapshot.appendSections([0])
            snapshot.appendItems(Array(0..<pagesCount))
            dataSource.apply(snapshot, animatingDifferences: false)
        }
        guard let selectedPage, selectedPage < pagesCount else { return }
        let indexPath = IndexPath(item: selectedPage, section: 0)
        guard collectionView.indexPathsForSelectedItems?.first != indexPath else { return }
        // Selection applied in the same run loop as the snapshot only scrolls, it doesn't select the cell.
        DispatchQueue.main.async { [weak self] in
            self?.collectionView.selectItem(at: indexPath, animated: animated, scrollPosition: .centeredVertically)
        }
    }

    private func set(image: UIImage, pageIndex: Int) {
        cache.setObject(image, forKey: NSNumber(value: pageIndex))
        var snapshot = dataSource.snapshot()
        guard snapshot.itemIdentifiers.contains(pageIndex) else { return }
        snapshot.reconfigureItems([pageIndex])
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    override func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        parentDelegate?.tableOfContentsSelected(location: ["pageIndex": indexPath.item])
    }

    override func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint) -> UIContextMenuConfiguration? {
        guard indexPaths.count == 1, let pageIndex = indexPaths.first?.item, parentDelegate?.canModifyPages == true, !viewModel.state.isModifyingPages else { return nil }
        // At least one page has to remain
        let canDelete = (viewModel.state.pagesCount ?? 0) > 1
        return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
            let rotateLeft = UIAction(title: L10n.Pdf.Pages.rotateLeft, image: UIImage(systemName: "rotate.left")) { _ in
                self?.parentDelegate?.modifyPages(.rotate(pageIndexes: [pageIndex], degrees: 270))
            }
            let rotateRight = UIAction(title: L10n.Pdf.Pages.rotateRight, image: UIImage(systemName: "rotate.right")) { _ in
                self?.parentDelegate?.modifyPages(.rotate(pageIndexes: [pageIndex], degrees: 90))
            }
            var children: [UIMenuElement] = [UIMenu(options: .displayInline, children: [rotateLeft, rotateRight])]
            if canDelete {
                let delete = UIAction(title: L10n.delete, image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
                    self?.confirmDeletion(of: pageIndex)
                }
                children.append(UIMenu(options: .displayInline, children: [delete]))
            }
            return UIMenu(children: children)
        })
    }

    private func confirmDeletion(of pageIndex: Int) {
        let hasAnnotations = viewModel.state.databaseAnnotations?.contains(where: { HtmlEpubDatabaseAnnotation(item: $0)?.pageIndex == pageIndex }) ?? false
        let message = hasAnnotations ? L10n.Pdf.Pages.deleteMessageWithAnnotations : L10n.Pdf.Pages.deleteMessage
        let controller = UIAlertController(title: L10n.Pdf.Pages.deleteTitle, message: message, preferredStyle: .alert)
        controller.addAction(UIAlertAction(title: L10n.cancel, style: .cancel))
        controller.addAction(UIAlertAction(title: L10n.delete, style: .destructive) { [weak self] _ in
            self?.parentDelegate?.modifyPages(.delete(pageIndexes: [pageIndex]))
        })
        present(controller, animated: true)
    }
}
