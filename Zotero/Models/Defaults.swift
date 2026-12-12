//
//  UserDefaults.swift
//  Zotero
//
//  Created by Michal Rentka on 18/11/2019.
//  Copyright © 2019 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

final class Defaults {
    static let shared = Defaults()
    /// Desktop's default Quick Copy and bibliography style. The old default, `chicago-note-bibliography`, was renamed to this.
    static let defaultStyleId = "http://www.zotero.org/styles/chicago-shortened-notes-bibliography"

    static let jsonEncoder = JSONEncoder()
    static let jsonDecoder = JSONDecoder()

    // MARK: - Session

    @UserDefault(key: "username", defaultValue: "")
    var username: String

    @UserDefault(key: "displayName", defaultValue: "")
    var displayName: String

    @UserDefault(key: "userid", defaultValue: 0)
    var userId: Int

    @OptionalUserDefault(key: "sessionId")
    var sessionId: String?

    @UserDefault(key: "didUpdateKeychainAccessibility", defaultValue: false)
    var didUpdateKeychainAccessibility: Bool

    // MARK: - WebDav Session

    @UserDefault(key: "webDavEnabled", defaultValue: false)
    var webDavEnabled: Bool

    @UserDefault(key: "webDavVerified", defaultValue: false)
    var webDavVerified: Bool

    @CodableUserDefault(key: "webDavScheme", defaultValue: .https, encoder: Defaults.jsonEncoder, decoder: Defaults.jsonDecoder)
    var webDavScheme: WebDavScheme

    @OptionalUserDefault(key: "webDavUsername")
    var webDavUsername: String?

    @OptionalUserDefault(key: "webDavUrl")
    var webDavUrl: String?

    // MARK: - Settings

    @UserDefault(key: "ShareExtensionIncludeTags", defaultValue: true)
    var shareExtensionIncludeTags: Bool

    @UserDefault(key: "ShareExtensionIncludeAttachment", defaultValue: true)
    var shareExtensionIncludeAttachment: Bool

    @UserDefault(key: "ShareExtensionSaveSnapshot", defaultValue: true)
    var shareExtensionSaveSnapshot: Bool

    @UserDefault(key: "ShareExtensionSnapshotRemovesOverlays", defaultValue: true)
    var shareExtensionSnapshotRemovesOverlays: Bool

    @UserDefault(key: "ShowSubcollectionItems", defaultValue: false, defaults: .standard, didChangeNotificationName: .showSubcollectionItemsChanged)
    var showSubcollectionItems: Bool

    /// Whether items of the user's libraries can be found in Spotlight search.
    @UserDefault(key: "ShowItemsInSpotlight", defaultValue: true, defaults: .standard, didChangeNotificationName: .showItemsInSpotlightChanged)
    var showItemsInSpotlight: Bool

    /// Whether the item pane beside the items list is hidden, where there's room for it.
    @UserDefault(key: "ItemPaneHidden", defaultValue: false, defaults: .standard)
    var itemPaneHidden: Bool

    @UserDefault(key: "ShowCollectionItemCounts", defaultValue: true, defaults: .standard)
    var showCollectionItemCounts: Bool

    @UserDefault(key: "AutoRecognizeFiles", defaultValue: true, defaults: .standard)
    var autoRecognizeFiles: Bool

    @UserDefault(key: "OpenLinksInExternalBrowser", defaultValue: false, defaults: .standard)
    var openLinksInExternalBrowser: Bool

    @UserDefault(key: "QuickCopyStyleId", defaultValue: Defaults.defaultStyleId, defaults: .standard)
    var quickCopyStyleId: String

    // Proper default value is set up in AppDelegate.setupExportDefaults().
    @UserDefault(key: "QuickCopyLocaleId", defaultValue: "en-US", defaults: .standard)
    var quickCopyLocaleId: String

    @UserDefault(key: "QuickCopyAsHtml", defaultValue: false, defaults: .standard)
    var quickCopyAsHtml: Bool

    @UserDefault(key: "TrashAutoEmptyDayThreshold", defaultValue: 30, defaults: .standard)
    var trashAutoEmptyThreshold: Int

    @UserDefault(key: "TrashLastAutoEmptyDate", defaultValue: .distantPast, defaults: .standard)
    var trashLastAutoEmptyDate: Date

    // MARK: - Selection

    @CodableUserDefault(key: "SelectedRawLibraryKey", defaultValue: LibraryIdentifier.custom(.myLibrary), encoder: Defaults.jsonEncoder, decoder: Defaults.jsonDecoder)
    var selectedLibraryId: LibraryIdentifier

