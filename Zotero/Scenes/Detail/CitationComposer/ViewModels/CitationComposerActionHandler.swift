//
//  CitationComposerActionHandler.swift
//  Zotero
//
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit
import WebKit

import CocoaLumberjackSwift
import RealmSwift
import RxSwift

final class CitationComposerActionHandler: ViewModelActionHandler {
    typealias Action = CitationComposerAction
    typealias State = CitationComposerState

    private static let searchLimit = 50
    private static let recentlyReadLimit = 10

    private unowned let citationController: CitationController
    private unowned let dbStorage: DbStorage
    private let disposeBag: DisposeBag
    private weak var webView: WKWebView?
    /// A session being started or updated. Changes made meanwhile are rendered once it is ready.
    private var isUpdatingSession = false

    init(citationController: CitationController, dbStorage: DbStorage) {
        self.citationController = citationController
        self.dbStorage = dbStorage
        disposeBag = DisposeBag()
    }

    func process(action: CitationComposerAction, in viewModel: ViewModel<CitationComposerActionHandler>) {
        switch action {
        case .preload(let webView):
            self.webView = webView
            loadSourceDetails(in: viewModel)
            loadAnnotations(in: viewModel)
            search(text: "", in: viewModel)
            syncSession(in: viewModel)

        case .setTab(let tab):
            update(viewModel: viewModel) { state in
                state.tab = tab
                state.changes = .tab
            }

        case .search(let text):
            search(text: text, in: viewModel)

        case .addSource(let key):
            guard !viewModel.state.sources.contains(where: { $0.key == key }), let source = source(for: CitationController.CitedItem(key: key), libraryId: viewModel.state.libraryId) else { return }
            update(viewModel: viewModel) { state in
                state.sources.append(source)
                state.changes = .sources
            }
            search(text: viewModel.state.searchText, in: viewModel)
            syncSession(in: viewModel)

        case .removeSource(let key):
            update(viewModel: viewModel) { state in
                state.sources.removeAll(where: { $0.key == key })
                state.changes = .sources
            }
            search(text: viewModel.state.searchText, in: viewModel)
            syncSession(in: viewModel)

        case .moveSource(let key, let offset):
            guard let index = viewModel.state.sources.firstIndex(where: { $0.key == key }) else { return }
            let newIndex = index + offset
            guard newIndex >= 0 && newIndex < viewModel.state.sources.count else { return }
            update(viewModel: viewModel) { state in
                let source = state.sources.remove(at: index)
                state.sources.insert(source, at: newIndex)
                state.changes = .sources
            }
            renderPreview(in: viewModel)

        case .setLabel(let key, let label):
            // The label is shown by the locator row, so the row is reloaded
            editSource(key: key, changes: .sources, in: viewModel) { $0.label = label }

        case .setLocator(let key, let locator):
            editSource(key: key, changes: [], in: viewModel) { $0.locator = locator }

        case .setPrefix(let key, let prefix):
            editSource(key: key, changes: [], in: viewModel) { $0.prefix = prefix }

        case .setSuffix(let key, let suffix):
            editSource(key: key, changes: [], in: viewModel) { $0.suffix = suffix }

        case .setOmitAuthor(let key, let omitAuthor):
            editSource(key: key, changes: [], in: viewModel) { $0.omitAuthor = omitAuthor }

        case .showMoreOptions(let key):
            guard let index = viewModel.state.sources.firstIndex(where: { $0.key == key }) else { return }
            update(viewModel: viewModel) { state in
                state.sources[index].showsMoreOptions = true
                state.changes = .sources
            }

        case .setKeepSorted(let keepSorted):
            update(viewModel: viewModel) { state in
                state.keepSorted = keepSorted
                state.changes = .sources
            }
            renderPreview(in: viewModel)

        case .setPreviewHeight(let height):
            update(viewModel: viewModel) { state in
                state.previewHeight = height
                state.changes = .height
            }

        case .toggleAnnotation(let key):
            update(viewModel: viewModel) { state in
                if state.selectedAnnotationKeys.contains(key) {
                    state.selectedAnnotationKeys.remove(key)
                } else {
                    state.selectedAnnotationKeys.insert(key)
                }
                state.changes = .annotations
            }

        case .copy:
            switch viewModel.state.tab {
            case .citation:
                copyCitation(in: viewModel)

            case .annotations:
                copyAnnotations(in: viewModel)
            }

        case .insert:
            guard let session = viewModel.state.session, !viewModel.state.sources.isEmpty else { return }
            let items = viewModel.state.sources.map({ $0.item })
            let cslItems = citationController.cslItems(for: session).filter({ key, _ in items.contains(where: { $0.key == key }) })
            update(viewModel: viewModel) { state in
                state.insertion = State.Insertion(items: items, cslItems: cslItems)
                state.changes = .inserted
            }

        case .cleanup:
            guard let session = viewModel.state.session else { return }
            citationController.endSession(session)
            update(viewModel: viewModel) { state in
                state.session = nil
            }
        }
    }

