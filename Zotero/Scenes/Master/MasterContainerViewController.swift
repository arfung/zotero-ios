//
//  MasterContainerViewController.swift
//  Zotero
//
//  Created by Michal Rentka on 08.03.2023.
//  Copyright © 2023 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

import CocoaLumberjackSwift
import RxSwift

protocol DraggableViewController: UIViewController {
    func enablePanning()
    func disablePanning()
}

protocol BottomSheetObserver: UIViewController {
    func bottomSheetUpdated(hidden: Bool, containerHeight: CGFloat, topOffset: CGFloat)
}

extension BottomSheetObserver {
    func bottomSheetUpdated(hidden: Bool, containerHeight: CGFloat, topOffset: CGFloat) {
        let bottomInset: CGFloat = hidden ? .zero : (containerHeight - topOffset)
        additionalSafeAreaInsets = UIEdgeInsets(top: 0, left: 0, bottom: bottomInset, right: 0)
    }
}

final class MasterContainerViewController: UINavigationController {
    enum BottomPosition {
        case mostlyVisible
        case `default`
        case hidden
        case custom(CGFloat)

        func topOffset(availableHeight: CGFloat) -> CGFloat {
            switch self {
            case .mostlyVisible:
                return 202

            case .default:
                return availableHeight * 0.6

            case .hidden:
                return availableHeight - MasterContainerViewController.bottomControllerHandleHeight

            case .custom(let offset):
                return availableHeight - offset < MasterContainerViewController.minVisibleBottomHeight ? MasterContainerViewController.minVisibleBottomHeight : offset
            }
        }
    }

    private static let dragHandleTopOffset: CGFloat = 11
    private static let bottomControllerHandleHeight: CGFloat = 27
    private static let bottomContainerTappableHeight: CGFloat = 35
    private static let bottomContainerDraggableHeight: CGFloat = 55
    private static let minVisibleBottomHeight: CGFloat = 200
    private let disposeBag: DisposeBag

    lazy var bottomController: DraggableViewController? = {
        return coordinatorDelegate?.createBottomController()
    }()
    private weak var bottomContainer: UIView?
    private weak var bottomYConstraint: NSLayoutConstraint?
    private var visibleArea: UILayoutGuide?
    private weak var visibleAreaBottomConstraint: NSLayoutConstraint?
    // Current position of bottom container
    private var bottomPosition: BottomPosition
    // Previous position of bottom container. Used to return to previous position when drag handle is tapped.
    private var previousBottomPosition: BottomPosition?
    // Used to calculate position and velocity when dragging
    private var initialBottomMinY: CGFloat?
    private var lastAvailableHeight: CGFloat?

    weak var coordinatorDelegate: MasterContainerCoordinatorDelegate?

    init() {
        self.bottomPosition = .default
        self.disposeBag = DisposeBag()
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        delegate = self
        setupView()
        if #available(iOS 17.0, *) {
            registerForTraitChanges([UITraitHorizontalSizeClass.self, UITraitVerticalSizeClass.self]) { (self: MasterContainerViewController, _: UITraitCollection) in
                self.updateBottomSheetForSizeClasses()
            }
        }
        setBottomSheet(hidden: true)

