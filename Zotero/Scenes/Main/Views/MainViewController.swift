//
//  MainViewController.swift
//  Zotero
//
//  Created by Michal Rentka on 11/02/2019.
//  Copyright © 2019 Corporation for Digital Scholarship. All rights reserved.
//

import MobileCoreServices
import UIKit
import SafariServices
import SwiftUI

import CocoaLumberjackSwift
import RxSwift

protocol MainCoordinatorDelegate: AnyObject {
    var sharedTagFilterViewModel: ViewModel<TagFilterActionHandler>? { get }
    
    func showItems(for collection: Collection, in libraryId: LibraryIdentifier)
}

protocol MainCoordinatorSyncToolbarDelegate: AnyObject {
    func showItems(with keys: [String], in libraryId: LibraryIdentifier, collectionType: CollectionIdentifier.CustomType)
    func showLogin()
}

final class MainViewController: UISplitViewController {
    // Constants
    private let controllers: Controllers
    private let disposeBag: DisposeBag
    // Variables
    private var syncToolbarController: SyncToolbarController?
    private(set) var masterCoordinator: MasterCoordinator?
    private var detailCoordinator: DetailCoordinator? {
        didSet {
            guard let detailCoordinator else { return }
            set(userActivity: .mainActivity().set(title: detailCoordinator.displayTitle))
            if let detailCoordinatorGetter,
               detailCoordinatorGetter.libraryId == nil || detailCoordinatorGetter.libraryId == detailCoordinator.libraryId,
               detailCoordinatorGetter.collectionId == nil || detailCoordinatorGetter.collectionId == detailCoordinator.collection.identifier {
                DispatchQueue.main.async {
                    detailCoordinatorGetter.completion(detailCoordinator)
                }
                self.detailCoordinatorGetter = nil
            }
        }
    }
    private var detailCoordinatorGetter: (libraryId: LibraryIdentifier?, collectionId: CollectionIdentifier?, completion: (DetailCoordinator) -> Void)?
    /// The item info beside the items, in the split view's inspector column (iOS 26). Nil before iOS 26, where the item info is pushed over the items.
    private var inspectorNavigationController: UINavigationController?
    /// Set while the app shows or hides the item pane itself, as opposed to the system or the person.
    private var isChangingItemPane = false
    /// The width from which the collections, the items and the item info fit side by side. In narrower windows the collections slide over the items.
    private static let tiledColumnsMinimumWidth: CGFloat = 1060
    /// The narrowest the items get beside the item pane. In narrower windows the pane is shown over the items, and only when the person asks.
    private static let minimumItemsColumnWidth: CGFloat = 360
    /// The width the window is changing to, while it changes.
    private var transitionWidth: CGFloat?
    private lazy var tagFilterViewModel: ViewModel<TagFilterActionHandler>? = {
        guard let dbStorage = controllers.userControllers?.dbStorage else { return nil }
        let state = TagFilterState(selectedTags: [], showAutomatic: Defaults.shared.tagPickerShowAutomaticTags, displayAll: Defaults.shared.tagPickerDisplayAllTags)
        let handler = TagFilterActionHandler(dbStorage: dbStorage)
        return ViewModel(initialState: state, handler: handler)
    }()

    // MARK: - Lifecycle

