//
//  CitationBibliographyExportActionHandler.swift
//  Zotero
//
//  Created by Michal Rentka on 29.06.2021.
//  Copyright © 2021 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

import CocoaLumberjackSwift
import RxSwift

struct CitationBibliographyExportActionHandler: ViewModelActionHandler {
    typealias State = CitationBibliographyExportState
    typealias Action = CitationBibliographyExportAction

    private enum RenderError: Swift.Error {
        /// The options changed while rendering, a newer render replaces this one.
        case stale
    }

    /// How many recently used styles the Style menu offers.
    private static let recentStyleCount = 5

    private unowned let citationController: CitationController
    private unowned let bundledDataStorage: DbStorage
    private let queue: DispatchQueue
    private let disposeBag: DisposeBag

    weak var coordinatorDelegate: CitationBibliographyExportCoordinatorDelegate?

    init(citationController: CitationController, bundledDataStorage: DbStorage) {
        self.citationController = citationController
        self.bundledDataStorage = bundledDataStorage
        queue = DispatchQueue(label: "org.zotero.CitationBibliographyExportActionHandler", qos: .userInteractive)
        disposeBag = DisposeBag()
    }

    /// Recently used styles which are still installed, `style` first.
    static func recentStyles(with style: Style, dbStorage: DbStorage) -> [Style] {
        let ids = ([style.identifier] + Defaults.shared.recentExportStyleIds.filter({ $0 != style.identifier })).prefix(recentStyleCount)
        Defaults.shared.recentExportStyleIds = Array(ids)
        return ids.compactMap { id in
            if id == style.identifier {
                return style
            }
            return (try? dbStorage.perform(request: ReadStyleDbRequest(identifier: id), on: .main)).flatMap({ Style(rStyle: $0) })
        }
    }

    func process(action: CitationBibliographyExportAction, in viewModel: ViewModel<CitationBibliographyExportActionHandler>) {
        switch action {
        case .render:
            render(in: viewModel)

        case .setMode(let mode):
            guard mode != viewModel.state.mode else { return }
            update(viewModel: viewModel) { state in
                state.mode = mode
                state.changes = .options
                Defaults.shared.exportOutputMode = mode
            }
            render(in: viewModel)

        case .setStyle(let style):
            update(viewModel: viewModel) { state in
                state.style = style
                state.recentStyles = Self.recentStyles(with: style, dbStorage: bundledDataStorage)
                Defaults.shared.exportStyleId = style.identifier

                if let localeId = style.defaultLocale {
                    state.localeId = localeId
                    state.localeName = Locale.current.localizedString(forIdentifier: localeId) ?? localeId
                    state.languagePickerEnabled = false
                } else {
                    state.localeId = Defaults.shared.exportLocaleId
                    state.localeName = Locale.current.localizedString(forIdentifier: Defaults.shared.exportLocaleId) ?? Defaults.shared.exportLocaleId
                    state.languagePickerEnabled = true
                }
                state.changes = .options
            }
            render(in: viewModel)

        case .setLocale(let id, let name):
            update(viewModel: viewModel) { state in
                state.localeId = id
                state.localeName = name
                state.changes = .options
                Defaults.shared.exportLocaleId = id
            }
            render(in: viewModel)

        case .copy:
            copy(in: viewModel)

        case .share(let format):
            share(format: format, in: viewModel)

        case .endSession:
            endSession(in: viewModel)
        }
    }

    // MARK: - Rendering

    private func render(in viewModel: ViewModel<CitationBibliographyExportActionHandler>) {
        update(viewModel: viewModel) { state in
            state.renderId += 1
            state.isLoading = true
            state.error = nil
            state.changes.insert(.preview)
        }
        let renderId = viewModel.state.renderId

        output(format: .html(wrapped: false), in: viewModel)
            .subscribe(onSuccess: { [weak viewModel] html in
                guard let viewModel, viewModel.state.renderId == renderId else { return }
                update(viewModel: viewModel) { state in
                    state.preview = html
                    state.isLoading = false
                    state.changes = .preview
                }
            }, onFailure: { [weak viewModel] error in
                guard let viewModel, viewModel.state.renderId == renderId else { return }
                DDLogError("CitationBibliographyExportActionHandler: can't render preview - \(error)")
                handle(error: error, in: viewModel)
            })
            .disposed(by: disposeBag)
    }

    /// The citations or bibliography of the current options in `format`.
    private func output(format: CitationController.Format, in viewModel: ViewModel<CitationBibliographyExportActionHandler>) -> Single<String> {
        let mode = viewModel.state.mode
        return loadSession(in: viewModel).flatMap { session in
            switch mode {
            case .citation:
                return citationController.citation(for: session, label: nil, locator: nil, omitAuthor: false, format: format, showInWebView: false)

            case .bibliography:
                return citationController.bibliography(for: session, format: format)
            }
        }
    }