        func setupView() {
            guard let bottomController else { return }

            let visibleArea = UILayoutGuide()
            view.addLayoutGuide(visibleArea)

            // In the sidebar the system background is translucent, so the list would show through the handle.
            let opaqueBackground = UIColor { UIColor.systemBackground.resolvedColor(with: $0).withAlphaComponent(1) }

            let bottomContainer = UIView()
            bottomContainer.translatesAutoresizingMaskIntoConstraints = false
            bottomContainer.layer.masksToBounds = true
            bottomContainer.backgroundColor = opaqueBackground
            view.addSubview(bottomContainer)

            let handleBackground = UIView()
            handleBackground.translatesAutoresizingMaskIntoConstraints = false
            handleBackground.backgroundColor = opaqueBackground
            bottomContainer.addSubview(handleBackground)

            let dragIcon = UIImageView(image: Asset.Images.dragHandle.image.withRenderingMode(.alwaysTemplate))
            dragIcon.translatesAutoresizingMaskIntoConstraints = false
            dragIcon.tintColor = .gray.withAlphaComponent(0.6)
            bottomContainer.addSubview(dragIcon)

            let separator = UIView()
            separator.translatesAutoresizingMaskIntoConstraints = false
            separator.backgroundColor = .opaqueSeparator
            bottomContainer.addSubview(separator)

            bottomController.view.translatesAutoresizingMaskIntoConstraints = false
            // Since the instance keeps a strong reference to the bottomController, its view is simply added as a subview.
            // Adding bottomController as a child view controller, would mess up the navigation stack.
            bottomContainer.addSubview(bottomController.view)

            let bottomControllerHeight = bottomController.view.heightAnchor.constraint(greaterThanOrEqualToConstant: 100)
            bottomControllerHeight.priority = .required
            let bottomControllerBottom = bottomController.view.bottomAnchor.constraint(equalTo: bottomContainer.bottomAnchor)
            bottomControllerBottom.priority = UILayoutPriority(999)
            let bottomYConstraint = bottomContainer.topAnchor.constraint(equalTo: view.topAnchor)

            // bottom container contains from top to bottom:
            // --- handle background (drag icon) - bottom controller view
            //  \- separator
            let visibleAreaBottomConstraint = visibleArea.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor)
            NSLayoutConstraint.activate([
                visibleArea.topAnchor.constraint(equalTo: view.topAnchor),
                visibleArea.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                visibleArea.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                visibleAreaBottomConstraint,
                bottomYConstraint,
                view.leadingAnchor.constraint(equalTo: bottomContainer.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: bottomContainer.trailingAnchor),
                bottomContainer.bottomAnchor.constraint(equalTo: visibleArea.bottomAnchor),
                // handle background
                handleBackground.topAnchor.constraint(equalTo: bottomContainer.topAnchor),
                handleBackground.leadingAnchor.constraint(equalTo: bottomContainer.leadingAnchor),
                handleBackground.trailingAnchor.constraint(equalTo: bottomContainer.trailingAnchor),
                handleBackground.heightAnchor.constraint(equalToConstant: Self.bottomControllerHandleHeight),
                // drag icon
                dragIcon.centerXAnchor.constraint(equalTo: bottomContainer.centerXAnchor),
                dragIcon.topAnchor.constraint(equalTo: bottomContainer.topAnchor, constant: Self.dragHandleTopOffset),
                // separator
                view.pixelConstraint(separator.heightAnchor),
                separator.topAnchor.constraint(equalTo: bottomContainer.topAnchor),
                separator.leadingAnchor.constraint(equalTo: bottomContainer.leadingAnchor),
                separator.trailingAnchor.constraint(equalTo: bottomContainer.trailingAnchor),
                // bottom controller view
                bottomController.view.topAnchor.constraint(equalTo: bottomContainer.topAnchor, constant: Self.bottomControllerHandleHeight),
                bottomController.view.leadingAnchor.constraint(equalTo: bottomContainer.leadingAnchor),
                bottomController.view.trailingAnchor.constraint(equalTo: bottomContainer.trailingAnchor),
                bottomControllerHeight,
                bottomControllerBottom
            ])

            self.bottomContainer = bottomContainer
            self.bottomYConstraint = bottomYConstraint
            self.visibleArea = visibleArea
            self.visibleAreaBottomConstraint = visibleAreaBottomConstraint

            let bottomPanRecognizer = UIPanGestureRecognizer()
            bottomPanRecognizer.delegate = self
            bottomPanRecognizer.rx.event
                .subscribe(with: self, onNext: { _, recognizer in
                    toolbarDidPan(recognizer: recognizer)
                })
                .disposed(by: disposeBag)

            let tapRecognizer = UITapGestureRecognizer()
            tapRecognizer.delegate = self
            tapRecognizer.require(toFail: bottomPanRecognizer)
            tapRecognizer.rx.event
                .subscribe(with: self, onNext: { _, _ in
                    toggleBottomPosition()
                })
                .disposed(by: disposeBag)

            bottomContainer.addGestureRecognizer(bottomPanRecognizer)
            bottomContainer.addGestureRecognizer(tapRecognizer)

