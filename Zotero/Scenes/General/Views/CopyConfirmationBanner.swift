//
//  CopyConfirmationBanner.swift
//  Zotero
//
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

/// A short-lived banner at the bottom of a window that confirms a copy, with an optional follow-up action
/// (for example "Add Page…" after Copy Citation). It doesn't block the content behind it.
final class CopyConfirmationBanner: UIView {
    private static let tag = 0x5A0C0B

    private var dismissWorkItem: DispatchWorkItem?
    private let action: (() -> Void)?

    /// Shows the banner in `window`, replacing one that is already showing.
    static func show(in window: UIWindow, message: String, actionTitle: String? = nil, action: (() -> Void)? = nil) {
        (window.viewWithTag(tag) as? CopyConfirmationBanner)?.dismiss(animated: false)

        let banner = CopyConfirmationBanner(message: message, actionTitle: actionTitle, action: action)
        banner.tag = tag
        banner.translatesAutoresizingMaskIntoConstraints = false
        window.addSubview(banner)
        NSLayoutConstraint.activate([
            banner.centerXAnchor.constraint(equalTo: window.centerXAnchor),
            banner.leadingAnchor.constraint(greaterThanOrEqualTo: window.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            banner.bottomAnchor.constraint(equalTo: window.safeAreaLayoutGuide.bottomAnchor, constant: -24)
        ])

        banner.alpha = 0
        banner.transform = CGAffineTransform(translationX: 0, y: 12)
        UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            banner.alpha = 1
            banner.transform = .identity
        }

        UIAccessibility.post(notification: .announcement, argument: message)

        // Leave time to reach the action, longer with VoiceOver.
        let duration: TimeInterval = action == nil ? 2 : (UIAccessibility.isVoiceOverRunning ? 10 : 6)
        let workItem = DispatchWorkItem { [weak banner] in
            banner?.dismiss(animated: true)
        }
        banner.dismissWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: workItem)
    }

    private init(message: String, actionTitle: String?, action: (() -> Void)?) {
        self.action = action
        super.init(frame: .zero)
        setup(message: message, actionTitle: actionTitle)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup(message: String, actionTitle: String?) {
        let background: UIVisualEffectView
        if #available(iOS 26.0.0, *) {
            let effect = UIGlassEffect()
            effect.isInteractive = true
            background = UIVisualEffectView(effect: effect)
            background.cornerConfiguration = .capsule()
        } else {
            background = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
            background.layer.cornerRadius = 24
            background.layer.cornerCurve = .continuous
            background.clipsToBounds = true
            layer.shadowColor = UIColor.black.cgColor
            layer.shadowOpacity = 0.15
            layer.shadowRadius = 12
            layer.shadowOffset = CGSize(width: 0, height: 4)
        }
        background.translatesAutoresizingMaskIntoConstraints = false
        addSubview(background)

        let icon = UIImageView(image: UIImage(systemName: "checkmark.circle.fill"))
        icon.tintColor = .systemGreen
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .body, scale: .large)
        icon.setContentHuggingPriority(.required, for: .horizontal)
        icon.isAccessibilityElement = false

        let label = UILabel()
        label.text = message
        label.font = .preferredFont(forTextStyle: .body)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .label
        label.numberOfLines = 0

        let stack = UIStackView(arrangedSubviews: [icon, label])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false

        if let actionTitle {
            var configuration = UIButton.Configuration.plain()
            configuration.title = actionTitle
            configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                var attributes = attributes
                attributes.font = .preferredFont(forTextStyle: .headline)
                return attributes
            }
            configuration.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 4)
            let button = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in
                guard let self else { return }
                let action = self.action
                self.dismiss(animated: true)
                action?()
            })
            button.setContentHuggingPriority(.required, for: .horizontal)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            stack.addArrangedSubview(button)
        }

        background.contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            background.topAnchor.constraint(equalTo: topAnchor),
            background.bottomAnchor.constraint(equalTo: bottomAnchor),
            background.leadingAnchor.constraint(equalTo: leadingAnchor),
            background.trailingAnchor.constraint(equalTo: trailingAnchor),
            // Pin to the banner itself, not to `contentView`, which follows the effect view by autoresizing and so never gives the
            // banner a size: the banner would draw its content but have empty bounds, and taps would fall through to the view below.
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: actionTitle == nil ? -20 : -10),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 48)
        ])

        // Swipe down to dismiss early.
        let swipe = UISwipeGestureRecognizer(target: self, action: #selector(swiped))
        swipe.direction = .down
        addGestureRecognizer(swipe)
    }

    @objc private func swiped() {
        dismiss(animated: true)
    }

    private func dismiss(animated: Bool) {
        dismissWorkItem?.cancel()
        dismissWorkItem = nil
        guard animated else {
            removeFromSuperview()
            return
        }
        UIView.animate(withDuration: 0.2, animations: {
            self.alpha = 0
            self.transform = CGAffineTransform(translationX: 0, y: 12)
        }, completion: { _ in
            self.removeFromSuperview()
        })
    }
}