    init(controllers: Controllers) {
        self.controllers = controllers
        disposeBag = DisposeBag()
        if #available(iOS 26.0.0, *) {
            // Column-style, so that the collections get the floating Liquid Glass sidebar and the system's button to show and hide it.
            super.init(style: .doubleColumn)
            // Where the collections, the items and the item info fit side by side, the items move aside for the collections.
            // In narrower windows the collections slide over the items (see `updateSplitBehavior(forWidth:)`).
            preferredSplitBehavior = .tile
            primaryBackgroundStyle = .sidebar
        } else {
            super.init(nibName: nil, bundle: nil)
        }
        setupControllers()
        preferredDisplayMode = .oneBesideSecondary
        if #available(iOS 26.0, *) {
            let inspectorNavigationController = UINavigationController(rootViewController: ItemInspectorPlaceholderViewController())
            setViewController(inspectorNavigationController, for: .inspector)
            self.inspectorNavigationController = inspectorNavigationController
        }

        func setupControllers() {
            let masterController = MasterContainerViewController()
            let masterCoordinator = MasterCoordinator(navigationController: masterController, mainCoordinatorDelegate: self, controllers: controllers)
            masterController.coordinatorDelegate = masterCoordinator
            masterCoordinator.start(animated: false)
            if style == .unspecified {
                // In iOS 26 setting the viewControllers here (or in viewDidLoad for that matter), doesn't set the view controller's children initially.
                viewControllers = [masterController]
            } else {
                setViewController(masterController, for: .primary)
            }
            self.masterCoordinator = masterCoordinator
        }
    }

    required init?(coder aDecoder: NSCoder) {
        fatalError()
    }

    deinit {
        DDLogInfo("MainViewController: deinitialized")
    }

    /// The collections' navigation controller.
    var primaryController: UIViewController? {
        return style == .unspecified ? viewControllers.first : viewController(for: .primary)
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        delegate = self
        if #available(iOS 27.1, *) {
            registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (self: MainViewController, _: UITraitCollection) in
                self.setNeedsUpdateOfVerticalBarConfiguration()
            }
        }
        minimumPrimaryColumnWidth = 320
        if #available(iOS 26.0, *) {
            // Three columns: the items get what the collections and the item info leave.
            preferredPrimaryColumnWidthFraction = 1 / 4
            maximumPrimaryColumnWidth = 400
            preferredInspectorColumnWidthFraction = 0.28
            minimumInspectorColumnWidth = 320
            maximumInspectorColumnWidth = 440
            minimumSecondaryColumnWidth = Self.minimumItemsColumnWidth
            updateSplitBehavior(forWidth: view.bounds.width)
        } else {
            preferredPrimaryColumnWidthFraction = 1 / 3
            maximumPrimaryColumnWidth = .infinity
        }

        DDLogInfo("MainViewController: viewDidLoad")
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)

        if syncToolbarController == nil,
           let userControllers = controllers.userControllers,
           let masterController = primaryController {
            syncToolbarController = SyncToolbarController(
                parent: masterController,
                progressObservable: userControllers.syncScheduler.syncController.progressObservable,
                apiKeyForbiddenObservable: userControllers.isApiKeyForbidden.asObservable(),
                dbStorage: userControllers.dbStorage
            )
            syncToolbarController?.coordinatorDelegate = self
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if #available(iOS 26.0, *), showsItemDetailInInspector, inspectorFitsBesideItems, !isShowing(.inspector) {
            setInspectorShown(true)
        }
        guard let detailCoordinator else { return }
        set(userActivity: .mainActivity().set(title: detailCoordinator.displayTitle))
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        // Expanding re-adds the inspector as a column, which raises an exception while it's still presented as a sheet.
        dismissInspectorSheet()
        transitionWidth = size.width
        // The columns the split view shows or hides as it collapses or expands aren't the person's choice, e.g. the inspector it hides
        // before it's collapsed.
        changingItemPane {
            super.viewWillTransition(to: size, with: coordinator)
        }
        if #available(iOS 26.0, *) {
            updateSplitBehavior(forWidth: size.width)
            // As the window changes size, e.g. an unfolded iPhone Duo turning from portrait to landscape, the split view can show the inspector
            // again after it hid it for lack of room, even where the person hid the pane.
            coordinator.animate(alongsideTransition: nil) { [weak self] _ in
                guard let self else { return }
                transitionWidth = nil
                guard hasItemPane, Defaults.shared.itemPaneHidden, isShowing(.inspector) else { return }
                setInspectorShown(false)
            }
        } else {
            coordinator.animate(alongsideTransition: nil) { [weak self] _ in
                self?.transitionWidth = nil
            }
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if #available(iOS 26.0, *) {
            updateSplitBehavior(forWidth: view.bounds.width)
        }
    }

    /// Tiles the three columns where they fit, and otherwise lets the collections slide over the items and the item info, like the system's apps.
    @available(iOS 26.0, *)
    private func updateSplitBehavior(forWidth width: CGFloat) {
        guard width > 0 else { return }
        let behavior: UISplitViewController.SplitBehavior = width >= Self.tiledColumnsMinimumWidth ? .tile : .displace
        guard preferredSplitBehavior != behavior else { return }
        preferredSplitBehavior = behavior
        preferredDisplayMode = behavior == .tile ? .oneBesideSecondary : .secondaryOnly
    }

    // MARK: - Item info

    /// Whether there's room for the item pane beside the items, shown or hidden.
    var hasItemPane: Bool {
        return inspectorNavigationController != nil && !isCollapsed
    }

    /// Whether the person hid the item pane, where there's room for it.
    var isItemPaneHidden: Bool {
        return hasItemPane && Defaults.shared.itemPaneHidden
    }

    /// Whether the item info is shown beside the items, rather than pushed over them.
    var showsItemDetailInInspector: Bool {
        return hasItemPane && !Defaults.shared.itemPaneHidden
    }

    /// Hides the item pane where it's showing, and otherwise shows it. Where it doesn't fit beside the items, e.g. an unfolded iPhone Duo in
    /// portrait, the system hides it without the person hiding it, and it's then shown over the items.
    func toggleItemPane() {
        guard #available(iOS 26.0, *), hasItemPane else { return }
        setItemPaneHidden(isShowing(.inspector))
    }

    /// Whether the item pane fits beside the items. Where it doesn't, e.g. an unfolded iPhone Duo in portrait, the system shows it over the
    /// items, so it's shown only when the person asks for it.
    @available(iOS 26.0, *)
    private var inspectorFitsBesideItems: Bool {
        return (transitionWidth ?? view.bounds.width) >= minimumSecondaryColumnWidth + minimumInspectorColumnWidth
    }

    /// Whether the item pane is shown over the items rather than beside them, where it doesn't fit beside them.
    private var isInspectorOverItems: Bool {
        guard let inspectorView = inspectorNavigationController?.view, inspectorView.window != nil,
              let secondaryView = viewController(for: .secondary)?.view, secondaryView.window != nil else { return false }
        let inspectorFrame = inspectorView.convert(inspectorView.bounds, to: view)
        let secondaryFrame = secondaryView.convert(secondaryView.bounds, to: view)
        return secondaryFrame.intersection(inspectorFrame).width > 1
    }

    /// Shows or hides the item pane, and remembers it.
    func setItemPaneHidden(_ hidden: Bool) {
        guard #available(iOS 26.0, *), hasItemPane else { return }
        Defaults.shared.itemPaneHidden = hidden
        if !hidden {
            // The pane shows the item selected while it was hidden.
            detailCoordinator?.itemPaneWillShow()
        }
        if hidden || !isShowing(.inspector) {
            setInspectorShown(!hidden)
        }
        detailCoordinator?.itemDetailPlacementDidChange()
    }

    /// The item info beside the items.
    var inspectedItemDetailController: ItemDetailViewController? {
        return inspectorNavigationController?.viewControllers.first as? ItemDetailViewController
    }

    /// Shows the item info beside the items.
    func showInInspector(_ controller: UIViewController) {
        guard let inspectorNavigationController else { return }
        inspectorNavigationController.setViewControllers([controller], animated: false)
        if #available(iOS 26.0, *), showsItemDetailInInspector, !isShowing(.inspector) {
            setInspectorShown(true)
        }
    }

    /// Shows or hides the inspector, which isn't the person showing or hiding the item pane. Showing or hiding the inspector can show or hide
    /// the sidebar too. The sidebar stays as it was.
    @available(iOS 26.0, *)
    private func setInspectorShown(_ shown: Bool) {
        let sidebarWasShown = isShowing(.primary)
        changingItemPane {
            if shown {
                show(.inspector)
            } else {
                hide(.inspector)
            }
            guard !isCollapsed, isShowing(.primary) != sidebarWasShown else { return }
            if sidebarWasShown {
                show(.primary)
            } else {
                hide(.primary)
            }
        }
    }

    /// Shows that no item is selected beside the items.
    func clearInspector() {
        guard let inspectorNavigationController, #available(iOS 26.0, *) else { return }
        guard !(inspectorNavigationController.viewControllers.first is ItemInspectorPlaceholderViewController) else { return }
        inspectorNavigationController.setViewControllers([ItemInspectorPlaceholderViewController()], animated: false)
    }

    /// Where the system offers a vertical bar at the side (iPhone Duo), it's used on the narrow outer screen, where it leaves more rows for the
    /// items. On the wide inner screen the bar items and the status bar stay at the top, so that the two columns look the same in every
    /// orientation.
    @available(iOS 27.1, *)
    override var preferredVerticalBarBehavior: UIVerticalBarBehavior {
        return traitCollection.horizontalSizeClass == .compact ? .automatic : .disabled
    }

    /// The split view decides for all its columns, so that the bars don't move as the user navigates.
    @available(iOS 27.1, *)
    override var childForPreferredVerticalBarBehavior: UIViewController? {
        return nil
    }

    func getDetailCoordinator(for libraryId: LibraryIdentifier?, and collectionId: CollectionIdentifier?, completion: @escaping (DetailCoordinator) -> Void) {
        if let detailCoordinator, libraryId == nil || libraryId == detailCoordinator.libraryId, collectionId == nil || collectionId == detailCoordinator.collection.identifier {
            completion(detailCoordinator)
            return
        }
        detailCoordinatorGetter = (libraryId, collectionId, completion)
    }

    private func showItems(for collection: Collection, in libraryId: LibraryIdentifier, searchItemKeys: [String]?) {
        let navigationController = UINavigationController()
        let tagFilterController = (primaryController as? MasterContainerViewController)?.bottomController as? ItemsTagFilterDelegate

        let newDetailCoordinator = DetailCoordinator(
            libraryId: libraryId,
            collection: collection,
            searchItemKeys: searchItemKeys,
            navigationController: navigationController,
            mainCoordinatorDelegate: self,
            itemsTagFilterDelegate: tagFilterController,
            controllers: controllers
        )
        newDetailCoordinator.start(animated: false)
        if let detailCoordinator, presentedViewController != nil {
            // Detail coordinator is about to change while there is a presented view controller.
            // This can happen if e.g. a URL opens an item, and while it is being presented, the collection changes underneath.
            // Existing children are moved to the new instance, so they are properly retained by the new parent coordinator.
            detailCoordinator.childCoordinators.forEach {
                $0.parentCoordinator = newDetailCoordinator
                newDetailCoordinator.childCoordinators.append($0)
            }
            detailCoordinator.childCoordinators = []
        }
        detailCoordinator = newDetailCoordinator
        // The item info belongs to the previous list.
        clearInspector()

        showDetailViewController(navigationController, sender: nil)
    }
}

