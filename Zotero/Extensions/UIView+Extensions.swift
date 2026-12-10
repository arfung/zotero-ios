//
//  UIView+Extensions.swift
//  Zotero
//
//  Created by Michal Rentka on 19/02/2019.
//  Copyright © 2019 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

extension UIView {
    static var nibName: String {
        return String(describing: self)
    }

    /// Rounds the view's corners. With Liquid Glass they follow the corners of the rounded container the view sits in (concentric corners), never
    /// smaller than `minimum`. Before that, and outside a rounded container, the radius is `minimum`.
    func setConcentricCorners(minimum: CGFloat) {
        if #available(iOS 26.0.0, *) {
            cornerConfiguration = .corners(radius: .containerConcentric(minimum: minimum))
        } else {
            layer.cornerRadius = minimum
        }
    }

    /// Puts a Liquid Glass background behind the view's other subviews, shaped by `cornerConfiguration`.
    @available(iOS 26.0.0, *)
    @discardableResult
    func addGlassBackground(cornerConfiguration: UICornerConfiguration) -> UIVisualEffectView {
        let glassView = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
        glassView.translatesAutoresizingMaskIntoConstraints = false
        glassView.cornerConfiguration = cornerConfiguration
        insertSubview(glassView, at: 0)
        NSLayoutConstraint.activate([
            glassView.topAnchor.constraint(equalTo: topAnchor),
            glassView.bottomAnchor.constraint(equalTo: bottomAnchor),
            glassView.leadingAnchor.constraint(equalTo: leadingAnchor),
            glassView.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
        backgroundColor = .clear
        return glassView
    }

    @objc override var scene: UIScene? {
        if let window {
            window.windowScene
        } else {
            next?.scene
        }
    }
}
