//
//  CheckboxButton.swift
//  Zotero
//
//  Created by Miltiadis Vasilakis on 13/11/26.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

final class CheckboxButton: UIButton {
    static let standardNavigationBarButtonSize: CGFloat = 46

    var selectedBackgroundColor: UIColor = .clear
    var deselectedBackgroundColor: UIColor = .clear
    var selectedTintColor: UIColor = .black
    var deselectedTintColor: UIColor = Asset.Colors.zoteroBlue.color

    private let useLayerBackground: Bool

    override var isSelected: Bool {
        didSet {
            setNeedsUpdateConfiguration()
        }
    }

    init(image: UIImage?, contentInsets: NSDirectionalEdgeInsets, cornerStyle: UIButton.Configuration.CornerStyle = .fixed) {
        // Capsule-styled buttons use the view's own layer for the background so callers can control `layer.maskedCorners` to round individual corners.
        useLayerBackground = (cornerStyle == .capsule)
        super.init(frame: .zero)

        var configuration = UIButton.Configuration.plain()
        if useLayerBackground {
            configuration.cornerStyle = .fixed
            layer.masksToBounds = true
        } else {
            configuration.cornerStyle = cornerStyle
            if cornerStyle == .fixed {
                var background = configuration.background
                background.cornerRadius = 4
                configuration.background = background
            }
        }
        configuration.image = image
        configuration.contentInsets = contentInsets
        self.configuration = configuration

        configurationUpdateHandler = { button in
            guard let button = button as? CheckboxButton, var configuration = button.configuration else { return }
            let bgColor = button.isSelected ? button.selectedBackgroundColor : button.deselectedBackgroundColor
            let tintColor = button.isSelected ? button.selectedTintColor : button.deselectedTintColor
            if button.useLayerBackground {
                button.layer.backgroundColor = bgColor.cgColor
                configuration.baseForegroundColor = tintColor
                button.configuration = configuration
            } else {
                var background = configuration.background
                background.backgroundColor = bgColor
                configuration.background = background
                configuration.baseForegroundColor = tintColor
                button.configuration = configuration
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if useLayerBackground {
            layer.cornerRadius = bounds.height / 2
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

extension UIBarButtonItem {
    /// The `CheckboxButton` backing a custom-view bar button, whether the custom view is the checkbox itself or a
    /// container wrapping it (e.g. when padded to the standard bar button footprint).
    var checkboxButton: CheckboxButton? {
        if let checkbox = customView as? CheckboxButton { return checkbox }
        return customView?.subviews.compactMap({ $0 as? CheckboxButton }).first
    }

    /// The item as an element of a menu: its `menuRepresentation`, its menu as a submenu, or an action which performs its action.
    var menuElement: UIMenuElement? {
        if let menuRepresentation {
            return menuRepresentation
        }
        if let menu {
            return UIMenu(title: title ?? accessibilityLabel ?? "", image: image, children: menu.children)
        }
        if let primaryAction {
            return primaryAction
        }
        guard let action else { return nil }
        return UIAction(title: title ?? accessibilityLabel ?? "", image: image, attributes: isEnabled ? [] : .disabled) { [weak self] _ in
            guard let self else { return }
            UIApplication.shared.sendAction(action, to: target, from: self, for: nil)
        }
    }

    /// Lets a checkbox bar button collapse into the navigation bar's "•••" menu, which can't show a custom view. The menu shows an action that
    /// mirrors the checkbox's state when the menu opens and taps the checkbox.
    func setCheckboxMenuRepresentation(title: String, image: UIImage?) {
        menuRepresentation = UIDeferredMenuElement.uncached { [weak self] completion in
            guard let checkbox = self?.checkboxButton else {
                completion([])
                return
            }
            let action = UIAction(
                title: title,
                image: image,
                attributes: checkbox.isEnabled ? [] : .disabled,
                state: checkbox.isSelected ? .on : .off
            ) { [weak checkbox] _ in
                checkbox?.sendActions(for: .touchUpInside)
            }
            completion([action])
        }
    }

    /// Whether a toggle bar button is on: the selection of its `CheckboxButton`, or for a standard toggle item its own selection.
    var isToggleOn: Bool {
        get {
            return checkboxButton?.isSelected ?? isSelected
        }
        set {
            if let checkboxButton {
                checkboxButton.isSelected = newValue
            } else {
                isSelected = newValue
            }
        }
    }

    /// A button which closes a screen without discarding anything: with Liquid Glass the system's close button (an ✕), before that "Close".
    static func close() -> UIBarButtonItem {
        if #available(iOS 26.0.0, *) {
            let item = UIBarButtonItem(barButtonSystemItem: .close, target: nil, action: nil)
            item.accessibilityLabel = L10n.close
            return item
        }
        return UIBarButtonItem(title: L10n.close, style: .plain, target: nil, action: nil)
    }

    private static let activityIndicatorIdentifier = "org.zotero.activityIndicator"

    /// A bar button showing that something is in progress, in place of a button which can't be used until it's done.
    ///
    /// With Liquid Glass it's a standard item with an animated symbol, so it takes part in the bar's glass groups and overflow menu like the button
    /// it replaces. It's disabled, so it isn't highlighted when tapped and doesn't look like it could be used, and like a spinner it's gray. Before
    /// that it's a spinner in a custom view.
    static func activityIndicator(color: UIColor? = nil) -> UIBarButtonItem {
        guard #available(iOS 26.0.0, *) else {
            let indicator = UIActivityIndicatorView(style: .medium)
            if let color {
                indicator.color = color
            }
            indicator.startAnimating()
            return UIBarButtonItem(customView: indicator)
        }
        let item = UIBarButtonItem(image: UIImage(systemName: "progress.indicator"), style: .plain, target: nil, action: nil)
        item.accessibilityLabel = L10n.loading
        item.accessibilityIdentifier = activityIndicatorIdentifier
        item.isEnabled = false
        item.addSymbolEffect(.variableColor.iterative, options: .repeating)
        return item
    }

    /// Whether the item was created by `activityIndicator(color:)`.
    var isActivityIndicator: Bool {
        return customView is UIActivityIndicatorView || accessibilityIdentifier == Self.activityIndicatorIdentifier
    }

    /// A standard bar button which is turned on and off, shown selected while it's on. `action` is called with the item when it's tapped and should
    /// update `isSelected`. In the navigation bar's "•••" menu it's an action with a checkmark while it's on.
    @available(iOS 26.0.0, *)
    static func toggle(title: String, image: UIImage?, isOn: Bool, action: @escaping (UIBarButtonItem) -> Void) -> UIBarButtonItem {
        let item = UIBarButtonItem(image: image, style: .plain, target: nil, action: nil)
        item.primaryAction = UIAction(title: title, image: image) { [weak item] _ in
            guard let item else { return }
            action(item)
        }
        item.title = title
        item.accessibilityLabel = title
        item.isSelected = isOn
        item.menuRepresentation = UIDeferredMenuElement.uncached { [weak item] completion in
            guard let item else {
                completion([])
                return
            }
            let menuAction = UIAction(title: title, image: image, attributes: item.isEnabled ? [] : .disabled, state: item.isSelected ? .on : .off) { [weak item] _ in
                guard let item else { return }
                action(item)
            }
            completion([menuAction])
        }
        return item
    }
}