extension MainViewController: UISplitViewControllerDelegate {
    // The column-style split view (iOS 26) collapses and expands without `collapseSecondaryViewController(_:for:)` and
    // `separateSecondaryViewController(for:)`, which hide and show the sidebar's tag filter

    func splitViewController(_ svc: UISplitViewController, topColumnForCollapsingToProposedTopColumn proposedTopColumn: UISplitViewController.Column) -> UISplitViewController.Column {
        // Collapsed, a showing inspector would be presented as a sheet over everything. The item info is pushed instead.
        hideInspectorIfShowing()
        return proposedTopColumn
    }

    func splitViewController(_ svc: UISplitViewController, willShow column: UISplitViewController.Column) {
        guard #available(iOS 26.0, *), column == .inspector, !isChangingItemPane else { return }
        if isCollapsedOrCollapsing {
            // The system can show the inspector while collapsed, e.g. after the split view collapsed under a full screen reader and the
            // reader closes. It would be a sheet over the items, and expanding while it's presented raises an exception. Once the
            // system's transition is done, it's hidden again.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isCollapsed else { return }
                self.hideInspectorIfShowing()
                self.dismissInspectorSheet()
            }
            return
        }
        guard Defaults.shared.itemPaneHidden else { return }
        // Shown by the system, e.g. from its own command: the pane isn't hidden anymore.
        Defaults.shared.itemPaneHidden = false
        detailCoordinator?.itemPaneWillShow()
        DispatchQueue.main.async { [weak self] in
            self?.detailCoordinator?.itemDetailPlacementDidChange()
        }
    }

    func splitViewController(_ svc: UISplitViewController, willHide column: UISplitViewController.Column) {
        guard #available(iOS 26.0, *), column == .inspector, !isChangingItemPane, !isCollapsedOrCollapsing, !Defaults.shared.itemPaneHidden else { return }
        // Shown over the items where it doesn't fit beside them, it's dismissed like a popover, e.g. with a tap on the items. The pane
        // stays as the person left it, for when there's room beside the items again.
        guard !isInspectorOverItems else { return }
        // Hidden by the system or the person, not because the split view collapses.
        Defaults.shared.itemPaneHidden = true
        DispatchQueue.main.async { [weak self] in
            self?.detailCoordinator?.itemDetailPlacementDidChange()
        }
    }

    func splitViewControllerDidCollapse(_ svc: UISplitViewController) {
        hideInspectorIfShowing()
        (primaryController as? MasterContainerViewController)?.updateBottomSheetForSplitView()
        detailCoordinator?.itemDetailPlacementDidChange()
    }

    func splitViewControllerDidExpand(_ svc: UISplitViewController) {
        if #available(iOS 26.0, *), hasItemPane {
            // The split view restores the inspector as it was before it collapsed, which isn't always as the person left the pane.
            if !Defaults.shared.itemPaneHidden, inspectorFitsBesideItems, !isShowing(.inspector) {
                setInspectorShown(true)
            } else if Defaults.shared.itemPaneHidden, isShowing(.inspector) {
                setInspectorShown(false)
            }
        }
        (primaryController as? MasterContainerViewController)?.updateBottomSheetForSplitView()
        detailCoordinator?.itemDetailPlacementDidChange()
    }

    private func hideInspectorIfShowing() {
        guard #available(iOS 26.0, *), inspectorNavigationController != nil, isShowing(.inspector) else { return }
        changingItemPane { hide(.inspector) }
    }

    /// Whether the split view is collapsed, or collapsing: it hides the inspector before it's collapsed, e.g. as it lays out again under a
    /// full screen reader.
    private var isCollapsedOrCollapsing: Bool {
        return isCollapsed || traitCollection.horizontalSizeClass == .compact
    }

    /// Columns shown or hidden in `change` aren't the person's choice of showing or hiding the item pane.
    private func changingItemPane(_ change: () -> Void) {
        let wasChangingItemPane = isChangingItemPane
        isChangingItemPane = true
        change()
        isChangingItemPane = wasChangingItemPane
    }

    /// Removes the inspector where the collapsed split view presents it as a sheet.
    private func dismissInspectorSheet() {
        guard let inspectorNavigationController, isCollapsed, inspectorNavigationController.presentingViewController != nil,
              !inspectorNavigationController.isBeingDismissed else { return }
        hideInspectorIfShowing()
        guard inspectorNavigationController.presentingViewController != nil, !inspectorNavigationController.isBeingDismissed else { return }
        inspectorNavigationController.presentingViewController?.dismiss(animated: false)
    }
}