    // MARK: - Sources

    private func editSource(
        key: String,
        changes: State.Changes,
        in viewModel: ViewModel<CitationComposerActionHandler>,
        edit: (inout CitationController.CitedItem) -> Void
    ) {
        guard let index = viewModel.state.sources.firstIndex(where: { $0.key == key }) else { return }
        var item = viewModel.state.sources[index].item
        edit(&item)
        update(viewModel: viewModel) { state in
            state.sources[index].item = item
            state.changes = changes
        }
        renderPreview(in: viewModel)
    }

    private func loadSourceDetails(in viewModel: ViewModel<CitationComposerActionHandler>) {
        let libraryId = viewModel.state.libraryId
        let sources = viewModel.state.sources.compactMap({ source(for: $0.item, libraryId: libraryId, showsMoreOptions: $0.showsMoreOptions) })
        update(viewModel: viewModel) { state in
            state.sources = sources
            state.changes = .sources
        }
    }

    private func source(for item: CitationController.CitedItem, libraryId: LibraryIdentifier, showsMoreOptions: Bool = false) -> State.Source? {
        guard let rItem = try? dbStorage.perform(request: ReadItemDbRequest(libraryId: libraryId, key: item.key), on: .main) else { return nil }
        let result = searchResult(for: rItem)
        return State.Source(item: item, title: result.title, subtitle: result.subtitle, showsMoreOptions: showsMoreOptions)
    }

    private func searchResult(for item: RItem) -> State.SearchResult {
        let year = item.parsedYear > 0 ? "\(item.parsedYear)" : nil
        let subtitle = [item.creatorSummary.flatMap({ $0.isEmpty ? nil : $0 }), year].compactMap({ $0 }).joined(separator: " ")
        return State.SearchResult(key: item.key, title: item.displayTitle, subtitle: subtitle)
    }

    // MARK: - Search

    private func search(text: String, in viewModel: ViewModel<CitationComposerActionHandler>) {
        let state = viewModel.state
        let citedKeys = Set(state.sources.map({ $0.key }))
        let components = text.components(separatedBy: .whitespaces).filter({ !$0.isEmpty })
        var results: [State.SearchResult] = []

        do {
            if components.isEmpty {
                // Before anything is typed, offer the items the composer was opened with, then recently read ones.
                var keys = state.suggestedKeys.filter({ !citedKeys.contains($0) })
                let recent = try dbStorage.perform(request: ReadCitableItemsDbRequest(libraryId: state.libraryId, searchComponents: [], recentlyRead: true), on: .main)
                for item in recent.prefix(Self.recentlyReadLimit + keys.count) where !citedKeys.contains(item.key) && !keys.contains(item.key) {
                    keys.append(item.key)
                }
                for key in keys.prefix(Self.recentlyReadLimit + state.suggestedKeys.count) {
                    guard let item = try? dbStorage.perform(request: ReadItemDbRequest(libraryId: state.libraryId, key: key), on: .main), item.parent == nil else { continue }
                    results.append(searchResult(for: item))
                }
            } else {
                let items = try dbStorage.perform(request: ReadCitableItemsDbRequest(libraryId: state.libraryId, searchComponents: components, recentlyRead: false), on: .main)
                for item in items where !citedKeys.contains(item.key) {
                    results.append(searchResult(for: item))
                    if results.count == Self.searchLimit {
                        break
                    }
                }
            }
        } catch let error {
            DDLogError("CitationComposerActionHandler: can't search items - \(error)")
        }

        update(viewModel: viewModel) { state in
            state.searchText = text
            state.searchResults = results
            state.changes = .searchResults
        }
    }

    // MARK: - Annotations

    private func loadAnnotations(in viewModel: ViewModel<CitationComposerActionHandler>) {
        guard let source = viewModel.state.annotationsSource else { return }
        var annotations: [State.Annotation] = []
        do {
            let items = try dbStorage.perform(request: ReadQuotableAnnotationsDbRequest(attachmentKey: source.attachmentKey, libraryId: viewModel.state.libraryId), on: .main)
            for item in items {
                let text = item.fields.filter(.key(FieldKeys.Item.Annotation.text)).first?.value ?? ""
                guard !text.isEmpty else { continue }
                annotations.append(State.Annotation(
                    key: item.key,
                    text: text,
                    comment: item.fields.filter(.key(FieldKeys.Item.Annotation.comment)).first?.value ?? "",
                    pageLabel: item.fields.filter(.key(FieldKeys.Item.Annotation.pageLabel)).first?.value ?? "",
                    color: item.fields.filter(.key(FieldKeys.Item.Annotation.color)).first?.value ?? ""
                ))
            }
        } catch let error {
            DDLogError("CitationComposerActionHandler: can't read annotations - \(error)")
        }
        update(viewModel: viewModel) { state in
            state.annotations = annotations
            state.changes = .annotations
        }
    }

