//
//  StyleImporter.swift
//  Zotero
//
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit
import UniformTypeIdentifiers

import CocoaLumberjackSwift
import RealmSwift
import RxSwift

/// Adds citation styles from CSL files, as desktop's "Add from File…" does: files picked in Settings ▸ Cite, and files opened in Zotero
/// from Files, Mail or Safari.
final class StyleImporter {
    enum Error: Swift.Error {
        case unreadable
        case invalidStyle
    }

    /// The CSL file type, which the app declares in its Info.plist.
    static let contentType: UTType = UTType("org.citationstyles.csl") ?? UTType(filenameExtension: "csl", conformingTo: .xml) ?? .xml

    static func isStyleFile(_ url: URL) -> Bool {
        return url.isFileURL && url.pathExtension.lowercased() == "csl"
    }

    private unowned let apiClient: ApiClient
    private unowned let dbStorage: DbStorage
    private unowned let fileStorage: FileStorage
    private let queue: DispatchQueue
    private let disposeBag: DisposeBag

    init(apiClient: ApiClient, bundledDataStorage: DbStorage, fileStorage: FileStorage) {
        self.apiClient = apiClient
        dbStorage = bundledDataStorage
        self.fileStorage = fileStorage
        queue = DispatchQueue(label: "org.zotero.StyleImporter.queue", qos: .userInitiated)
        disposeBag = DisposeBag()
    }

    // MARK: - Actions

    /// Reads the style in the file, asks before it replaces an installed style with the same identifier, and installs it.
    /// - parameter confirm: Whether to ask before adding a new style too, as for a file opened from another app.
    /// - parameter presenter: Shows the questions and any error.
    /// - parameter completion: Called with the installed style.
    func importStyle(from url: URL, confirm: Bool, presenter: UIViewController, completion: ((Style) -> Void)? = nil) {
        let style: Style
        let data: Data
        do {
            (style, data) = try read(url: url)
        } catch let error {
            DDLogError("StyleImporter: can't read style from \(url.lastPathComponent) - \(error)")
            let message = (error as? Error) == .unreadable ? L10n.Settings.Cite.Import.unreadable : L10n.Settings.Cite.Import.invalid
            showAlert(title: L10n.error, message: message, on: presenter)
            return
        }

        let existing = (try? dbStorage.perform(request: ReadStyleDbRequest(identifier: style.identifier), on: .main)).flatMap({ $0.installed ? $0 : nil })
        let existingTitle = existing?.title
        let existingFilename = existing?.filename
        existing?.realm?.invalidate()

        let install: () -> Void = { [weak self, weak presenter] in
            self?.install(style: style, data: data, replacingFilename: existingFilename) { result in
                switch result {
                case .success(let style):
                    if confirm, let presenter {
                        self?.showAlert(title: L10n.Settings.Cite.Import.addedTitle, message: L10n.Settings.Cite.Import.added(style.title), on: presenter)
                    }
                    completion?(style)

                case .failure(let error):
                    DDLogError("StyleImporter: can't install style \(style.identifier) - \(error)")
                    guard let presenter else { return }
                    self?.showAlert(title: L10n.error, message: L10n.Errors.Styles.addition(style.title), on: presenter)
                }
            }
        }

        if let existingTitle {
            ask(
                title: L10n.Settings.Cite.Import.replaceTitle,
                message: L10n.Settings.Cite.Import.replaceMessage(existingTitle),
                actionTitle: L10n.Settings.Cite.Import.replace,
                on: presenter,
                action: install
            )
        } else if confirm {
            ask(title: L10n.Settings.Cite.Import.addTitle, message: L10n.Settings.Cite.Import.addMessage(style.title), actionTitle: L10n.add, on: presenter, action: install)
        } else {
            install()
        }
    }

    // MARK: - Reading and installing