extension MainViewController: MainCoordinatorDelegate {
    var sharedTagFilterViewModel: ViewModel<TagFilterActionHandler>? { tagFilterViewModel }

    func showItems(for collection: Collection, in libraryId: LibraryIdentifier) {
        if !isCollapsed && detailCoordinator?.libraryId == libraryId && detailCoordinator?.collection.identifier == collection.identifier {
            if (detailCoordinator?.navigationController?.viewControllers.count ?? 1) > 1 {
                // Extraneous controllers are visible, pop to root to show items for given collection
                detailCoordinator?.navigationController?.popToRootViewController(animated: true)
            }
            return
        }
        showItems(for: collection, in: libraryId, searchItemKeys: nil)
    }
}

extension MainViewController: MainCoordinatorSyncToolbarDelegate {
    func showItems(with keys: [String], in libraryId: LibraryIdentifier, collectionType: CollectionIdentifier.CustomType) {
        masterCoordinator?.showCollections(for: libraryId, preselectedCollection: .custom(collectionType), animated: true)
        showItems(for: Collection(custom: collectionType), in: libraryId, searchItemKeys: keys)
    }

    func showLogin() {
        // Current API key is invalid, remove it so that login requests aren't rejected. New key is set after successful login.
        controllers.apiClient.set(authToken: nil)
        let handler = LoginActionHandler(apiClient: controllers.apiClient, sessionController: controllers.sessionController)
        let viewModel = ViewModel(initialState: LoginState(), handler: handler)
        let controller = OnboardingViewController(size: view.frame.size, htmlConverter: controllers.htmlAttributedStringConverter, loginViewModel: viewModel, isDismissable: true)
        controller.coordinatorDelegate = self
        controller.modalPresentationStyle = .fullScreen
        present(controller, animated: true)
    }
}