    @CodableUserDefault(key: "SelectedRawCollectionKey", defaultValue: CollectionIdentifier.custom(.all), encoder: Defaults.jsonEncoder, decoder: Defaults.jsonDecoder)
    var selectedCollectionId: CollectionIdentifier

    #if MAINAPP
    // MARK: - Items Settings
    
    @CodableUserDefault(key: "RawItemsSortType", defaultValue: ItemsSortType.default, encoder: Defaults.jsonEncoder, decoder: Defaults.jsonDecoder, defaults: .standard)
    var itemsSortType: ItemsSortType

    // MARK: - Item Detail

    @CodableUserDefault(key: "LastUsedCreatorNamePresentation", defaultValue: .separate, encoder: Defaults.jsonEncoder, decoder: Defaults.jsonDecoder)
    var creatorNamePresentation: ItemDetailState.Creator.NamePresentation

    // MARK: - PDF Settings

    @UserDefault(key: "PdfReaderLineWidth", defaultValue: 2)
    var activeLineWidth: Float

    @UserDefault(key: "PdfReaderEraserSize", defaultValue: 10)
    var activeEraserSize: Float

    @UserDefault(key: "PdfReaderFontSize", defaultValue: 12)
    var activeFontSize: Float

    @UserDefault(key: "PDFReaderState.highlightColor", defaultValue: AnnotationsConfig.defaultActiveColor)
    var highlightColorHex: String

    @UserDefault(key: "PDFReaderState.noteColor", defaultValue: AnnotationsConfig.defaultActiveColor)
    var noteColorHex: String

    @UserDefault(key: "PDFReaderState.squareColor", defaultValue: AnnotationsConfig.defaultActiveColor)
    var squareColorHex: String

    @UserDefault(key: "PDFReaderState.inkColor", defaultValue: AnnotationsConfig.defaultActiveColor)
    var inkColorHex: String

    @UserDefault(key: "PDFReaderState.underlineColor", defaultValue: AnnotationsConfig.defaultActiveColor)
    var underlineColorHex: String

    @UserDefault(key: "PDFReaderState.textColor", defaultValue: AnnotationsConfig.defaultActiveColor)
    var textColorHex: String

    @CodableUserDefault(key: "PDFReaderSettings", defaultValue: PDFSettings.default, encoder: Defaults.jsonEncoder, decoder: Defaults.jsonDecoder, defaults: .standard)
    var pdfSettings: PDFSettings

    @CodableUserDefault(
        key: "PDFReaderAnnotationTools",
        defaultValue: [
            AnnotationToolButton(type: .highlight, isVisible: true),
            AnnotationToolButton(type: .underline, isVisible: true),
            AnnotationToolButton(type: .note, isVisible: true),
            AnnotationToolButton(type: .freeText, isVisible: true),
            AnnotationToolButton(type: .image, isVisible: true),
            AnnotationToolButton(type: .ink, isVisible: true),
            AnnotationToolButton(type: .eraser, isVisible: true)
        ],
        encoder: Defaults.jsonEncoder,
        decoder: Defaults.jsonDecoder,
        defaults: .standard
    )
    var pdfAnnotationTools: [AnnotationToolButton]

    // MARK: - HTML / Epub Settings

    /// Width the person gave the reader sidebar by dragging its edge. 0 while they haven't.
    @UserDefault(key: "ReaderSidebarWidth", defaultValue: 0)
    var readerSidebarWidth: Double

    @CodableUserDefault(key: "HtmlEpubReaderSettings", defaultValue: HtmlEpubSettings.default, encoder: Defaults.jsonEncoder, decoder: Defaults.jsonDecoder, defaults: .standard)
    var htmlEpubSettings: HtmlEpubSettings

    @CodableUserDefault(
        key: "HtmlEpubReaderAnnotationTools",
        defaultValue: [AnnotationToolButton(type: .highlight, isVisible: true), AnnotationToolButton(type: .underline, isVisible: true), AnnotationToolButton(type: .note, isVisible: true)],
        encoder: Defaults.jsonEncoder,
        decoder: Defaults.jsonDecoder,
        defaults: .standard
    )
    var htmlEpubAnnotationTools: [AnnotationToolButton]

    // MARK: - Speech
    
    @UserDefault(key: "SpeechDefaultLocalVoiceForLanguage", defaultValue: [:])
    var defaultLocalVoiceForLanguage: [String: String]