    // MARK: - Session and preview

    /// Keys the session needs: the cited sources and the item whose annotations can be quoted.
    private func sessionKeys(for state: State) -> [String] {
        var keys = state.sources.map({ $0.key })
        if let parentKey = state.annotationsSource?.parentKey, !keys.contains(parentKey) {
            keys.append(parentKey)
        }
        return keys
    }

    private func syncSession(in viewModel: ViewModel<CitationComposerActionHandler>) {
        guard !isUpdatingSession else { return }
        let keys = sessionKeys(for: viewModel.state)
        guard !keys.isEmpty else {
            renderPreview(in: viewModel)
            return
        }

        let single: Single<CitationController.Session>
        if let session = viewModel.state.session {
            guard Set(session.itemIds) != Set(keys) else {
                renderPreview(in: viewModel)
                return
            }
            single = citationController.updateSession(session, itemIds: keys)
        } else {
            guard let webView else { return }
            let state = viewModel.state
            single = citationController.startSession(for: keys, libraryId: state.libraryId, styleId: state.styleId, localeId: state.localeId, webView: webView)
        }

        isUpdatingSession = true
        single
            .subscribe(
                onSuccess: { [weak self, weak viewModel] session in
                    guard let self, let viewModel else { return }
                    isUpdatingSession = false
                    let isNew = viewModel.state.session == nil
                    update(viewModel: viewModel) { state in
                        state.session = session
                        state.changes = isNew ? .webViewLoaded : []
                    }
                    // Sources may have changed while the session was updated
                    syncSession(in: viewModel)
                },
                onFailure: { [weak self, weak viewModel] error in
                    DDLogError("CitationComposerActionHandler: can't start citation session - \(error)")
                    guard let self, let viewModel else { return }
                    isUpdatingSession = false
                    update(viewModel: viewModel) { state in
                        if let error = error as? CitationController.Error, error == .styleOrLocaleMissing {
                            state.error = .styleMissing
                        } else {
                            state.error = .cantPreloadWebView
                        }
                    }
                }
            )
            .disposed(by: disposeBag)
    }

    private func renderPreview(in viewModel: ViewModel<CitationComposerActionHandler>) {
        guard !isUpdatingSession, let session = viewModel.state.session else { return }
        let items = viewModel.state.sources.map({ $0.item })
        guard !items.isEmpty else {
            update(viewModel: viewModel) { state in
                state.preview = nil
                state.changes = .preview
            }
            return
        }
        citationController.citation(for: session, items: items, keepSorted: viewModel.state.keepSorted, format: .html(wrapped: false), showInWebView: true)
            .subscribe(onSuccess: { [weak viewModel] preview in
                guard let viewModel, viewModel.state.sources.map({ $0.item }) == items else { return }
                self.update(viewModel: viewModel) { state in
                    state.preview = preview
                    state.changes = .preview
                }
            })
            .disposed(by: disposeBag)
    }

    // MARK: - Copying

    private func copyCitation(in viewModel: ViewModel<CitationComposerActionHandler>) {
        guard let session = viewModel.state.session, let preview = viewModel.state.preview else { return }
        let wrappedHTML = CitationController.Format.html(wrapped: true).formatted(result: preview)
        if viewModel.state.exportAsHtml {
            UIPasteboard.general.copy(html: wrappedHTML, plainText: preview)
            update(viewModel: viewModel) { state in
                state.changes = .copied
            }
            return
        }

        update(viewModel: viewModel) { state in
            state.isWorking = true
            state.changes = .working
        }
        citationController.citation(for: session, items: viewModel.state.sources.map({ $0.item }), keepSorted: viewModel.state.keepSorted, format: .text, showInWebView: false)
            .subscribe(
                onSuccess: { [weak self, weak viewModel] text in
                    UIPasteboard.general.copy(html: wrappedHTML, plainText: text)
                    guard let self, let viewModel else { return }
                    update(viewModel: viewModel) { state in
                        state.isWorking = false
                        state.changes = [.working, .copied]
                    }
                },
                onFailure: { [weak self, weak viewModel] error in
                    DDLogError("CitationComposerActionHandler: can't copy citation - \(error)")
                    guard let self, let viewModel else { return }
                    update(viewModel: viewModel) { state in
                        state.isWorking = false
                        state.changes = .working
                    }
                }
            )
            .disposed(by: disposeBag)
    }