extension MainViewController: AppOnboardingCoordinatorDelegate {
    func showAbout() {
        let controller = SFSafariViewController(url: URL(string: "https://www.zotero.org/?app=1")!)
        (presentedViewController ?? self).present(controller, animated: true)
    }

    func presentAlert(_ controller: UIAlertController) {
        (presentedViewController ?? self).present(controller, animated: true)
    }
}

// MARK: - Menu bar

extension MainViewController: MainMenuActions {
    private var frontController: UIViewController {
        var controller: UIViewController = self
        while let presented = controller.presentedViewController, !presented.isBeingDismissed {
            controller = presented
        }
        return controller
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        switch action {
        case #selector(zoteroShowSettings(_:)):
            // Settings are open already.
            return !(frontController is ContainerViewController)

        case #selector(zoteroSync(_:)), #selector(zoteroShowLibrary(_:)):
            return controllers.userControllers != nil

        case #selector(zoteroCancelDebugLogging(_:)):
            return controllers.debugLogging.isEnabled

        case #selector(toggleSidebar(_:)):
            // Not behind a presented screen, e.g. the reader, which has its own sidebar.
            return !isCollapsed && presentedViewController == nil

        default:
            if #available(iOS 26.0, *), action == #selector(toggleInspector(_:)) {
                return hasItemPane && presentedViewController == nil
            }
            return super.canPerformAction(action, withSender: sender)
        }
    }

    override func validate(_ command: UICommand) {
        super.validate(command)
        switch command.action {
        case #selector(zoteroToggleDebugLogging(_:)):
            command.title = controllers.debugLogging.isEnabled ? L10n.Settings.stopLogging : L10n.Settings.startLogging

        case #selector(zoteroShowLibrary(_:)):
            command.state = MainMenu.libraryIdentifier(from: command) == masterCoordinator?.visibleLibraryId ? .on : .off

        case #selector(toggleSidebar(_:)):
            command.title = displayMode == .secondaryOnly ? L10n.Menu.View.showSidebar : L10n.Menu.View.hideSidebar

        default:
            if #available(iOS 26.0, *), command.action == #selector(toggleInspector(_:)) {
                command.title = hasItemPane && isShowing(.inspector) ? L10n.Menu.View.hideItemPane : L10n.Menu.View.showItemPane
            }
        }
    }

    /// Shows or hides the item pane beside the items.
    @available(iOS 26.0, *)
    override func toggleInspector(_ sender: Any?) {
        toggleItemPane()
    }

    @objc func zoteroShowSettings(_ sender: Any?) {
        masterCoordinator?.showSettings()
    }

    /// Shows or hides the collections. A classic split view controller doesn't do it itself.
    override func toggleSidebar(_ sender: Any?) {
        if style != .unspecified {
            // Like the system's sidebar button, so that the two don't fight over `preferredDisplayMode`.
            if displayMode == .secondaryOnly {
                show(.primary)
            } else {
                hide(.primary)
            }
            return
        }
        let mode: UISplitViewController.DisplayMode = displayMode == .secondaryOnly ? .oneBesideSecondary : .secondaryOnly
        UIView.animate(withDuration: 0.25) {
            self.preferredDisplayMode = mode
        }
    }

    @objc func zoteroShowAbout(_ sender: Any?) {
        frontController.present(SFSafariViewController(url: URL(string: "https://www.zotero.org/?app=1")!), animated: true)
    }

    @objc func zoteroSync(_ sender: Any?) {
        controllers.userControllers?.syncScheduler.request(sync: .ignoreIndividualDelays, libraries: .all)
    }

    @objc func zoteroToggleDebugLogging(_ sender: Any?) {
        if controllers.debugLogging.isEnabled {
            controllers.debugLogging.stop()
        } else {
            controllers.debugLogging.start(type: .immediate)
        }
    }

    @objc func zoteroCancelDebugLogging(_ sender: Any?) {
        controllers.debugLogging.cancel()
    }

    @objc func zoteroShowLibrary(_ sender: Any?) {
        guard let libraryId = MainMenu.libraryIdentifier(from: sender) else { return }
        if presentedViewController != nil {
            dismiss(animated: true)
        }
        masterCoordinator?.showCollections(for: libraryId, preselectedCollection: .custom(.all), animated: true)
    }
}

/// What the item info column shows while no item is selected.
@available(iOS 26.0, *)
final class ItemInspectorPlaceholderViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        var configuration = UIContentUnavailableConfiguration.empty()
        configuration.text = L10n.Items.noItemSelected
        configuration.textProperties.color = .secondaryLabel
        contentUnavailableConfiguration = configuration
    }
}
