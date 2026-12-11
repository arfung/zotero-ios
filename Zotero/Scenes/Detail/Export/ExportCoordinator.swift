//
//  ExportCoordinator.swift
//  Zotero
//
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

import CocoaLumberjackSwift

/// Presents the Export sheet (desktop's File ▸ Export) and shares or copies what it exports.
final class ExportCoordinator: NSObject, Coordinator {
    weak var parentCoordinator: Coordinator?
    var childCoordinators: [Coordinator]
    weak var navigationController: UINavigationController?

    private static let formSheetSize = CGSize(width: 540, height: 420)
    private let scope: ExportController.Scope
    private let baseName: String
    private unowned let controllers: Controllers
    private var exportedFiles: [URL] = []

    /// Presents the Export sheet from `presenter`, as a child of `parent`.
    /// - parameter name: Name of the exported file without an extension: a collection or library name. Nil for "Exported Items".
    static func present(from presenter: UIViewController, scope: ExportController.Scope, name: String?, controllers: Controllers, parent: Coordinator) {
        let navigationController = NavigationViewController()
        navigationController.modalPresentationStyle = .formSheet
        navigationController.preferredContentSize = formSheetSize
        if (presenter.view.window ?? presenter.view).traitCollection.horizontalSizeClass == .compact, let sheet = navigationController.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        let coordinator = ExportCoordinator(scope: scope, baseName: name ?? L10n.Export.exportedItems, navigationController: navigationController, controllers: controllers)
        coordinator.parentCoordinator = parent
        parent.childCoordinators.append(coordinator)
        coordinator.start(animated: false)
        presenter.present(navigationController, animated: true, completion: nil)
    }

    init(scope: ExportController.Scope, baseName: String, navigationController: NavigationViewController, controllers: Controllers) {
        self.scope = scope
        self.baseName = baseName
        self.navigationController = navigationController
        self.controllers = controllers
        childCoordinators = []

        super.init()

        navigationController.dismissHandler = { [weak self] in
            guard let self else { return }
            removeExportedFiles()
            parentCoordinator?.childDidFinish(self)
        }
    }

    func start(animated: Bool) {
        guard let exportController = controllers.userControllers?.exportController else { return }
        let controller = ExportViewController(scope: scope, baseName: baseName, exportController: exportController)
        controller.delegate = self
        navigationController?.setViewControllers([controller], animated: animated)
    }

    private func removeExportedFiles() {
        for url in exportedFiles {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }
        exportedFiles = []
    }
}

extension ExportCoordinator: ExportViewControllerDelegate {
    func share(file: URL?, text: String?, from button: UIBarButtonItem) {
        guard let navigationController else { return }
        let item: Any
        if let file {
            exportedFiles.append(file)
            item = file
        } else {
            item = text ?? ""
        }
        let controller = UIActivityViewController(activityItems: [item], applicationActivities: nil)
        controller.popoverPresentationController?.sourceItem = button
        controller.completionWithItemsHandler = { [weak self] _, completed, _, _ in
            guard completed else { return }
            self?.cancel()
        }
        navigationController.present(controller, animated: true, completion: nil)
    }

    func copied(text: String) {
        UIPasteboard.general.string = text
        let window = navigationController?.presentingViewController?.view.window
        navigationController?.dismiss(animated: true) {
            guard let window else { return }
            CopyConfirmationBanner.show(in: window, message: L10n.Export.copied)
        }
    }

    func show(error: Error) {
        let message: String
        if let error = error as? ExportController.Error, error == .noItems {
            message = L10n.Errors.Export.noItems
        } else {
            message = L10n.Errors.Export.failed
        }
        let controller = UIAlertController(title: L10n.error, message: message, preferredStyle: .alert)
        controller.addAction(UIAlertAction(title: L10n.ok, style: .cancel))
        navigationController?.present(controller, animated: true)
    }

    func cancel() {
        navigationController?.dismiss(animated: true, completion: nil)
    }
}