            func toolbarDidPan(recognizer: UIPanGestureRecognizer) {
                switch recognizer.state {
                case .began:
                    initialBottomMinY = bottomContainer.frame.minY
                    bottomController.disablePanning()

                case .changed:
                    guard let initialBottomMinY else { return }

                    let translation = recognizer.translation(in: self.view)
                    let availableHeight = currentAvailableHeight()
                    var minY = initialBottomMinY + translation.y
                    let mostlyVisibleTopOffset = BottomPosition.mostlyVisible.topOffset(availableHeight: availableHeight)
                    let hiddenTopOffset = BottomPosition.hidden.topOffset(availableHeight: availableHeight)
                    if minY < mostlyVisibleTopOffset {
                        minY = mostlyVisibleTopOffset
                    } else if minY > hiddenTopOffset {
                        minY = hiddenTopOffset
                    }

                    bottomYConstraint.constant = minY
                    view.layoutIfNeeded()

                case .ended, .failed:
                    let availableHeight = currentAvailableHeight()
                    let dragVelocity = recognizer.velocity(in: view)
                    let newPosition = position(fromYPos: bottomYConstraint.constant, containerHeight: availableHeight, velocity: dragVelocity)
                    let velocity = velocity(from: dragVelocity, currentYPos: bottomYConstraint.constant, position: newPosition, availableHeight: availableHeight)

                    set(bottomPosition: newPosition, containerHeight: view.frame.height, availableHeight: availableHeight)

                    switch newPosition {
                    case .custom:
                        view.layoutIfNeeded()

                    case .mostlyVisible, .default, .hidden:
                        UIView.animate(withDuration: 0.5, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: velocity, options: [.curveEaseOut], animations: {
                            self.view.layoutIfNeeded()
                        })
                    }

                    initialBottomMinY = nil
                    bottomController.enablePanning()

                case .cancelled, .possible:
                    break

                @unknown default:
                    break
                }

                /// Return new position for given center and velocity of handle. If velocity > 1500, it's considered a swipe and the handle
                /// is moved in swipe direction. Otherwise the handle stays in place.
                func position(fromYPos yPos: CGFloat, containerHeight: CGFloat, velocity: CGPoint) -> BottomPosition {
                    if abs(velocity.y) > 1000 {
                        // Swipe in direction of velocity
                        if yPos > BottomPosition.default.topOffset(availableHeight: containerHeight) {
                            return velocity.y > 0 ? .hidden : .default
                        } else {
                            return velocity.y > 0 ? .default : .mostlyVisible
                        }
                    }

                    if yPos > (containerHeight - Self.minVisibleBottomHeight) {
                        return velocity.y > 0 ? .hidden : .default
                    }

                    return .custom(yPos)
                }

                func velocity(from dragVelocity: CGPoint, currentYPos: CGFloat, position: BottomPosition, availableHeight: CGFloat) -> CGFloat {
                    return abs(dragVelocity.y / (position.topOffset(availableHeight: availableHeight) - currentYPos))
                }
            }