    /// Copies the selected annotations in document order, each as a quotation with its citation and the annotation's comment.
    private func copyAnnotations(in viewModel: ViewModel<CitationComposerActionHandler>) {
        let state = viewModel.state
        guard let session = state.session, let parentKey = state.annotationsSource?.parentKey else { return }
        let annotations = state.annotations.filter({ state.selectedAnnotationKeys.contains($0.key) })
        guard !annotations.isEmpty else { return }

        update(viewModel: viewModel) { state in
            state.isWorking = true
            state.changes = .working
        }

        let citationController = citationController
        let quotations = annotations.map { annotation -> Observable<(String, String)> in
            let item = CitationController.CitedItem(key: parentKey, locator: annotation.pageLabel)
            let html = citationController.citation(for: session, items: [item], keepSorted: true, format: .html(wrapped: false), showInWebView: false)
            let text = citationController.citation(for: session, items: [item], keepSorted: true, format: .text, showInWebView: false)
            return Single.zip(html, text).map { html, text in
                let comment = annotation.comment.trimmingCharacters(in: .whitespacesAndNewlines)
                var htmlQuotation = CitationController.quotation(text: annotation.text, citation: html, isNoteStyle: session.isNoteStyle, format: .html(wrapped: false))
                var textQuotation = CitationController.quotation(text: annotation.text, citation: text, isNoteStyle: session.isNoteStyle, format: .text)
                if !comment.isEmpty {
                    htmlQuotation += " " + comment.htmlEscaped
                    textQuotation += " " + comment
                }
                return ("<p>\(htmlQuotation)</p>", textQuotation)
            }
            .asObservable()
        }

        Observable.concat(quotations)
            .toArray()
            .subscribe(
                onSuccess: { [weak self, weak viewModel] quotations in
                    let html = CitationController.Format.html(wrapped: true).formatted(result: quotations.map({ $0.0 }).joined(separator: "\n"))
                    UIPasteboard.general.copy(html: html, plainText: quotations.map({ $0.1 }).joined(separator: "\n\n"))
                    guard let self, let viewModel else { return }
                    update(viewModel: viewModel) { state in
                        state.isWorking = false
                        state.changes = [.working, .copied]
                    }
                },
                onFailure: { [weak self, weak viewModel] error in
                    DDLogError("CitationComposerActionHandler: can't copy annotations - \(error)")
                    guard let self, let viewModel else { return }
                    update(viewModel: viewModel) { state in
                        state.isWorking = false
                        state.changes = .working
                    }
                }
            )
            .disposed(by: disposeBag)
    }
}

/// Regular top-level items of a library which can be cited, matching a search or recently read.
private struct ReadCitableItemsDbRequest: DbResponseRequest {
    typealias Response = Results<RItem>

    let libraryId: LibraryIdentifier
    let searchComponents: [String]
    let recentlyRead: Bool

    var needsWrite: Bool { return false }

    func process(in database: Realm) throws -> Results<RItem> {
        var results = database.objects(RItem.self)
            .filter(.library(with: libraryId))
            .filter(.deleted(false))
            .filter(.item(notTypeIn: CitationController.invalidItemTypes))
            .filter(.item(notTypeIn: [ItemTypes.annotation]))
            .filter("parent = nil")
        let keys = [FieldKeys.Item.date, FieldKeys.Item.doi]
        for component in searchComponents {
            // Title, creators, year and DOI, like desktop's citation dialog, rather than every field: abstracts match too much
            results = results.filter(
                """
                sortTitle CONTAINS[c] %@ OR ANY creators.name CONTAINS[c] %@ OR ANY creators.lastName CONTAINS[c] %@ OR ANY creators.firstName CONTAINS[c] %@ \
                OR SUBQUERY(fields, $field, ($field.key IN %@ OR $field.baseKey IN %@) AND $field.value CONTAINS[c] %@).@count > 0
                """,
                component, component, component, component, keys, keys, component
            )
        }
        if recentlyRead {
            return results.filter("effectiveLastRead != nil").sorted(byKeyPath: "effectiveLastRead", ascending: false)
        }
        return results.sorted(byKeyPath: "sortTitle", ascending: true)
    }
}

/// Highlights and underlines of a document, in document order, including ones not synced yet.
private struct ReadQuotableAnnotationsDbRequest: DbResponseRequest {
    typealias Response = Results<RItem>

    let attachmentKey: String
    let libraryId: LibraryIdentifier

    var needsWrite: Bool { return false }

    func process(in database: Realm) throws -> Results<RItem> {
        return database.objects(RItem.self)
            .filter(.parent(attachmentKey, in: libraryId))
            .filter(.deleted(false))
            .filter("rawType == %@ AND annotationType IN %@", ItemTypes.annotation, [AnnotationType.highlight.rawValue, AnnotationType.underline.rawValue])
            .sorted(byKeyPath: "annotationSortIndex", ascending: true)
    }
}