    private func read(url: URL) throws -> (Style, Data) {
        let isAccessing = url.startAccessingSecurityScopedResource()
        defer {
            if isAccessing {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw Error.unreadable
        }

        let parser = XMLParser(data: data)
        let delegate = StyleParserDelegate(filename: nil)
        parser.delegate = delegate
        guard parser.parse(), let style = delegate.style else { throw Error.invalidStyle }
        return (style, data)
    }

    /// Writes the style's file and stores it, downloading the independent style a dependent style uses unless it's already there.
    private func install(style parsedStyle: Style, data: Data, replacingFilename: String?, completion: @escaping (Result<Style, Swift.Error>) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            do {
                let filename = try replacingFilename ?? newFilename(for: parsedStyle.identifier)
                let style = Style(
                    identifier: parsedStyle.identifier,
                    dependencyId: parsedStyle.dependencyId,
                    title: parsedStyle.title,
                    updated: parsedStyle.updated,
                    href: parsedStyle.href,
                    filename: filename,
                    supportsBibliography: parsedStyle.supportsBibliography,
                    isNoteStyle: parsedStyle.isNoteStyle,
                    defaultLocale: parsedStyle.defaultLocale
                )
                let file = Files.style(filename: filename)
                try fileStorage.createDirectories(for: file)
                try fileStorage.write(data, to: file, options: .atomic)

                guard let dependencyId = style.dependencyId else {
                    try store(style: style, dependency: nil)
                    finish(.success(style))
                    return
                }
                if let dependency = try installedDependency(identifier: dependencyId) {
                    try store(style: style, dependency: dependency)
                    finish(.success(style))
                    return
                }
                downloadDependency(of: style, from: dependencyId)
            } catch let error {
                finish(.failure(error))
            }
        }

        func finish(_ result: Result<Style, Swift.Error>) {
            inMainThread {
                completion(result)
            }
        }

        func downloadDependency(of style: Style, from dependencyId: String) {
            guard let url = URL(string: dependencyId) else {
                finish(.failure(Error.invalidStyle))
                return
            }
            let file = Files.style(filename: url.lastPathComponent)
            apiClient.download(request: FileRequest(url: url, destination: file), queue: queue)
                .subscribe(onError: { error in
                    finish(.failure(error))
                }, onCompleted: { [weak self] in
                    self?.queue.async { [weak self] in
                        guard let self else { return }
                        do {
                            guard let parser = XMLParser(contentsOf: file.createUrl()) else { throw Error.invalidStyle }
                            let delegate = StyleParserDelegate(filename: file.name)
                            parser.delegate = delegate
                            guard parser.parse(), let dependency = delegate.style else { throw Error.invalidStyle }
                            try store(style: style, dependency: dependency)
                            finish(.success(style))
                        } catch let error {
                            try? fileStorage.remove(file)
                            finish(.failure(error))
                        }
                    }
                })
                .disposed(by: disposeBag)
        }
    }

    private func store(style: Style, dependency: Style?) throws {
        try dbStorage.perform(request: StoreStyleDbRequest(style: style, dependency: dependency), on: queue)
    }

    /// The independent style a dependent style uses, when it's stored already and its file is there.
    private func installedDependency(identifier: String) throws -> Style? {
        guard let rStyle = try? dbStorage.perform(request: ReadStyleDbRequest(identifier: identifier), on: queue) else { return nil }
        let style = Style(rStyle: rStyle)
        rStyle.realm?.invalidate()
        guard let style, fileStorage.has(Files.style(filename: style.filename)) else { return nil }
        return style
    }

    /// A file name for a new style, from the last part of its identifier, that no other style's file has.
    private func newFilename(for identifier: String) throws -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let lastComponent = identifier.split(separator: "/").last.map(String.init) ?? identifier
        var base = String(String.UnicodeScalarView(lastComponent.unicodeScalars.filter({ allowed.contains($0) })))
        if base.isEmpty {
            base = "style"
        }
        let taken = try dbStorage.perform(request: ReadStyleFilenamesDbRequest(), on: queue)
        var filename = base
        var number = 2
        while taken.contains(filename) || fileStorage.has(Files.style(filename: filename)) {
            filename = "\(base)-\(number)"
            number += 1
        }
        return filename
    }

    // MARK: - Alerts

    private func ask(title: String, message: String, actionTitle: String, on presenter: UIViewController, action: @escaping () -> Void) {
        let controller = UIAlertController(title: title, message: message, preferredStyle: .alert)
        controller.addAction(UIAlertAction(title: L10n.cancel, style: .cancel))
        controller.addAction(UIAlertAction(title: actionTitle, style: .default, handler: { _ in action() }))
        presenter.present(controller, animated: true)
    }

    private func showAlert(title: String, message: String, on presenter: UIViewController) {
        let controller = UIAlertController(title: title, message: message, preferredStyle: .alert)
        controller.addAction(UIAlertAction(title: L10n.ok, style: .cancel))
        presenter.present(controller, animated: true)
    }
}

/// File names of all stored styles.
private struct ReadStyleFilenamesDbRequest: DbResponseRequest {
    typealias Response = Set<String>

    var needsWrite: Bool { return false }

    func process(in database: Realm) throws -> Set<String> {
        return Set(database.objects(RStyle.self).map({ $0.filename }))
    }
}