            func toggleBottomPosition() {
                switch bottomPosition {
                case .hidden:
                    set(bottomPosition: previousBottomPosition ?? .default)
                    previousBottomPosition = nil

                default:
                    previousBottomPosition = bottomPosition

                    if let controller = bottomController as? TagFilterViewController, controller.searchBar.isFirstResponder {
                        // If tag picker search bar is first responder and tag picker was toggled to hide, we should deselect the search bar
                        bottomPosition = .hidden
                        // Resigning the search bar updates the keyboard layout guide and the sheet is repositioned during layout.
                        controller.searchBar.resignFirstResponder()
                        return
                    }

                    set(bottomPosition: .hidden)
                }

                UIView.animate(withDuration: 0.25, delay: 0, options: .curveEaseOut, animations: {
                    self.view.layoutIfNeeded()
                })
            }
        }
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        visibleAreaBottomConstraint?.constant = view.safeAreaInsets.bottom
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        keepBottomContainerAboveToolbar()
        let availableHeight = currentAvailableHeight()
        guard lastAvailableHeight != availableHeight else { return }
        lastAvailableHeight = availableHeight
        updateBottomPosition()
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)

        updateBottomPosition()
        if let splitViewController {
            var hideBottomSheet = splitViewController.isCollapsed
            switch splitViewController.traitCollection.horizontalSizeClass {
            case .unspecified:
                break

            case .compact:
                hideBottomSheet = true

            case .regular:
                hideBottomSheet = !splitViewController.traitCollection.showsTagFilterInSidebar

            @unknown default:
                break
            }
            setBottomSheet(hidden: hideBottomSheet)
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        // From iOS 17 the trait change registration in `viewDidLoad()` handles this.
        if #available(iOS 17.0, *) { return }
        updateBottomSheetForSizeClasses()
    }

    /// A window can change between a layout which shows the tag filter in the sidebar and one which doesn't without the split view collapsing
    /// (e.g. when a phone is rotated).
    private func updateBottomSheetForSizeClasses() {
        guard let splitViewController, !splitViewController.isCollapsed else { return }
        let hidden = !splitViewController.traitCollection.showsTagFilterInSidebar
        guard hidden != isBottomSheetHidden else { return }
        setBottomSheet(hidden: hidden)
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)

        coordinator.animate { _ in
            self.view.layoutIfNeeded()
        } completion: { _ in
            self.updateBottomPosition()
        }
    }

    /// The tag filter at the bottom of the sidebar would cover the items of a collapsed split view, where it's shown with the item filters instead.
    func updateBottomSheetForSplitView() {
        guard let splitViewController else { return }
        let hidden = splitViewController.isCollapsed || !splitViewController.traitCollection.showsTagFilterInSidebar
        guard hidden != isBottomSheetHidden else { return }
        setBottomSheet(hidden: hidden)
    }

    override func collapseSecondaryViewController(_ secondaryViewController: UIViewController, for splitViewController: UISplitViewController) {
        setBottomSheet(hidden: true)
        super.collapseSecondaryViewController(secondaryViewController, for: splitViewController)
    }

    override func separateSecondaryViewController(for splitViewController: UISplitViewController) -> UIViewController? {
        setBottomSheet(hidden: !splitViewController.traitCollection.showsTagFilterInSidebar)
        guard topViewController?.isKind(of: UINavigationController.self) == true else {
            // When separating from an initially collapsed split view controller, the detail view controller is not yet set.
            coordinatorDelegate?.showDefaultCollection()
            return nil
        }
        return super.separateSecondaryViewController(for: splitViewController)
    }

    /// The navigation controller's own toolbar can be added to the view after the bottom container. Even when hidden, it lies over the bottom edge
    /// and takes touches meant for the handle of a collapsed bottom sheet, so the container is kept above it. The sync toolbar, which is also added
    /// to this view, stays above the container: it's only shown to report sync progress and errors, and is hidden from touches otherwise.
    private func keepBottomContainerAboveToolbar() {
        guard let bottomContainer,
              let toolbar,
              let containerIndex = view.subviews.firstIndex(of: bottomContainer),
              let toolbarIndex = view.subviews.firstIndex(of: toolbar),
              toolbarIndex > containerIndex
        else { return }
        view.insertSubview(bottomContainer, aboveSubview: toolbar)
    }

    // MARK: - Bottom Panning
    var isBottomSheetHidden: Bool {
        bottomContainer?.isHidden ?? true
    }

    private func setBottomSheet(hidden: Bool) {
        bottomContainer?.isHidden = hidden
        updateBottomPosition()
    }

    private func set(bottomPosition: BottomPosition, containerHeight: CGFloat, availableHeight: CGFloat) {
        let topOffset = bottomPosition.topOffset(availableHeight: availableHeight)
        bottomYConstraint?.constant = topOffset
        self.bottomPosition = bottomPosition
        for viewController in viewControllers {
            (viewController as? BottomSheetObserver)?.bottomSheetUpdated(hidden: isBottomSheetHidden, containerHeight: containerHeight, topOffset: topOffset)
        }
    }

    private func set(bottomPosition: BottomPosition) {
        set(bottomPosition: bottomPosition, containerHeight: view.frame.height, availableHeight: currentAvailableHeight())
    }

    private func updateBottomPosition() {
        set(bottomPosition: bottomPosition)
    }

    private func currentAvailableHeight() -> CGFloat {
        let layoutFrameHeight = visibleArea?.layoutFrame.height ?? 0
        return layoutFrameHeight > 0 ? layoutFrameHeight : view.frame.height
    }
}

extension MasterContainerViewController: UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let bottomContainer else { return false }

        let location = gestureRecognizer.location(in: bottomContainer)

        if gestureRecognizer is UITapGestureRecognizer {
            return location.y <= Self.bottomContainerTappableHeight
        }

        if gestureRecognizer is UIPanGestureRecognizer {
            return location.y <= Self.bottomContainerDraggableHeight
        }

        return false
    }

//    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
//        guard let panRecognizer = gestureRecognizer as? UIPanGestureRecognizer, let collectionView = otherGestureRecognizer.view as? UICollectionView else { return true }
//
//        let translation = panRecognizer.translation(in: self.view)
//
//        if collectionView.contentSize.height <= collectionView.frame.height {
//            return true
//        }
//        if translation.y > 0 {
//            return collectionView.contentOffset.y == 0
//        }
//        return false
//    }
}

extension MasterContainerViewController: UINavigationControllerDelegate {
    func navigationController(_ navigationController: UINavigationController, didShow viewController: UIViewController, animated: Bool) {
        updateBottomPosition()
    }
}

extension UITraitCollection {
    /// Whether the tag filter is shown at the bottom of the sidebar, next to the items, instead of in the popup with item filters. That's so
    /// in a window which is roomy in both directions, like on an iPad with a regular width or an unfolded iPhone Duo. Phones can have a regular
    /// width in landscape too, but they are too low for it.
    var showsTagFilterInSidebar: Bool {
        return horizontalSizeClass == .regular && verticalSizeClass == .regular
    }

    /// Whether the items' filter, sort and search buttons are in the bottom toolbar: in a narrow window, or one too low for the tag filter in
    /// the sidebar, like a phone in landscape. Otherwise they're in the navigation bar.
    var showsItemsControlsInToolbar: Bool {
        return horizontalSizeClass == .compact || !showsTagFilterInSidebar
    }
}
