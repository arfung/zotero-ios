//
//  ItemsFilterViewController.swift
//  Zotero
//
//  Created by Michal Rentka on 16.04.2021.
//  Copyright © 2021 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

import RxSwift

class ItemsFilterViewController: UIViewController {
    private weak var container: UIView!
    private weak var containerTop: NSLayoutConstraint!
    private weak var separator: UIView!

    private static let downloadsHeight: CGFloat = 44
    private static let width: CGFloat = 320
    /// Height of the tag filter when the filters are shown in a popover, which happens on a phone with a regular width (iPhone Duo).
    private static let tagFilterPopoverHeight: CGFloat = 480
    private let tagFilterController: TagFilterViewController
    private let disposeBag: DisposeBag

    weak var coordinatorDelegate: ItemsFilterCoordinatorDelegate?
    private var downloadsFilterEnabled: Bool
    weak var delegate: FiltersDelegate?

    init(downloadsFilterEnabled: Bool, tagFilterController: TagFilterViewController) {
        self.downloadsFilterEnabled = downloadsFilterEnabled
        self.tagFilterController = tagFilterController
        disposeBag = DisposeBag()
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        view.backgroundColor = .systemBackground
        if #available(iOS 17.0, *) {
            registerForTraitChanges([UITraitHorizontalSizeClass.self, UITraitVerticalSizeClass.self]) { (self: ItemsFilterViewController, _: UITraitCollection) in
                DispatchQueue.main.async { [weak self] in
                    self?.dismissIfSidebarShowsTagFilter()
                }
            }
        }
        setupNavigationBar()
        setupViews()
        showHideTagFilter()

        parent?.presentationController?.delegate = self

        func setupNavigationBar() {
            navigationItem.title = L10n.Items.Filters.title
            // Short items leave room for the title in a narrow sheet (e.g. the folded iPhone Duo)
            let done = UIBarButtonItem(barButtonSystemItem: .done, target: nil, action: nil)
            done.rx.tap
                .subscribe(onNext: { [weak self] _ in
                    self?.navigationController?.presentingViewController?.dismiss(animated: true)
                })
                .disposed(by: disposeBag)
            navigationItem.rightBarButtonItem = done

            if delegate?.supportsAdvancedSearch == true {
                let advancedSearch = UIBarButtonItem(
                    title: L10n.Items.Filters.advancedSearch,
                    image: UIImage(systemName: "text.magnifyingglass"),
                    primaryAction: UIAction { [weak self] _ in
                        let delegate = self?.delegate
                        self?.navigationController?.presentingViewController?.dismiss(animated: true) {
                            delegate?.advancedSearchRequested()
                        }
                    }
                )
                advancedSearch.accessibilityLabel = L10n.Items.Filters.advancedSearch
                navigationItem.leftBarButtonItem = advancedSearch
            }
        }