    /// The session for the current style and language. A session for other options is ended.
    private func loadSession(in viewModel: ViewModel<CitationBibliographyExportActionHandler>) -> Single<CitationController.Session> {
        let state = viewModel.state
        let key = State.SessionKey(styleId: state.style.identifier, localeId: state.localeId)
        if state.sessionKey == key, let session = state.citationSession {
            return .just(session)
        }
        endSession(in: viewModel)

        return citationController.startSession(for: state.itemIds, libraryId: state.libraryId, styleId: key.styleId, localeId: key.localeId)
            .flatMap { [weak viewModel] session in
                guard let viewModel else {
                    citationController.endSession(session)
                    return .error(RenderError.stale)
                }
                let current = State.SessionKey(styleId: viewModel.state.style.identifier, localeId: viewModel.state.localeId)
                guard current == key else {
                    citationController.endSession(session)
                    return .error(RenderError.stale)
                }
                // Another render with the same options started a session meanwhile
                if viewModel.state.sessionKey == key, let existing = viewModel.state.citationSession {
                    citationController.endSession(session)
                    return .just(existing)
                }
                update(viewModel: viewModel) { state in
                    state.citationSession = session
                    state.sessionKey = key
                }
                return .just(session)
            }
    }

    private func endSession(in viewModel: ViewModel<CitationBibliographyExportActionHandler>) {
        guard let session = viewModel.state.citationSession else { return }
        citationController.endSession(session)
        update(viewModel: viewModel) { state in
            state.citationSession = nil
            state.sessionKey = nil
        }
    }

    private func handle(error: Error, in viewModel: ViewModel<CitationBibliographyExportActionHandler>) {
        if let error = error as? RenderError, error == .stale {
            return
        }
        update(viewModel: viewModel) { state in
            state.isLoading = false
            state.changes = .preview

            if let error = error as? CitationController.Error, error == .styleOrLocaleMissing {
                state.preview = nil
                coordinatorDelegate?.showStylePicker(picked: { style in
                    viewModel.process(action: .setStyle(style))
                })
            } else {
                state.error = error
            }
        }
    }

    // MARK: - Output

    private func copy(in viewModel: ViewModel<CitationBibliographyExportActionHandler>) {
        let renderId = viewModel.state.renderId
        Single.zip(output(format: .html(wrapped: true), in: viewModel), output(format: .text, in: viewModel))
            .subscribe(onSuccess: { [weak viewModel] html, text in
                guard let viewModel, viewModel.state.renderId == renderId else { return }
                UIPasteboard.general.copy(html: html, plainText: text)
                update(viewModel: viewModel) { state in
                    state.changes = .copied
                }
            }, onFailure: { [weak viewModel] error in
                guard let viewModel else { return }
                DDLogError("CitationBibliographyExportActionHandler: can't copy - \(error)")
                handle(error: error, in: viewModel)
            })
            .disposed(by: disposeBag)
    }

    private func share(format: State.ShareFormat, in viewModel: ViewModel<CitationBibliographyExportActionHandler>) {
        let fileName = viewModel.state.fileName
        let engineFormat: CitationController.Format
        switch format {
        case .rtf:
            engineFormat = .rtf(wrapped: true)

        case .html:
            engineFormat = .html(wrapped: true)

        case .text:
            engineFormat = .text
        }

        output(format: engineFormat, in: viewModel)
            .flatMap { result -> Single<State.Output> in
                switch format {
                case .text:
                    return .just(.text(result))

                case .rtf:
                    return write(result, to: fileName, ext: "rtf").map({ .file($0) })

                case .html:
                    return write(result, to: fileName, ext: "html").map({ .file($0) })
                }
            }
            .observe(on: MainScheduler.instance)
            .subscribe(onSuccess: { [weak viewModel] output in
                guard let viewModel else { return }
                update(viewModel: viewModel) { state in
                    state.output = output
                    state.changes = .output
                }
            }, onFailure: { [weak viewModel] error in
                guard let viewModel else { return }
                DDLogError("CitationBibliographyExportActionHandler: can't share - \(error)")
                handle(error: error, in: viewModel)
            })
            .disposed(by: disposeBag)
    }

    /// Writes `string` to a file named `name` in a new temporary folder, so that the shared file has a clean name.
    private func write(_ string: String, to name: String, ext: String) -> Single<URL> {
        return Single.create { subscriber in
            queue.async {
                guard let data = string.data(using: .utf8) else {
                    subscriber(.failure(State.Error.cantCreateData))
                    return
                }
                do {
                    let url = try Self.temporaryURL(for: name, ext: ext)
                    try data.write(to: url)
                    subscriber(.success(url))
                } catch let error {
                    subscriber(.failure(error))
                }
            }
            return Disposables.create()
        }
    }

    /// A URL for a file named `name` in a new temporary folder.
    static func temporaryURL(for name: String, ext: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Bibliography-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let safeName = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return directory.appendingPathComponent(safeName).appendingPathExtension(ext)
    }
}
