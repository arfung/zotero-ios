//
//  ParentWithSidebarController.swift
//  Zotero
//
//  Created by Michal Rentka on 11.07.2024.
//  Copyright © 2024 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

import RxSwift

protocol ParentWithSidebarDocumentController: UIViewController {
    func disableAnnotationTools()
}

protocol ParentWithSidebarController: UIViewController {
    associatedtype DocumentController: ParentWithSidebarDocumentController
    associatedtype SidebarController: UIViewController

    var toolbarButton: UIBarButtonItem { get }
    /// Fixed leading navigation bar buttons (never overflow), in visual left-to-right order.
    var navigationBarLeadingItems: [UIBarButtonItem] { get set }
    /// Fixed trailing navigation bar buttons (never overflow), in visual left-to-right order. Laid out inboard of
    /// (to the left of) the overflow group.
    var navigationBarTrailingFixedItems: [UIBarButtonItem] { get set }
    /// Trailing navigation bar buttons that may collapse into the system "•••" overflow menu when the bar runs out
    /// of room, in visual left-to-right order. Laid out at the trailing edge. Only menu-representable items (image/
    /// title + action or menu) belong here — custom-view buttons can't be shown in a menu.
    var navigationBarOverflowItems: [UIBarButtonItem] { get set }
    var documentController: DocumentController? { get }
    var documentControllerLeft: NSLayoutConstraint? { get }
    var sidebarController: SidebarController? { get }
    var sidebarControllerLeft: NSLayoutConstraint? { get }
    var annotationToolbarController: AnnotationToolbarViewController? { get }
    var annotationToolbarHandler: AnnotationToolbarHandler? { get }
    var toolbarState: AnnotationToolbarHandler.State { get }
    var isSidebarVisible: Bool { get }
    /// Width of the sidebar, also how far the document moves aside for it where it doesn't cover the document.
    var sidebarWidth: CGFloat { get }
    var isToolbarVisible: Bool { get }
    var isCompactWidth: Bool { get }
    var isDocumentLocked: Bool { get }
    var disposeBag: DisposeBag { get }
    var windowSize: CGSize { get }

    func createToolbarButton() -> UIBarButtonItem
    func closeAnnotationToolbar()
    func initializeSidebarIfNeeded()
    func toggleSidebar(animated: Bool, sidebarButtonTag: Int)
    func setupAccessibility(forSidebarButton button: UIBarButtonItem)
    func add(controller: UIViewController)
}

extension UIViewController {
    /// Whether the navigation bar shares its row with the status bar, which leaves room for only a few buttons. On the outer screen of
    /// iPhone Duo the status bar sits in the top trailing corner, beside the navigation bar, and the window keeps a safe area inset on
    /// that side; no other iPhone window is taller than wide and has a side inset.
    var isNavigationBarSharingRowWithStatusBar: Bool {
        guard traitCollection.userInterfaceIdiom == .phone, let window = view.window else { return false }
        let insets = window.safeAreaInsets
        return window.bounds.height > window.bounds.width && (insets.left > 0 || insets.right > 0)
    }
}

extension ParentWithSidebarController {
    var windowSize: CGSize {
        return view.window?.bounds.size ?? navigationController?.view.frame.size ?? .zero
    }

    var isToolbarVisible: Bool {
        return toolbarState.visible
    }

    var sidebarWidth: CGFloat {
        return PDFReaderLayout.sidebarWidth(forViewWidth: view.bounds.width, traitCollection: traitCollection)
    }

