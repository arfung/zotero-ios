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
            // The items move aside for the collections in every orientation, as before, instead of being covered by them.
            preferredSplitBehavior = .tile
            primaryBackgroundStyle = .sidebar
        } else {
            super.init(nibName: nil, bundle: nil)
        }
        setupControllers()
        preferredDisplayMode = .oneBesideSecondary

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
        preferredPrimaryColumnWidthFraction = 1 / 3
        maximumPrimaryColumnWidth = .infinity
        minimumPrimaryColumnWidth = 320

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
        guard let detailCoordinator else { return }
        set(userActivity: .mainActivity().set(title: detailCoordinator.displayTitle))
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

        showDetailViewController(navigationController, sender: nil)
    }
}

extension MainViewController: UISplitViewControllerDelegate {
    // The column-style split view (iOS 26) collapses and expands without `collapseSecondaryViewController(_:for:)` and
    // `separateSecondaryViewController(for:)`, which hide and show the sidebar's tag filter

    func splitViewControllerDidCollapse(_ svc: UISplitViewController) {
        (primaryController as? MasterContainerViewController)?.updateBottomSheetForSplitView()
    }

    func splitViewControllerDidExpand(_ svc: UISplitViewController) {
        (primaryController as? MasterContainerViewController)?.updateBottomSheetForSplitView()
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
            break
        }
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
