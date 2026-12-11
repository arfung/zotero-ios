//
//  NoteEditorViewController.swift
//  Zotero
//
//  Created by Michal Rentka on 07/10/2019.
//  Copyright © 2019 Corporation for Digital Scholarship. All rights reserved.
//

import SafariServices
import UIKit
import WebKit

import CocoaLumberjackSwift
import RxSwift

final class NoteEditorViewController: UIViewController {
    fileprivate enum JSHandlers: String, CaseIterable {
        case messageHandler
        case logHandler
    }

    @IBOutlet private weak var webView: WKWebView!
    @IBOutlet private weak var tagsContainer: UIView!
    @IBOutlet private weak var tagsTitleLabel: UILabel!
    @IBOutlet private weak var tagsLabel: UILabel!

    private unowned let htmlAttributedStringConverter: HtmlAttributedStringConverter
    private unowned let dbStorage: DbStorage
    private unowned let fileStorage: FileStorage
    private unowned let uriConverter: ZoteroURIConverter
    let viewModel: ViewModel<NoteEditorActionHandler>
    private let disposeBag: DisposeBag

    private var debounceDisposeBag: DisposeBag?
    weak var coordinatorDelegate: NoteEditorCoordinatorDelegate?

    init(
        viewModel: ViewModel<NoteEditorActionHandler>,
        htmlAttributedStringConverter: HtmlAttributedStringConverter,
        dbStorage: DbStorage,
        fileStorage: FileStorage,
        uriConverter: ZoteroURIConverter
    ) {
        self.viewModel = viewModel
        self.htmlAttributedStringConverter = htmlAttributedStringConverter
        self.dbStorage = dbStorage
        self.fileStorage = fileStorage
        self.uriConverter = uriConverter
        disposeBag = DisposeBag()
        super.init(nibName: "NoteEditorViewController", bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        switch viewModel.state.kind {
        case .edit(let key), .readOnly(let key):
            let openItem = OpenItem(kind: .note(libraryId: viewModel.state.library.identifier, key: key), userIndex: 0)
            set(userActivity: .contentActivity(with: [openItem], libraryId: viewModel.state.library.identifier, collectionId: Defaults.shared.selectedCollectionId)
                .set(title: viewModel.state.title)
            )

        case.itemCreation, .standaloneCreation:
            break
        }

        if let parentTitleData = viewModel.state.parentTitleData {
            navigationItem.titleView = NoteEditorTitleView(type: parentTitleData.type, title: htmlAttributedStringConverter.convert(text: parentTitleData.title).string)
        }

        setupNavbarItems(isClosing: false)
        setupWebView()
        update(tags: viewModel.state.tags)

        viewModel.stateObservable
            .subscribe(onNext: { [weak self] state in
                guard let self else { return }
                process(state: state)
            })
            .disposed(by: disposeBag)

        func setupWebView() {
            webView.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor).isActive = true
            webView.scrollView.isScrollEnabled = false

            for handler in JSHandlers.allCases {
                webView.configuration.userContentController.add(self, name: handler.rawValue)
            }

            guard let url = Bundle.main.url(forResource: "editor", withExtension: "html", subdirectory: "Bundled/note_editor") else {
                DDLogError("NoteEditorViewController: editor source not found")
                return
            }
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
    }

    // MARK: - Actions

    private func setupNavbarItems(isClosing: Bool) {
        if isClosing {
            navigationItem.rightBarButtonItem = .activityIndicator(color: .gray)
            return
        }

        let done = UIBarButtonItem(title: L10n.done, style: .done, target: nil, action: nil)
        done.rx
            .tap
            .subscribe(onNext: { [weak self] _ in
                guard let self else { return }
                closeAndSaveIfNeeded(controller: self)
            })
            .disposed(by: disposeBag)
        navigationItem.rightBarButtonItem = done

        func closeAndSaveIfNeeded(controller: NoteEditorViewController) {
            if controller.debounceDisposeBag == nil {
                controller.close()
                return
            }

            controller.debounceDisposeBag = nil
            controller.viewModel.process(action: .saveBeforeClosing)
        }
    }

    private func close() {
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
        navigationController?.presentingViewController?.dismiss(animated: true, completion: nil)
    }

    func process(state: NoteEditorState) {
        if state.changes.contains(.saved) && state.isClosing {
            close()
        }

        if state.changes.contains(.tags) {
            update(tags: state.tags)
        }

        if state.changes.contains(.shouldSave) {
            debounceSave()
        }
        if state.changes.contains(.kind) || state.changes.contains(.title) {
            switch state.kind {
            case .edit(let key), .readOnly(let key):
                let openItem = OpenItem(kind: .note(libraryId: state.library.identifier, key: key), userIndex: 0)
                set(userActivity: .contentActivity(with: [openItem], libraryId: state.library.identifier, collectionId: Defaults.shared.selectedCollectionId)
                    .set(title: state.title)
                )

            case.itemCreation, .standaloneCreation:
                break
            }
        }

        if state.changes.contains(.closing) {
            setupNavbarItems(isClosing: state.isClosing)
        }

        if !state.createdImages.isEmpty {
            let webViewCalls = state.createdImages.map({
                let encodedData = WebViewEncoder.encodeAsJSONForJavascript(["nodeID": $0.nodeId, "attachmentKey": $0.key])
                return webView.call(javascript: "attachImportedImage(\(encodedData));").asObservable()
            })
            Observable.concat(webViewCalls).subscribe().disposed(by: disposeBag)
        }

        if let resource = state.downloadedResource {
            let encodedData = WebViewEncoder.encodeAsJSONForJavascript(["id": resource.identifier, "data": resource.data])
            webView.call(javascript: "notifySubscription(\(encodedData));").subscribe().disposed(by: disposeBag)
        }

        if state.changes.contains(.kind) || state.changes.contains(.title) {
            switch state.kind {
            case .edit(let key), .readOnly(let key):
                let openItem = OpenItem(kind: .note(libraryId: state.library.identifier, key: key), userIndex: 0)
                set(userActivity: .contentActivity(with: [openItem], libraryId: state.library.identifier, collectionId: Defaults.shared.selectedCollectionId)
                    .set(title: state.title)
                )

            case.itemCreation, .standaloneCreation:
                break
            }
        }

        if let error = state.error {
            coordinatorDelegate?.show(error: error, isClosing: state.changes.contains(.closing))
        }

        func debounceSave() {
            debounceDisposeBag = DisposeBag()
            Single<Int>.timer(.seconds(1), scheduler: MainScheduler.instance)
                .subscribe(onSuccess: { [weak self] _ in
                    guard let self else { return }
                    viewModel.process(action: .save)
                    debounceDisposeBag = nil
                })
                .disposed(by: debounceDisposeBag!)
        }
    }

    private func perform(action: String, data: [String: Any]) {
        switch action {
        case "initialized":
            let data = WebViewEncoder.encodeAsJSONForJavascript([
                "value": viewModel.state.text,
                "readOnly": viewModel.state.kind.readOnly,
                "showIndentButtons": traitCollection.userInterfaceIdiom == .phone
            ])
            webView.call(javascript: "start(\(data));").subscribe().disposed(by: disposeBag)

        case "readerInitialized":
            DDLogInfo("NoteEditorViewController: reader initialized")

        case "update":
            guard let value = data["value"] as? String else { return }
            viewModel.process(action: .setText(value))

        case "openURL":
            guard let urlString = data["url"] as? String, let url = URL(string: urlString) else { return }
            coordinatorDelegate?.show(url: url)

        case "subscribe":
            guard let subscription = data["subscription"] as? [String: Any] else { return }
            viewModel.process(action: .loadResource(subscription))

        case "unsubscribe":
            viewModel.process(action: .deleteResource(data))

        case "importImages":
            viewModel.process(action: .importImages(data))

        case "openAnnotation":
            guard
                let uri = data["attachmentURI"] as? String,
                let (key, libraryId) = uriConverter.convert(uri: uri),
                let position = data["position"] as? [String: Any],
                let rawRects = position["rects"] as? [[Double]],
                let pageIndex = position["pageIndex"] as? Int
            else { return }
            let rects = rawRects.compactMap({ doubles -> CGRect? in
                guard doubles.count == 4 else { return nil }
                return CGRect(x: doubles[0], y: doubles[1], width: doubles[2] - doubles[0], height: doubles[3] - doubles[1])
            })
            let preview = AnnotationPreview(parentKey: key, libraryId: libraryId, pageIndex: pageIndex, rects: rects)
            coordinatorDelegate?.showPdf(withPreview: preview)

        case "openCitationPage":
            guard let citation = data["citation"] as? [String: Any], let metadata = parseCitation(from: citation) else { return }
            coordinatorDelegate?.showPdf(withCitation: metadata)

        case "showCitationItem":
            guard let citation = data["citation"] as? [String: Any], let metadata = parseCitation(from: citation) else { return }
            coordinatorDelegate?.showItemDetail(withCitation: metadata)

        case "openCitationPopup":
            guard let nodeId = data["nodeID"] else { return }
            openCitationComposer(nodeId: nodeId, citation: data["citation"] as? [String: Any])

        default:
            DDLogWarn("NoteEditorViewController JS: unknown action \(action); \(data)")
        }

        func parseCitation(from data: [String: Any]) -> CitationMetadata? {
            guard
                let rawItems = data["citationItems"] as? [[String: Any]],
                let rawItem = rawItems.first,
                let uris = rawItem["uris"] as? [String],
                let uri = uris.first,
                let (key, libraryId) = uriConverter.convert(uri: uri),
                let locator = (rawItem["locator"] as? String).flatMap(Int.init),
                let item = try? dbStorage.perform(request: ReadItemDbRequest(libraryId: libraryId, key: key), on: .main),
                let attachment = AttachmentCreator.mainAttachment(for: item, fileStorage: fileStorage, urlDetector: nil)
            else { return nil }
            return CitationMetadata(attachmentKey: attachment.key, parentKey: key, libraryId: libraryId, locator: locator)
        }
    }

    /// Answers the editor's Insert Citation and Edit Citation with the citation composer, then sets the citation of the node,
    /// in the format desktop Zotero uses, or removes a new node when the composer is cancelled.
    private func openCitationComposer(nodeId: Any, citation: [String: Any]?) {
        let libraryId = viewModel.state.library.identifier
        let rawItems = (citation?["citationItems"] as? [[String: Any]]) ?? []
        var sources: [CitationController.CitedItem] = []
        for rawItem in rawItems {
            guard
                let uri = (rawItem["uris"] as? [String])?.first,
                let (key, itemLibraryId) = uriConverter.convert(uri: uri),
                itemLibraryId == libraryId,
                (try? dbStorage.perform(request: ReadItemDbRequest(libraryId: libraryId, key: key), on: .main)) != nil
            else {
                let controller = UIAlertController(title: L10n.error, message: L10n.Citation.Composer.missingItems, preferredStyle: .alert)
                controller.addAction(UIAlertAction(title: L10n.ok, style: .cancel))
                present(controller, animated: true)
                return
            }
            let locator = (rawItem["locator"] as? String) ?? (rawItem["locator"] as? Int).flatMap({ "\($0)" }) ?? ""
            sources.append(
                CitationController.CitedItem(
                    key: key,
                    label: (rawItem["label"] as? String) ?? CitationController.CitedItem.locatorLabels[0],
                    locator: locator,
                    prefix: (rawItem["prefix"] as? String) ?? "",
                    suffix: (rawItem["suffix"] as? String) ?? "",
                    omitAuthor: (rawItem["suppress-author"] as? Bool) ?? false
                )
            )
        }
        let isNew = sources.isEmpty

        coordinatorDelegate?.showCitationComposer(
            sources: sources,
            libraryId: libraryId,
            suggestedKeys: suggestedCitationKeys(),
            inserted: { [weak self] insertion in
                self?.setCitation(nodeId: nodeId, items: insertion.items, cslItems: insertion.cslItems, properties: citation?["properties"] as? [String: Any])
            },
            cancelled: { [weak self] in
                guard isNew else { return }
                self?.setCitation(nodeId: nodeId, items: [], cslItems: [:], properties: nil)
            }
        )

        func suggestedCitationKeys() -> [String] {
            switch viewModel.state.kind {
            case .itemCreation(let parentKey):
                return [parentKey]

            case .edit(let key), .readOnly(let key):
                guard let parentKey = (try? dbStorage.perform(request: ReadItemDbRequest(libraryId: libraryId, key: key), on: .main))?.parent?.key else { return [] }
                return [parentKey]

            case .standaloneCreation:
                return []
            }
        }
    }

    private func setCitation(nodeId: Any, items: [CitationController.CitedItem], cslItems: [String: [String: Any]], properties: [String: Any]?) {
        let libraryId = viewModel.state.library.identifier
        let citationItems: [[String: Any]] = items.map { item in
            let uri = uriConverter.uri(for: item.key, libraryId: libraryId)
            var data: [String: Any] = ["uris": [uri]]
            if var itemData = cslItems[item.key] {
                // Desktop identifies the item data by the item's URI
                itemData["id"] = uri
                data["itemData"] = itemData
            }
            let locator = item.locator.trimmingCharacters(in: .whitespaces)
            if !locator.isEmpty {
                data["locator"] = locator
                data["label"] = item.label
            }
            if !item.prefix.isEmpty {
                data["prefix"] = item.prefix
            }
            if !item.suffix.isEmpty {
                data["suffix"] = item.suffix
            }
            if item.omitAuthor {
                data["suppress-author"] = true
            }
            return data
        }
        let citation: [String: Any] = ["citationItems": citationItems, "properties": properties ?? [:]]
        let encodedData = WebViewEncoder.encodeAsJSONForJavascript(["nodeID": nodeId, "citation": citation])
        webView.call(javascript: "setCitation(\(encodedData));").subscribe().disposed(by: disposeBag)
    }

    private func update(tags: [Tag]) {
        let attributedString = NSMutableAttributedString()

        for (idx, tag) in tags.enumerated() {
            let (color, type) = TagColorGenerator.uiColor(for: tag.color)
            let textColor = UIColor.label

            switch type {
            case .border:
                attributedString.append(NSAttributedString(string: tag.name, attributes: [.foregroundColor: textColor]))

            case .filled:
                attributedString.append(NSAttributedString(string: tag.name, attributes: [.foregroundColor: color]))
            }

            if idx != tags.count - 1 {
                attributedString.append(NSAttributedString(string: ", ", attributes: [.foregroundColor: textColor]))
            }
        }

        attributedString.addAttribute(.font, value: UIFont.preferredFont(forTextStyle: .body), range: NSRange(location: 0, length: attributedString.length))
        tagsLabel.attributedText = attributedString
    }

    @IBAction private func changeTags() {
        guard !viewModel.state.kind.readOnly else { return }
        let selected = Set(viewModel.state.tags.map({ $0.name }))
        coordinatorDelegate?.showTagPicker(libraryId: viewModel.state.library.identifier, selected: selected, picked: { [weak self] tags in
            self?.viewModel.process(action: .setTags(tags))
        })
    }
}

extension NoteEditorViewController: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let handler = JSHandlers(rawValue: message.name) else {
            DDLogWarn("NoteEditorViewController: unknown js handler \(message.name); \(message.body)")
            return
        }

        switch handler {
        case .logHandler:
            guard let body = message.body as? String else { return }
            DDLogInfo("NoteEditorViewController JS: \(body)")

        case .messageHandler:
            guard let body = message.body as? [String: Any], let action = body["action"] as? String else {
                DDLogError("NoteEditorViewController JS: unknown message \(message.body)")
                return
            }
            perform(action: action, data: body)
        }
    }
}