    @CodableUserDefault(key: "SpeechDefaultStandardRemoteVoiceForLanguage", defaultValue: [:], encoder: Defaults.jsonEncoder, decoder: Defaults.jsonDecoder)
    var defaultStandardRemoteVoiceForLanguage: [String: RemoteVoice]

    @CodableUserDefault(key: "SpeechDefaultPremiumRemoteVoiceForLanguage", defaultValue: [:], encoder: Defaults.jsonEncoder, decoder: Defaults.jsonDecoder)
    var defaultPremiumRemoteVoiceForLanguage: [String: RemoteVoice]

    @CodableUserDefault(key: "SpeechRemoteVoiceTier", defaultValue: nil, encoder: Defaults.jsonEncoder, decoder: Defaults.jsonDecoder)
    var remoteVoiceTier: RemoteVoice.Tier?

    @UserDefault(key: "ReadAloudSpeechRate", defaultValue: 1)
    var speechRate: Float

    @UserDefault(key: "DidShowReadAloudOnboarding", defaultValue: false)
    var didShowReadAloudOnboarding: Bool

    #endif

    // MARK: - Citation / Bibliography Export

    @UserDefault(key: "exportStyleId", defaultValue: Defaults.defaultStyleId, defaults: .standard)
    var exportStyleId: String

    // Proper default value is set up in AppDelegate.setupExportDefaults().
    @UserDefault(key: "exportLocaleId", defaultValue: "en-US", defaults: .standard)
    var exportLocaleId: String

    /// Desktop: `export.citePaperJournalArticleURL`. When off, citations of journal, magazine and newspaper articles with pages omit the URL.
    @UserDefault(key: "CiteIncludePaperArticleURLs", defaultValue: false, defaults: .standard)
    var citeIncludePaperArticleURLs: Bool

    /// Desktop applies `cite.automaticJournalAbbreviations` only to word-processor documents; its Quick Copy and Create Bibliography
    /// never abbreviate. Off by default so output matches desktop; on, it supplies abbreviated journal titles to styles that use them.
    @UserDefault(key: "CiteAutomaticJournalAbbreviations", defaultValue: false, defaults: .standard)
    var citeAutomaticJournalAbbreviations: Bool

    #if MAINAPP
    @CodableUserDefault(key: "ExportOutputMode", defaultValue: .bibliography, encoder: Defaults.jsonEncoder, decoder: Defaults.jsonDecoder)
    var exportOutputMode: CitationBibliographyExportState.OutputMode

    /// Styles last used in the bibliography sheet, most recent first. Its Style menu offers them before "More Styles…".
    @UserDefault(key: "RecentExportStyleIds", defaultValue: [], defaults: .standard)
    var recentExportStyleIds: [String]

    /// Desktop: `export.lastTranslator`. The format last used in the Export sheet for items.
    @UserDefault(key: "ExportLastTranslatorId", defaultValue: ExportFormat.zoteroRdfId, defaults: .standard)
    var exportLastTranslatorId: String

    /// Desktop: `export.lastNoteTranslator`. The format last used in the Export sheet for notes alone.
    @UserDefault(key: "ExportLastNoteTranslatorId", defaultValue: ExportFormat.noteMarkdownId, defaults: .standard)
    var exportLastNoteTranslatorId: String

    /// Desktop: `export.translatorSettings`. The Export sheet's last options for items, as JSON.
    @UserDefault(key: "ExportTranslatorSettings", defaultValue: "", defaults: .standard)
    var exportTranslatorSettings: String

    /// Desktop: `export.noteTranslatorSettings`. The Export sheet's last options for notes alone, as JSON.
    @UserDefault(key: "ExportNoteTranslatorSettings", defaultValue: "", defaults: .standard)
    var exportNoteTranslatorSettings: String

    /// Formats last used in the Export sheet, most recent first.
    @UserDefault(key: "RecentExportTranslatorIds", defaultValue: [], defaults: .standard)
    var recentExportTranslatorIds: [String]
    #endif

    /// Desktop: `export.quickCopy.setting` in `export=` mode. When set, Copy uses this export format (e.g. BibTeX) instead of a style.
    @UserDefault(key: "QuickCopyExportTranslatorId", defaultValue: "", defaults: .standard)
    var quickCopyExportTranslatorId: String

    /// Name of the export format in `quickCopyExportTranslatorId`, for menus, which are built before translators load.
    @UserDefault(key: "QuickCopyExportTranslatorLabel", defaultValue: "", defaults: .standard)
    var quickCopyExportTranslatorLabel: String