        func setupViews() {
            let downloadsTitleLabel = UILabel()
            downloadsTitleLabel.font = .preferredFont(forTextStyle: .body)
            downloadsTitleLabel.text = L10n.Items.Filters.downloads
            downloadsTitleLabel.translatesAutoresizingMaskIntoConstraints = false

            let downloadsSwitch = UISwitch()
            downloadsSwitch.isOn = downloadsFilterEnabled
            downloadsSwitch.addAction(UIAction(handler: { [weak self] action in
                self?.delegate?.downloadsFilterDidChange(enabled: (action.sender as? UISwitch)?.isOn == true)
            }), for: .valueChanged)
            downloadsSwitch.translatesAutoresizingMaskIntoConstraints = false

            let container = UIView()
            container.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(downloadsTitleLabel)
            container.addSubview(downloadsSwitch)
            view.addSubview(container)
            self.container = container

            let separator = UIView()
            separator.backgroundColor = .opaqueSeparator
            separator.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(separator)
            self.separator = separator

            tagFilterController.willMove(toParent: self)
            view.addSubview(tagFilterController.view)
            addChild(tagFilterController)
            tagFilterController.didMove(toParent: self)

            containerTop = container.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 15)
            NSLayoutConstraint.activate([
                containerTop,
                container.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
                container.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
                container.heightAnchor.constraint(equalToConstant: Self.downloadsHeight),
                downloadsTitleLabel.topAnchor.constraint(equalTo: container.topAnchor),
                downloadsTitleLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                downloadsTitleLabel.bottomAnchor.constraint(equalTo: container.bottomAnchor),
                downloadsSwitch.leadingAnchor.constraint(equalTo: downloadsTitleLabel.trailingAnchor, constant: 12),
                container.trailingAnchor.constraint(equalTo: downloadsSwitch.trailingAnchor, constant: 16),
                downloadsSwitch.centerYAnchor.constraint(equalTo: container.centerYAnchor),
                separator.topAnchor.constraint(equalTo: container.bottomAnchor, constant: 4),
                separator.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                separator.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                view.pixelConstraint(separator.heightAnchor),
                tagFilterController.view.topAnchor.constraint(equalTo: container.bottomAnchor, constant: 15),
                tagFilterController.view.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
                tagFilterController.view.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
                // The tags scroll under the home indicator, the collection view insets them by the safe area
                tagFilterController.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
            ])
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)

        updatePreferredContentSize()
        if !tagFilterController.view.isHidden {
            delegate?.tagOptionsDidChange()
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        dismissIfSidebarShowsTagFilter()
    }

    // MARK: - Actions

    /// The layout can change while this is being presented (e.g. an iPhone Duo is unfolded), when a dismissal by the presenter is ignored.
    private func dismissIfSidebarShowsTagFilter(retries: Int = 5) {
        guard traitCollection.userInterfaceIdiom == .phone,
              let main = (presentingViewController ?? view.window?.rootViewController) as? MainViewController,
              !main.isCollapsed && main.traitCollection.showsTagFilterInSidebar
        else { return }
        let container: UIViewController = navigationController ?? self
        if !container.isBeingPresented && !container.isBeingDismissed && container.transitionCoordinator == nil {
            container.dismiss(animated: true)
        }
        guard retries > 0 else { return }
        // A dismissal during a transition is ignored, so check again
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.view.window != nil else { return }
            self.dismissIfSidebarShowsTagFilter(retries: retries - 1)
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        // From iOS 17 the trait change registration in `viewDidLoad()` handles this.
        if #available(iOS 17.0, *) { return }
        DispatchQueue.main.async { [weak self] in
            self?.dismissIfSidebarShowsTagFilter()
        }
    }

    private func showHideTagFilter() {
        let wasHidden = tagFilterController.view.isHidden
        // The tag filter is shown here unless the sidebar shows it
        let sidebarShowsTagFilter = (presentingViewController as? MainViewController)
            .flatMap({ !$0.isCollapsed && $0.traitCollection.showsTagFilterInSidebar }) ?? (traitCollection.userInterfaceIdiom == .pad)
        if !sidebarShowsTagFilter {
            tagFilterController.view.isHidden = false
            separator.isHidden = false
            containerTop.constant = 4
        } else {
            tagFilterController.view.isHidden = true
            separator.isHidden = true
            containerTop.constant = 15
        }
        updatePreferredContentSize()
        if wasHidden && !tagFilterController.view.isHidden {
            delegate?.tagOptionsDidChange()
        }
    }

    private func updatePreferredContentSize() {
        // A popover is only as tall as this, so the tag filter needs its own room or it's cut off
        let tagFilterHeight = tagFilterController.view.isHidden ? 0 : Self.tagFilterPopoverHeight
        let size = CGSize(width: Self.width, height: Self.downloadsHeight + tagFilterHeight)
        guard preferredContentSize != size else { return }
        preferredContentSize = size
    }
}

extension ItemsFilterViewController: UIAdaptivePresentationControllerDelegate {
    func presentationController(
        _ presentationController: UIPresentationController,
        willPresentWithAdaptiveStyle style: UIModalPresentationStyle,
        transitionCoordinator: UIViewControllerTransitionCoordinator?
    ) {
        dismissIfSidebarShowsTagFilter()
        if let transitionCoordinator {
            transitionCoordinator.animate { _ in
                self.showHideTagFilter()
            }
        } else {
            UIView.animate(withDuration: 0.1) {
                self.showHideTagFilter()
            }
        }
    }
}