    /// Builds the navigation bar from item groups so that, when the bar runs out of room, the overflow items collapse
    /// into the system "•••" menu instead of being squashed/clipped (which is what happens with the classic
    /// `left/rightBarButtonItems` arrays).
    ///
    /// - Each fixed item gets its own `fixedGroup` so they keep the standard discrete inter-item spacing (items inside
    ///   a single group are clustered tightly together).
    /// - On iPad the overflow items share one `optionalGroup`; the system moves them into a "•••" menu together when
    ///   space is tight (e.g. minimum split-view width). Only menu-representable items belong there — custom-view
    ///   buttons stay fixed. On iOS 26+ each overflow item gets its own fixed group instead, and the system moves the
    ///   ones that don't fit into "•••".
    /// - On iPhone the overflow items are kept fixed as well — everything fits and having all buttons visible looks
    ///   better than collapsing some into a "•••" menu.
    /// - `trailingItemGroups` are laid out leading→trailing in array order, so the fixed groups come first (inboard)
    ///   and the overflow group sits at the trailing edge.
    /// - Where the bar shares its row with the status bar, like on the outer screen of iPhone Duo, only about four
    ///   buttons fit, and when they don't the system collapses all of them, close button included, into one "•••"
    ///   menu. The bar then shows the close and sidebar buttons and a "•••" menu of its own with the rest.
    func applyNavigationBarButtons(windowSize: CGSize) {
        if isNavigationBarSharingRowWithStatusBar {
            navigationItem.leadingItemGroups = []
            navigationItem.trailingItemGroups = []

            // Custom-view buttons can't collapse into the system "•••" menu, and with one in a bar that's too narrow the
            // system collapses every button instead, so they're only in the menu here.
            let visibleItems = navigationBarLeadingItems.prefix(2).filter { $0.customView == nil }
            let menuItems = (navigationBarLeadingItems + navigationBarTrailingFixedItems + navigationBarOverflowItems).filter { item in
                !visibleItems.contains(where: { $0 === item })
            }
            navigationItem.leftBarButtonItems = visibleItems
            navigationItem.rightBarButtonItems = menuItems.isEmpty ? [] : [createMoreButton(for: menuItems)]
        } else if windowSize.width < 385 {
            navigationItem.leftBarButtonItems = nil
            navigationItem.rightBarButtonItems = nil
            navigationItem.leadingItemGroups = navigationBarLeadingItems.map { $0.creatingFixedGroup() }

            if #available(iOS 26.0, *) {
                // When built with Xcode 26, on iOS 26+ an optional group can stay hidden without an overflow menu after a live window resize, so every item gets
                // its own fixed group, and the system moves the ones that don't fit into the overflow menu.
                navigationItem.trailingItemGroups = (navigationBarTrailingFixedItems + navigationBarOverflowItems).map { $0.creatingFixedGroup() }
            } else {
                var trailingGroups = [UIBarButtonItem.flexibleSpace().creatingFixedGroup()] + navigationBarTrailingFixedItems.map { $0.creatingFixedGroup() }
                if !navigationBarOverflowItems.isEmpty {
                    trailingGroups.append(.optionalGroup(customizationIdentifier: "ParentWithSidebar.overflow", items: navigationBarOverflowItems))
                }
                navigationItem.trailingItemGroups = trailingGroups
            }
        } else {
            navigationItem.leadingItemGroups = []
            navigationItem.trailingItemGroups = []

            navigationItem.leftBarButtonItems = navigationBarLeadingItems
            navigationItem.rightBarButtonItems = (navigationBarTrailingFixedItems + navigationBarOverflowItems).reversed() + [.flexibleSpace()]
        }
    }

    var isSidebarVisible: Bool {
        return sidebarControllerLeft?.constant == 0
    }

    /// A "•••" button with a menu of the given bar buttons, each shown as it would be in the system overflow menu.
    private func createMoreButton(for items: [UIBarButtonItem]) -> UIBarButtonItem {
        let menu = UIMenu(children: [UIDeferredMenuElement.uncached { completion in
            completion(items.compactMap { $0.menuElement })
        }])
        let button = UIBarButtonItem(image: UIImage(systemName: "ellipsis"), menu: menu)
        button.accessibilityLabel = L10n.AdvancedSearch.more
        return button
    }

    func createToolbarButton() -> UIBarButtonItem {
        if #available(iOS 26.0.0, *) {
            // A standard toggle, which takes part in the bar's glass groups and overflow menu
            let item = UIBarButtonItem.toggle(
                title: L10n.Accessibility.Pdf.toggleAnnotationToolbar,
                image: UIImage(systemName: "pencil.and.outline"),
                isOn: !isDocumentLocked && isToolbarVisible
            ) { [weak self] item in
                self?.setAnnotationToolbar(hidden: item.isToggleOn)
            }
            item.isEnabled = !isDocumentLocked
            item.largeContentSizeImage = UIImage(systemName: "pencil.and.outline", withConfiguration: UIImage.SymbolConfiguration(scale: .large))
            return item
        }
        let image = UIImage(systemName: "pencil.and.outline")?.applyingSymbolConfiguration(.init(scale: .large))
        let checkbox = CheckboxButton(image: image!, contentInsets: NSDirectionalEdgeInsets(top: 11, leading: 6, bottom: 9, trailing: 6), cornerStyle: .capsule)
        checkbox.scalesLargeContentImage = true
        checkbox.deselectedBackgroundColor = .clear
        checkbox.deselectedTintColor = isDocumentLocked ? .gray : .readerToolTint
        checkbox.selectedBackgroundColor = Asset.Colors.zoteroBlue.color
        checkbox.selectedTintColor = .white
        checkbox.isSelected = !isDocumentLocked && isToolbarVisible
        checkbox.rx.controlEvent(.touchUpInside)
            .subscribe(onNext: { [weak self, weak checkbox] _ in
                guard let self, let checkbox else { return }
                setAnnotationToolbar(hidden: checkbox.isSelected)
            })
            .disposed(by: disposeBag)
        // Center the (tightly-inset) checkbox in a standard-sized container so it lines up evenly with the system
        // bar buttons next to it, which have more surrounding padding than the checkbox's own content insets.
        let container = UIView()
        checkbox.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(checkbox)
        let size = CheckboxButton.standardNavigationBarButtonSize
        NSLayoutConstraint.activate([
            container.widthAnchor.constraint(equalToConstant: size),
            container.heightAnchor.constraint(equalToConstant: size),
            checkbox.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            checkbox.centerYAnchor.constraint(equalTo: container.centerYAnchor)
        ])
        let barButton = UIBarButtonItem(customView: container)
        barButton.isEnabled = !isDocumentLocked
        barButton.accessibilityLabel = L10n.Accessibility.Pdf.toggleAnnotationToolbar
        barButton.title = L10n.Accessibility.Pdf.toggleAnnotationToolbar
        barButton.largeContentSizeImage = UIImage(systemName: "pencil.and.outline", withConfiguration: UIImage.SymbolConfiguration(scale: .large))
        barButton.setCheckboxMenuRepresentation(title: L10n.Accessibility.Pdf.toggleAnnotationToolbar, image: UIImage(systemName: "pencil.and.outline"))
        return barButton
    }

    func setAnnotationToolbar(hidden: Bool) {
        toolbarButton.isToggleOn = !hidden
        annotationToolbarHandler?.set(hidden: hidden, animated: true)
        if hidden {
            documentController?.disableAnnotationTools()
        }
    }

    func closeAnnotationToolbar() {
        setAnnotationToolbar(hidden: true)
    }

    func toggleSidebar(animated: Bool, sidebarButtonTag: Int) {
        let visible = !isSidebarVisible
        if visible {
            initializeSidebarIfNeeded()
        }
        // If the layout is compact, show annotation sidebar above pdf document.
        if !isCompactWidth {
            documentControllerLeft?.constant = visible ? sidebarWidth : 0
        } else if visible && toolbarState.visible {
            closeAnnotationToolbar()
        }
        sidebarControllerLeft?.constant = visible ? 0 : -sidebarWidth
        if toolbarState.visible {
            annotationToolbarHandler?.recalculateConstraints()
        }

        if let button = navigationBarLeadingItems.first(where: { $0.tag == sidebarButtonTag }) {
            setupAccessibility(forSidebarButton: button)
        }

        if !animated {
            sidebarController?.view.isHidden = !visible
            annotationToolbarController?.prepareForSizeChange()
            view.layoutIfNeeded()
            annotationToolbarController?.sizeDidChange()

            if !visible {
                view.endEditing(true)
            }
            return
        }

        if visible {
            sidebarController?.view.isHidden = false
        } else {
            view.endEditing(true)
        }

        UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 5, options: [.curveEaseOut], animations: { [weak self] in
            guard let self else { return }
            annotationToolbarController?.prepareForSizeChange()
            view.layoutIfNeeded()
            annotationToolbarController?.sizeDidChange()
        }, completion: { [weak self] finished in
            guard let self, finished else { return }
            if !visible {
                sidebarController?.view.isHidden = true
            }
        })
    }

    func setupAccessibility(forSidebarButton button: UIBarButtonItem) {
        button.accessibilityLabel = isSidebarVisible ? L10n.Accessibility.Pdf.sidebarClose : L10n.Accessibility.Pdf.sidebarOpen
        button.title = isSidebarVisible ? L10n.Accessibility.Pdf.sidebarClose : L10n.Accessibility.Pdf.sidebarOpen
    }

    func add(controller: UIViewController) {
        controller.willMove(toParent: self)
        addChild(controller)
        controller.didMove(toParent: self)
    }
}