    /// Desktop: `export.noteQuickCopy.setting`. Format notes are copied in: Markdown + Rich Text, Markdown or HTML.
    @UserDefault(key: "NoteQuickCopyFormat", defaultValue: "markdownRichText", defaults: .standard)
    var noteQuickCopyFormat: String

    // MARK: - Tag picker

    @UserDefault(key: "TagPickerShowAutomatic", defaultValue: true)
    var tagPickerShowAutomaticTags: Bool

    @UserDefault(key: "TagPickerDisplayAllTags", defaultValue: false)
    var tagPickerDisplayAllTags: Bool

    // MARK: - Helpers

    @OptionalUserDefault(key: "LastLaunchBuildNumber", defaults: .standard)
    var lastBuildNumber: Int?

    @UserDefault(key: "AskForSyncPermission", defaultValue: false)
    var askForSyncPermission: Bool

    // Increment currentPerformFullSyncGuard by 1, whenever the upcoming release should trigger a full sync.
    static let currentPerformFullSyncGuard = 2
    @UserDefault(key: "PerformFullSyncGuard", defaultValue: {
        if UserDefaults.zotero.object(forKey: "DidPerformFullSyncFix") != nil {
            // Existing installation. Since this is the first use of this guard, we return the default value - 1, to be certain to trigger a full sync.
            return currentPerformFullSyncGuard - 1
        }
        // New installation, no need for a full sync.
        return currentPerformFullSyncGuard
    }())
    var performFullSyncGuard: Int

    @UserDefault(key: "DidPerformFullSyncFix", defaultValue: true)
    var didPerformFullSyncFix: Bool

    // Increment currentClearPSPDFKitCacheGuard by 1, whenever the upcoming release should clear the PSPDFKit cache.
    static let currentClearPSPDFKitCacheGuard = 2
    @UserDefault(key: "ClearPSPDFKitCacheGuard", defaultValue: currentClearPSPDFKitCacheGuard - 1)
    var clearPSPDFKitCacheGuard: Int

    // MARK: - Debug

    @UserDefault(key: "DebugReaderUUIDByHash", defaultValue: [:])
    var debugReaderUUIDByHash: [String: String]

    @OptionalUserDefault(key: "LastDebugReaderHashOrURL")
    var lastDebugReaderHashOrURL: String?

    // MARK: - Actions

    func reset() {
        askForSyncPermission = false
        username = ""
        displayName = ""
        userId = 0
        sessionId = nil
        shareExtensionIncludeTags = true
        shareExtensionIncludeAttachment = true
        shareExtensionSaveSnapshot = true
        shareExtensionSnapshotRemovesOverlays = true
        selectedLibraryId = .custom(.myLibrary)
        selectedCollectionId = .custom(.all)
        webDavUrl = nil
        webDavScheme = .https
        webDavEnabled = false
        webDavUsername = nil
        webDavVerified = false
        quickCopyLocaleId = "en-US"
        quickCopyAsHtml = false
        quickCopyStyleId = Defaults.defaultStyleId
        quickCopyExportTranslatorId = ""
        quickCopyExportTranslatorLabel = ""
        noteQuickCopyFormat = "markdownRichText"
        showSubcollectionItems = false
        showItemsInSpotlight = true
        trashAutoEmptyThreshold = 30
        trashLastAutoEmptyDate = .distantPast
        TagColorsSyncState.clearAll()

        #if MAINAPP
        itemsSortType = .default
        exportOutputMode = .bibliography
        recentExportStyleIds = []
        exportLastTranslatorId = ExportFormat.zoteroRdfId
        exportLastNoteTranslatorId = ExportFormat.noteMarkdownId
        exportTranslatorSettings = ""
        exportNoteTranslatorSettings = ""
        recentExportTranslatorIds = []
        activeLineWidth = 1
        inkColorHex = AnnotationsConfig.defaultActiveColor
        squareColorHex = AnnotationsConfig.defaultActiveColor
        noteColorHex = AnnotationsConfig.defaultActiveColor
        highlightColorHex = AnnotationsConfig.defaultActiveColor
        underlineColorHex = AnnotationsConfig.defaultActiveColor
        textColorHex = AnnotationsConfig.defaultActiveColor
        pdfSettings = PDFSettings.default
        speechRate = 1
        didShowReadAloudOnboarding = false
        #endif
    }
}
