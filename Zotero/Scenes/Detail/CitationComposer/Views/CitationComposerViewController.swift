//
//  CitationComposerViewController.swift
//  Zotero
//
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit
import WebKit

import CocoaLumberjackSwift
import RxSwift

/// Composes a citation of one or more sources, each with its own locator, prefix and suffix, like desktop's citation dialog. Copies it, or gives
/// it to the note editor. Opened from a reader it can also quote the document's annotations, each with its citation.
final class CitationComposerViewController: UIViewController {
    private enum Section: Hashable {
        case preview
        case source(String)
        case add
        case annotations
    }

    private enum Row: Hashable {
        case preview
        case empty
        case source(String)
        case locator(String)
        case prefix(String)
        case suffix(String)
        case omitAuthor(String)
        case moreOptions(String)
        case addSource
        case keepSorted
        case annotation(String)
    }

    static let preferredSize = CGSize(width: 540, height: 640)

    private let viewModel: ViewModel<CitationComposerActionHandler>
    private let disposeBag: DisposeBag

    private weak var collectionView: UICollectionView!
    private weak var sessionWebView: WKWebView!
    private weak var tabControl: UISegmentedControl?
    private var dataSource: UICollectionViewDiffableDataSource<Section, Row>!
    private var searchController: UISearchController?
    /// Opened on a citation already in a note, rather than to add a new one
    private lazy var isEditingCitation = viewModel.state.mode == .insert && !viewModel.state.sources.isEmpty
    private weak var searchResultsController: CitationSearchResultsViewController?
    private var heightMessageHandler: CitationComposerHeightHandler?
    private var didFinish = false

    weak var coordinatorDelegate: DetailCitationCoordinatorDelegate?
    /// Called with the citation when the note editor's composer inserts it.
    var inserted: ((CitationComposerState.Insertion) -> Void)?
    /// Called when the composer closes without inserting a citation.
    var cancelled: (() -> Void)?

    init(viewModel: ViewModel<CitationComposerActionHandler>) {
        self.viewModel = viewModel
        disposeBag = DisposeBag()
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        sessionWebView?.configuration.userContentController.removeScriptMessageHandler(forName: "heightHandler")
        viewModel.process(action: .cleanup)
    }

    // MARK: - View Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()

        view.backgroundColor = .systemGroupedBackground
        preferredContentSize = Self.preferredSize
        navigationController?.preferredContentSize = Self.preferredSize
        navigationController?.presentationController?.delegate = self

        setupNavigationBar()
        setupSearch()
        setupCollectionView()
        setupDataSource()
        setupSessionWebView()
        updateSnapshot(animated: false)

        viewModel.stateObservable
            .subscribe(onNext: { [weak self] state in
                self?.update(state: state)
            })
            .disposed(by: disposeBag)

        viewModel.process(action: .preload(webView: sessionWebView))

