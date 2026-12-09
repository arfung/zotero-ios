//
//  EventObservableWindow.swift
//  Zotero
//
//  Created by Michal Rentka on 20.11.2024.
//  Copyright © 2024 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

final class EventObservableWindow: UIWindow {
    override func sendEvent(_ event: UIEvent) {
        super.sendEvent(event)
        guard !(event.allTouches ?? []).isEmpty else { return }
        (UIApplication.shared.delegate as? AppDelegate)?.controllers.idleTimerController.resetCustomTimer()
    }

    // MARK: - Menu bar

    // A command of the menu bar goes up the responder chain of the first responder, which ends with this window. When none of the responders
    // handles it (nothing is focused, or the focus is in another column of the split view), it goes to the visible screen which does.

    override func target(forAction action: Selector, withSender sender: Any?) -> Any? {
        if let target = MainMenuRouter.target(for: action, sender: sender, in: self) {
            return target
        }
        return super.target(forAction: action, withSender: sender)
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if MainMenuRouter.target(for: action, sender: sender, in: self) != nil {
            return true
        }
        return super.canPerformAction(action, withSender: sender)
    }

    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        if let aSelector, let target = MainMenuRouter.target(for: aSelector, sender: nil, in: self) {
            return target
        }
        return super.forwardingTarget(for: aSelector)
    }

    override func validate(_ command: UICommand) {
        if let target = MainMenuRouter.target(for: command.action, sender: command, in: self) {
            target.validate(command)
            return
        }
        super.validate(command)
    }
}
