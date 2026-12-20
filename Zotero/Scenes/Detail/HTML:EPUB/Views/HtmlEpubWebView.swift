//
//  HtmlEpubWebView.swift
//  Zotero
//
//  Created by Michal Rentka on 29.01.2025.
//  Copyright © 2025 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit
import WebKit

class HtmlEpubWebView: WKWebView {
    /// Builds the reader's items for the menu of the selected text. Told whether the last press came from a trackpad or mouse, which shows
    /// the menu on a secondary click, as a context menu, rather than as the edit menu shown for touch.
    private var customMenuBuilder: (_ isPointer: Bool) -> [UIMenuElement]
    private var lastPressWasPointer = false
    /// Called when a press with the secondary button of a trackpad or mouse begins.
    var secondaryPressBegan: (() -> Void)?

    init(configuration: WKWebViewConfiguration, customMenuBuilder: @escaping (_ isPointer: Bool) -> [UIMenuElement]) {
        self.customMenuBuilder = customMenuBuilder
        super.init(frame: .zero, configuration: configuration)
        let pressObserver = PressSourceObserver { [weak self] isPointer in self?.lastPressWasPointer = isPointer }
        pressObserver.secondaryPressBegan = { [weak self] in self?.secondaryPressBegan?() }
        addGestureRecognizer(pressObserver)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        // Allow custom actions
        if action == #selector(customAction(_:)) {
            return true
        }

        return super.canPerformAction(action, withSender: sender)
    }

    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        let newMenu = UIMenu(title: "", options: .displayInline, children: customMenuBuilder(lastPressWasPointer))
        builder.insertSibling(newMenu, afterMenu: .standardEdit)
        if FeatureGates.enabled.contains(.speech) {
            builder.remove(menu: .speech)
        }
    }

    @objc func customAction(_ sender: Any?) {
        print("Custom action performed!")
    }
}