        func setupNavigationBar() {
            let cancel = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
                self?.finish(cancelled: true)
            })
            navigationItem.leftBarButtonItem = cancel
            updatePrimaryButton(state: viewModel.state)

            switch viewModel.state.mode {
            case .copy:
                title = L10n.Citation.Composer.title

            case .insert:
                title = isEditingCitation ? L10n.Citation.Composer.editTitle : L10n.Citation.Composer.insertTitle
            }

            guard viewModel.state.mode == .copy, viewModel.state.annotationsSource != nil else { return }
            let control = UISegmentedControl(items: [L10n.Citation.Composer.citationTab, L10n.Citation.Composer.annotationsTab])
            control.selectedSegmentIndex = 0
            control.addAction(UIAction { [weak self, weak control] _ in
                guard let control else { return }
                self?.viewModel.process(action: .setTab(control.selectedSegmentIndex == 0 ? .citation : .annotations))
            }, for: .valueChanged)
            navigationItem.titleView = control
            tabControl = control
        }

        func setupSearch() {
            let resultsController = CitationSearchResultsViewController()
            resultsController.selected = { [weak self] key in
                guard let self else { return }
                viewModel.process(action: .addSource(key: key))
                searchController?.searchBar.text = nil
                searchController?.isActive = false
            }
            let searchController = UISearchController(searchResultsController: resultsController)
            searchController.searchResultsUpdater = self
            searchController.obscuresBackgroundDuringPresentation = false
            searchController.hidesNavigationBarDuringPresentation = false
            searchController.showsSearchResultsController = true
            searchController.searchBar.placeholder = L10n.Citation.Composer.searchPlaceholder
            searchController.searchBar.autocorrectionType = .no
            navigationItem.searchController = searchController
            navigationItem.hidesSearchBarWhenScrolling = false
            navigationItem.preferredSearchBarPlacement = .stacked
            self.searchController = searchController
            searchResultsController = resultsController
        }

        func setupCollectionView() {
            let layout = UICollectionViewCompositionalLayout { [weak self] index, environment in
                let section = self?.dataSource?.sectionIdentifier(for: index) ?? .add
                var configuration = UICollectionLayoutListConfiguration(appearance: .insetGrouped)
                configuration.backgroundColor = .systemGroupedBackground
                switch section {
                case .preview:
                    configuration.headerMode = .supplementary

                case .annotations:
                    configuration.footerMode = .supplementary

                case .source:
                    configuration.trailingSwipeActionsConfigurationProvider = { [weak self] indexPath in
                        guard let self, case .source(let key) = dataSource.itemIdentifier(for: indexPath) else { return nil }
                        let remove = UIContextualAction(style: .destructive, title: L10n.Citation.Composer.remove) { [weak self] _, _, completion in
                            self?.viewModel.process(action: .removeSource(key: key))
                            completion(true)
                        }
                        return UISwipeActionsConfiguration(actions: [remove])
                    }

                case .add:
                    break
                }
                return NSCollectionLayoutSection.list(using: configuration, layoutEnvironment: environment)
            }
            let collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
            collectionView.translatesAutoresizingMaskIntoConstraints = false
            collectionView.backgroundColor = .systemGroupedBackground
            collectionView.keyboardDismissMode = .interactive
            collectionView.delegate = self
            view.addSubview(collectionView)
            self.collectionView = collectionView

            NSLayoutConstraint.activate([
                collectionView.topAnchor.constraint(equalTo: view.topAnchor),
                collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
            ])
        }

        func setupSessionWebView() {
            // citeproc-js runs in this web view, which also measures the preview's height. It's hidden behind the list.
            let webView = WKWebView()
            webView.translatesAutoresizingMaskIntoConstraints = false
            webView.isHidden = true
            view.insertSubview(webView, at: 0)
            sessionWebView = webView

            NSLayoutConstraint.activate([
                webView.topAnchor.constraint(equalTo: view.topAnchor),
                view.bottomAnchor.constraint(equalTo: webView.bottomAnchor),
                webView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 32),
                view.trailingAnchor.constraint(equalTo: webView.trailingAnchor, constant: 32)
            ])
        }
    }

    // MARK: - Data Source

    private func setupDataSource() {
        let previewRegistration = UICollectionView.CellRegistration<CitationPreviewCell, Row> { [weak self] cell, _, _ in
            guard let self else { return }
            let state = viewModel.state
            cell.contentConfiguration = CitationPreviewCell.ContentConfiguration(
                preview: CitationController.Format.html(wrapped: true).formatted(result: state.preview ?? ""),
                height: state.previewHeight
            )
        }

        let listRegistration = UICollectionView.CellRegistration<UICollectionViewListCell, Row> { [weak self] cell, _, row in
            self?.configure(listCell: cell, for: row)
        }

        let fieldRegistration = UICollectionView.CellRegistration<CitationComposerFieldCell, Row> { [weak self] cell, _, row in
            self?.configure(fieldCell: cell, for: row)
        }

        dataSource = UICollectionViewDiffableDataSource(collectionView: collectionView) { collectionView, indexPath, row in
            switch row {
            case .preview:
                return collectionView.dequeueConfiguredReusableCell(using: previewRegistration, for: indexPath, item: row)

            case .locator, .prefix, .suffix:
                return collectionView.dequeueConfiguredReusableCell(using: fieldRegistration, for: indexPath, item: row)

            case .empty, .source, .omitAuthor, .moreOptions, .addSource, .keepSorted, .annotation:
                return collectionView.dequeueConfiguredReusableCell(using: listRegistration, for: indexPath, item: row)
            }
        }

        let headerRegistration = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(elementKind: UICollectionView.elementKindSectionHeader) { cell, _, _ in
            var configuration = UIListContentConfiguration.groupedHeader()
            configuration.text = L10n.Citation.preview
            cell.contentConfiguration = configuration
        }
        let footerRegistration = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(elementKind: UICollectionView.elementKindSectionFooter) { cell, _, _ in
            var configuration = UIListContentConfiguration.groupedFooter()
            configuration.text = L10n.Citation.Composer.annotationsFooter
            cell.contentConfiguration = configuration
        }
        dataSource.supplementaryViewProvider = { collectionView, kind, indexPath in
            if kind == UICollectionView.elementKindSectionHeader {
                return collectionView.dequeueConfiguredReusableSupplementary(using: headerRegistration, for: indexPath)
            }
            return collectionView.dequeueConfiguredReusableSupplementary(using: footerRegistration, for: indexPath)
        }
    }

    private func configure(listCell cell: UICollectionViewListCell, for row: Row) {
        let state = viewModel.state
        var configuration = UIListContentConfiguration.cell()
        cell.accessories = []

        switch row {
        case .empty:
            configuration.text = state.tab == .annotations ? L10n.Citation.Composer.noAnnotations : L10n.Citation.Composer.noSources
            configuration.textProperties.color = .secondaryLabel

        case .source(let key):
            guard let source = state.sources.first(where: { $0.key == key }) else { break }
            configuration = .subtitleCell()
            configuration.text = source.title
            configuration.textProperties.font = .preferredFont(forTextStyle: .headline)
            configuration.textProperties.numberOfLines = 2
            configuration.secondaryText = source.subtitle
            configuration.secondaryTextProperties.color = .secondaryLabel

        case .omitAuthor(let key):
            configuration.text = L10n.Citation.omitAuthor
            let toggle = UISwitch()
            toggle.isOn = state.sources.first(where: { $0.key == key })?.item.omitAuthor ?? false
            toggle.addAction(UIAction { [weak self, weak toggle] _ in
                self?.viewModel.process(action: .setOmitAuthor(key: key, omitAuthor: toggle?.isOn ?? false))
            }, for: .valueChanged)
            cell.accessories = [.customView(configuration: .init(customView: toggle, placement: .trailing()))]

        case .moreOptions:
            configuration.text = L10n.Citation.Composer.moreOptions
            configuration.textProperties.color = .tintColor

        case .addSource:
            configuration.text = L10n.Citation.Composer.addSource
            configuration.textProperties.color = .tintColor
            configuration.image = UIImage(systemName: "plus.circle.fill")

        case .keepSorted:
            configuration.text = L10n.Citation.Composer.keepSorted
            let toggle = UISwitch()
            toggle.isOn = state.keepSorted
            toggle.addAction(UIAction { [weak self, weak toggle] _ in
                self?.viewModel.process(action: .setKeepSorted(toggle?.isOn ?? true))
            }, for: .valueChanged)
            cell.accessories = [.customView(configuration: .init(customView: toggle, placement: .trailing()))]

        case .annotation(let key):
            guard let annotation = state.annotations.first(where: { $0.key == key }) else { break }
            configuration = .subtitleCell()
            configuration.text = "“\(annotation.text)”"
            configuration.textProperties.numberOfLines = 4
            let details = [annotation.pageLabel.isEmpty ? nil : "\(L10n.Citation.Locator.page) \(annotation.pageLabel)", annotation.comment.isEmpty ? nil : annotation.comment]
            configuration.secondaryText = details.compactMap({ $0 }).joined(separator: " · ")
            configuration.secondaryTextProperties.color = .secondaryLabel
            configuration.secondaryTextProperties.numberOfLines = 2
            if !annotation.color.isEmpty {
                configuration.image = UIImage(systemName: "circle.fill")
                configuration.imageProperties.tintColor = UIColor(hex: annotation.color)
            }
            if state.selectedAnnotationKeys.contains(key) {
                cell.accessories = [.checkmark()]
            }

        case .preview, .locator, .prefix, .suffix:
            break
        }

        cell.contentConfiguration = configuration
    }

    private func configure(fieldCell cell: CitationComposerFieldCell, for row: Row) {
        let state = viewModel.state
        switch row {
        case .locator(let key):
            guard let item = state.sources.first(where: { $0.key == key })?.item else { return }
            let actions = CitationController.CitedItem.locatorLabels.map { label in
                UIAction(title: Self.localized(label: label), state: label == item.label ? .on : .off) { [weak self] _ in
                    self?.viewModel.process(action: .setLabel(key: key, label: label))
                }
            }
            cell.configure(
                text: item.locator,
                placeholder: L10n.Citation.locatorPlaceholder,
                menuTitle: Self.localized(label: item.label),
                menu: UIMenu(children: actions),
                textChanged: { [weak self] text in
                    self?.viewModel.process(action: .setLocator(key: key, locator: text))
                }
            )

        case .prefix(let key):
            cell.configure(text: state.sources.first(where: { $0.key == key })?.item.prefix ?? "", placeholder: L10n.Citation.Composer.prefix) { [weak self] text in
                self?.viewModel.process(action: .setPrefix(key: key, prefix: text))
            }

        case .suffix(let key):
            cell.configure(text: state.sources.first(where: { $0.key == key })?.item.suffix ?? "", placeholder: L10n.Citation.Composer.suffix) { [weak self] text in
                self?.viewModel.process(action: .setSuffix(key: key, suffix: text))
            }

        default:
            break
        }
    }

    private static func localized(label: String) -> String {
        return NSLocalizedString("citation.locator.\(label)", comment: "")
    }

    private func updateSnapshot(animated: Bool) {
        let state = viewModel.state
        var snapshot = NSDiffableDataSourceSnapshot<Section, Row>()

        switch state.tab {
        case .citation:
            snapshot.appendSections([.preview])
            snapshot.appendItems([state.sources.isEmpty ? .empty : .preview], toSection: .preview)
            for source in state.sources {
                let section = Section.source(source.key)
                snapshot.appendSections([section])
                var rows: [Row] = [.source(source.key), .locator(source.key)]
                if source.showsMoreOptions {
                    rows += [.prefix(source.key), .suffix(source.key), .omitAuthor(source.key)]
                } else {
                    rows.append(.moreOptions(source.key))
                }
                snapshot.appendItems(rows, toSection: section)
            }
            snapshot.appendSections([.add])
            snapshot.appendItems(state.sources.count > 1 ? [.addSource, .keepSorted] : [.addSource], toSection: .add)

        case .annotations:
            snapshot.appendSections([.annotations])
            snapshot.appendItems(state.annotations.isEmpty ? [.empty] : state.annotations.map({ .annotation($0.key) }), toSection: .annotations)
        }

        // Rows which stay are configured again, e.g. a locator label which changed. Text fields keep their focus.
        snapshot.reconfigureItems(snapshot.itemIdentifiers.filter({ dataSource.snapshot().indexOfItem($0) != nil }))
        dataSource.apply(snapshot, animatingDifferences: animated)
    }

    private func reconfigure(rows: [Row]) {
        var snapshot = dataSource.snapshot()
        let existing = rows.filter({ snapshot.indexOfItem($0) != nil })
        guard !existing.isEmpty else { return }
        snapshot.reconfigureItems(existing)
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateTopInset()
    }

    /// UIKit keeps the search bar's height in the list's safe area after the search bar is removed for the Annotations tab, which leaves a gap above the list.
    private func updateTopInset() {
        let extra = viewModel.state.tab == .citation ? 0 : max(0, collectionView.safeAreaInsets.top - view.safeAreaInsets.top)
        guard collectionView.contentInset.top != -extra else { return }
        collectionView.contentInset.top = -extra
    }

    // MARK: - State

    private func update(state: CitationComposerState) {
        if state.changes.contains(.webViewLoaded) {
            let handler = CitationComposerHeightHandler()
            handler.viewModel = viewModel
            heightMessageHandler = handler
            sessionWebView.configuration.userContentController.add(handler, name: "heightHandler")
        }

        if state.changes.contains(.tab) {
            searchController?.searchBar.isHidden = state.tab != .citation
            navigationItem.searchController = state.tab == .citation ? searchController : nil
            updateSnapshot(animated: false)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                updateTopInset()
                collectionView.setContentOffset(CGPoint(x: 0, y: -collectionView.adjustedContentInset.top), animated: false)
            }
        } else if state.changes.contains(.sources) || state.changes.contains(.annotations) {
            updateSnapshot(animated: true)
        }

        if state.changes.contains(.preview) || state.changes.contains(.height) {
            reconfigure(rows: [.preview])
        }

        if state.changes.contains(.searchResults) {
            searchResultsController?.isSearching = !state.searchText.isEmpty
            searchResultsController?.results = state.searchResults
        }

        updatePrimaryButton(state: state)

        if state.changes.contains(.copied) {
            let message = state.tab == .annotations ? L10n.Citation.annotationsCopied : L10n.Citation.citationCopied
            if let window = presentingViewController?.view.window ?? view.window {
                CopyConfirmationBanner.show(in: window, message: message)
            }
            finish(cancelled: false)
        }

        if state.changes.contains(.inserted), let insertion = state.insertion {
            inserted?(insertion)
            finish(cancelled: false)
        }

        if let error = state.error, let coordinatorDelegate {
            switch error {
            case .styleMissing:
                coordinatorDelegate.showMissingStyleError(using: nil)

            case .cantPreloadWebView:
                if let navigationController {
                    coordinatorDelegate.showCitationPreviewError(using: navigationController, errorMessage: L10n.Errors.citationPreview)
                }
            }
        }
    }

    private func updatePrimaryButton(state: CitationComposerState) {
        if state.isWorking {
            if navigationItem.rightBarButtonItem?.isActivityIndicator != true {
                navigationItem.rightBarButtonItem = .activityIndicator()
            }
            return
        }

        if navigationItem.rightBarButtonItem == nil || navigationItem.rightBarButtonItem?.isActivityIndicator == true {
            let title = state.mode == .copy ? L10n.copy : (isEditingCitation ? L10n.Citation.Composer.update : L10n.Citation.Composer.insert)
            navigationItem.rightBarButtonItem = UIBarButtonItem(title: title, style: .done, target: nil, action: nil)
            navigationItem.rightBarButtonItem?.primaryAction = UIAction(title: title) { [weak self] _ in
                guard let self else { return }
                viewModel.process(action: viewModel.state.mode == .insert ? .insert : .copy)
            }
        }

        switch state.tab {
        case .citation:
            navigationItem.rightBarButtonItem?.isEnabled = state.preview != nil && !state.sources.isEmpty

        case .annotations:
            navigationItem.rightBarButtonItem?.isEnabled = state.session != nil && !state.selectedAnnotationKeys.isEmpty
        }
    }

    private func finish(cancelled: Bool) {
        guard !didFinish else { return }
        didFinish = true
        if cancelled {
            self.cancelled?()
        }
        searchController?.isActive = false
        navigationController?.presentingViewController?.dismiss(animated: true)
    }
}

extension CitationComposerViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
        switch dataSource.itemIdentifier(for: indexPath) {
        case .moreOptions, .addSource, .annotation:
            return true

        default:
            return false
        }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        switch dataSource.itemIdentifier(for: indexPath) {
        case .moreOptions(let key):
            viewModel.process(action: .showMoreOptions(key: key))

        case .addSource:
            searchController?.isActive = true
            DispatchQueue.main.async { [weak self] in
                self?.searchController?.searchBar.becomeFirstResponder()
            }

        case .annotation(let key):
            viewModel.process(action: .toggleAnnotation(key: key))

        default:
            break
        }
    }

    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint) -> UIContextMenuConfiguration? {
        guard let indexPath = indexPaths.first, case .source(let key) = dataSource.itemIdentifier(for: indexPath) else { return nil }
        let state = viewModel.state
        return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
            var actions: [UIMenuElement] = []
            if !state.keepSorted, let index = state.sources.firstIndex(where: { $0.key == key }) {
                if index > 0 {
                    actions.append(UIAction(title: L10n.Citation.Composer.moveUp, image: UIImage(systemName: "arrow.up")) { [weak self] _ in
                        self?.viewModel.process(action: .moveSource(key: key, offset: -1))
                    })
                }
                if index < state.sources.count - 1 {
                    actions.append(UIAction(title: L10n.Citation.Composer.moveDown, image: UIImage(systemName: "arrow.down")) { [weak self] _ in
                        self?.viewModel.process(action: .moveSource(key: key, offset: 1))
                    })
                }
            }
            actions.append(UIAction(title: L10n.Citation.Composer.remove, image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                self?.viewModel.process(action: .removeSource(key: key))
            })
            return UIMenu(children: actions)
        })
    }
}

extension CitationComposerViewController: UISearchResultsUpdating {
    func updateSearchResults(for searchController: UISearchController) {
        let text = searchController.searchBar.text ?? ""
        guard text != viewModel.state.searchText else { return }
        viewModel.process(action: .search(text))
    }
}

extension CitationComposerViewController: UIAdaptivePresentationControllerDelegate {
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        guard !didFinish else { return }
        didFinish = true
        cancelled?()
    }
}

/// Receives the height of the rendered preview. A separate object, because the web view's content controller keeps its handlers.
private final class CitationComposerHeightHandler: NSObject, WKScriptMessageHandler {
    weak var viewModel: ViewModel<CitationComposerActionHandler>?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "heightHandler", let height = message.body as? CGFloat, let viewModel else { return }
        viewModel.process(action: .setPreviewHeight(height))
    }
}
