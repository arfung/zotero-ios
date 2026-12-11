# Citations, bibliographies and export: iOS → desktop parity

Compiled 2026-12-11. Desktop is Zotero 10.0.10 as installed in `/Applications` (read from its `omni.ja`). iOS is this repo on `device-testing`. This expands §9 "Citing" of `PARITY_PLAN.md`.

Size: **S** = days, **M** = 1–3 weeks, **L** = a month or more.

---

## 1. What each side has today

### Desktop 10

| Area | What it does |
|---|---|
| Quick Copy | ⇧⌘C copies a bibliography, ⇧⌘A a citation, without a dialog. Format can be any CSL style **or any export format** (Copy as BibTeX, etc.). Separate per-website formats. A separate Quick Copy format for notes (Markdown + rich text, HTML, with or without app links). "Copy as HTML" toggle. Drag items into another app = Quick Copy, limit 50 |
| Create Bibliography (items, collection) | Style, language, output mode (citations/notes or bibliography), output method: **Save as RTF**, Save as HTML, Copy to Clipboard, **Print**. "Manage Styles…" link |
| Export (items, collection, whole library) | 17 export translators: BibTeX, BibLaTeX, RIS, CSL JSON, Zotero RDF, MODS, CSV, EndNote XML, Citavi XML, Refer/BibIX, TEI, Wikipedia templates, COinS, Bookmarks, unAPI, Note HTML, Note Markdown. Per-translator options: export notes, export files, include annotations, journal abbreviations, character set |
| Citation dialog | Library mode (collection tree + item list) or list mode (search with bubbles). Several items per citation; per item: locator with label, prefix, suffix, suppress author. Live preview. "Keep sources sorted". Two extra modes: **Add Note** and **Annotations** (insert an annotation's text with its citation) |
| Notes | Insert/Edit Citation in the note editor; "Add Note from Annotations" carries citations; Show/Hide annotation citations; copying an annotation copies it with its citation |
| Reports | Generate Report from items or collection (HTML, printable) |
| Styles | Install from the repository, **add from a .csl file**, remove, **restore defaults**, CSL Preview, CSL Editor |
| Cite settings | Citation dialog mode; **"Include URLs of paper articles in references"** (off by default); automatic journal abbreviations (on by default, hidden pref, but used only in word-processor documents: Quick Copy and Create Bibliography never abbreviate) |
| Word processors | Word, LibreOffice and Google Docs plugins: live citations, bibliography, document preferences, refresh. RTF Scan (turn `{Smith, 2009}` markers in an RTF file into formatted citations) |
| Other | Item pane header can show the bibliography entry; retracted-item warning when citing |

### iOS today

| Area | What it does | Where |
|---|---|---|
| Copy Bibliography | Direct copy (HTML + plain text) with the Quick Copy style. Items list, item detail, both readers, ⇧⌘C | `Scenes/Detail/CopyBibliography`, `MainMenu.swift:231-232` |
| Copy Citation | **Always opens a sheet** with one locator for all selected items, "omit author", preview, Copy | `Scenes/Detail/SingleCitation` |
| Create Bibliography | Form sheet: style, language, citations/bibliography, **Copy or Save as HTML** (`Untitled.html` → share sheet). The Export tab exists but is commented out. Reached from the items toolbar's **Share** button and from a collection's menu | `Scenes/Detail/CitationBibliographyExport`, `ItemsViewController.swift:356` |
| Drag and drop | Dragging items gives Quick Copy bibliography as HTML and text | `Controllers/DragDropController.swift` |
| Quick Copy settings | Style, language, Copy as HTML | `Settings/Export/Views/ExportSettingsView.swift` |
| Styles | Installed list with swipe to delete; search and install from the repository | `Settings/Cite` |
| Export translators | Bundled (`translators/`, all 17 present) and the `translate` runtime supports `Zotero.Translate.Export` with `ItemGetter.setItems`, but **nothing calls it** | `ZShare/Assets/translation/translate` |
| Note editor citations | Rendered and tappable (open page, show item). Insert/edit is **commented out in the iOS build** of the note editor | `note-editor/src/index.ios.js:56,75` |

### Output differences even where iOS has the feature

The iOS citeproc wrapper (`Controllers/Citation/citation/citeproc-starter-pack.js`) is set up differently from desktop's `Zotero.Style.getCiteProc`, so the same style gives different text:

1. **URLs on journal articles.** Desktop drops `URL` and `accessed` for journal, magazine and newspaper articles that have pages, unless the user opts in. iOS always includes them, so an APA bibliography copied on the iPad has URLs that the desktop one does not.
2. **Journal abbreviations (corrected in Phase 0).** Desktop supplies `getAbbreviation` from `abbreviations.json`, but only for word-processor documents; Quick Copy and Create Bibliography print full journal names, as iOS does. So this is not a fidelity gap. Phase 0 adds the lookup as an opt-in setting instead (Settings ▸ Cite ▸ Abbreviate Journal Titles, off by default).
3. **Item order is lost.** `CitationController` takes `Set<String>`, so the order of items in a multi-item citation, and in the numbered fallback for styles without a bibliography, is random.
4. **No linked URLs/DOIs** in HTML output (`wrap_url_and_doi` is off).

Found while doing Phase 0, and fixed there:

5. **Default style missing.** The default Quick Copy style, `chicago-note-bibliography`, was renamed upstream and is no longer bundled, so a fresh install said "No citation style selected". iOS now reads desktop's `renamed-styles.json` and defaults to `chicago-shortened-notes-bibliography`, as desktop does.
6. **APA subtitles not capitalised.** The wrapper's style-ID check compared the full style URL with short IDs, so APA's "capitalise the first word of a subtitle" rule never ran.

---

## 2. Gap map

| # | Gap | Desktop | iOS | Size |
|---|---|---|---|---|
| 1 | Output fidelity (above) | — | Wrong in 4 ways | S |
| 2 | Copy Citation without a dialog | ⇧⌘A instant | Yes (Phase 0) | done |
| 3 | RTF and Print output; RTF on the pasteboard | Yes | Yes (Phases 0–1) | done |
| 4 | Export to BibTeX, RIS, CSL JSON, … (items, collection, library) | Yes | Yes (Phase 2), except Export Files | done |
| 5 | Quick Copy in an export format; note Quick Copy format | Yes | Yes (Phase 2) | done |
| 6 | Multi-item citation with per-item locator, prefix, suffix | Yes | One locator for all | M |
| 7 | Insert/edit citations in notes; annotations with citations | Yes | No | M (after 6) |
| 8 | Copy a quote or annotation with its citation | Yes (copy annotation; Annotations mode) | No | S–M |
| 9 | Add a style from a file; restore defaults; preview | Yes | Yes (Phase 4) | done |
| 10 | "Include URLs" and journal-abbreviation settings | Yes | Yes (Phase 0) | done |
| 11 | Reports | Yes | Yes (Phase 5) | done |
| 12 | Retraction warning when citing | Yes | No | S (needs the retraction list, `PARITY_PLAN.md` §1) |
| 13 | Word processor plugins, RTF Scan, Style Editor | Yes | No | see §4 |

---

## 3. The iOS design

The aim is the same capabilities, delivered through the system's own verbs and surfaces rather than desktop dialogs.

**Principles**

- **The share sheet is iOS's "export".** Desktop has separate dialogs for Create Bibliography and Export, each ending in a file-save or an output-method radio group. On iOS both become things you share: rendered bibliography (RTF, HTML, PDF, text), BibTeX, RIS, etc. "Save to Files", Mail, Messages, AirDrop and **Print** then come for free from the system.
- **Put several representations on the pasteboard** (RTF, HTML, plain text) and let the destination pick. This replaces desktop's "Copy as HTML" toggle and its per-website Quick Copy settings, which exist because desktop cannot do that.
- **Act first, offer refinement after.** Copy happens instantly with a brief confirmation that offers "Add Page…", instead of a dialog before every copy.
- **Preview is the interface.** Sheets show the formatted result live; options sit in the toolbar as menus, not as form sections.
- **One citation composer** used everywhere (items list, reader, note editor), built from native pieces: a token search field, popovers, sheet detents.
- **Context menus and the iPad menu bar** carry the commands, with the desktop keyboard shortcuts.

### 3.1 Cite menu and instant copy (gaps 2, 3, 5)

- In the item context menu, the reader's "…" menu, and item detail, group the commands in a **Cite** submenu: *Copy Citation*, *Copy Bibliography*, *Copy as BibTeX* (only when Quick Copy is an export format), *Cite with Page…*, *Create Bibliography…*, *Export…*.
- *Copy Citation* and *Copy Bibliography* copy straight away and show a short confirmation banner with **Add Page…**, which opens the composer (3.3) prefilled. ⇧⌘A/⇧⌘C stay as they are.
- The pasteboard gets RTF, HTML and plain text together (`UIPasteboard.setItems` with `UTType.rtf`, `.html`, `.utf8PlainText`). RTF keeps hanging indents and italics when pasting into Pages and Word, which HTML often does not.
- Drag and drop gets the same three representations.

### 3.2 Bibliography sheet (gap 3)

Replaces the current `CitationBibliographyExportView` form.

- The body is the **live rendered bibliography** (or citations) in a web view, updating as options change.
- Toolbar: **Style** menu (recent styles first, then "More Styles…"), **Language** menu (disabled when the style fixes a locale), and a segmented control **Bibliography / Citations** ("Notes" for note styles).
- Bottom bar: **Copy** (three representations, as above) and **Share** (`ShareLink` / `UIActivityViewController`) with RTF, HTML and PDF files named after the collection or first item, plus plain text. Print comes from the share sheet; on iPad also ⌘P.
- Presented as a sheet with medium and large detents on iPhone, as a form sheet on iPad.

### 3.3 Citation composer (gaps 6, 7, 8)

Replaces `SingleCitationViewController`; it is also the note editor's citation picker.

- Top: live preview of the whole citation.
- A **`UISearchTextField` with tokens**: each token is a cited item. Typing searches the library by title, creator, year, DOI, ISBN and citation key; suggestions start with the selected items, the item open in the reader, and recently read items.
- Tap a token → a **popover** (iPad) or sheet (iPhone) with locator label (menu), locator, prefix, suffix, *Omit author*, *Remove*. Drag tokens to reorder; a "Keep sorted" toggle mirrors desktop.
- From the reader, the locator is prefilled with the current page label.
- Primary action depends on where it was opened: **Copy** (library, reader) or **Insert** (note editor). Editing an existing note citation reopens it with that citation's items.
- **Annotations tab** (desktop 10's Annotations mode): pick annotations of the open document; Copy gives the quoted text with the formatted citation, as rich text.

In the readers, add **Copy with Citation** to the text-selection edit menu (`UIEditMenuInteraction` / `buildMenu`): it copies `"quoted text" (Author Year, p. 12)` in the Quick Copy style, with the page taken from the selection. Copying an annotation in the sidebar does the same.

In the note editor, turn on the commented-out `openCitationPopup` / `updateCitationItemsList` messages in `note-editor/src/index.ios.js` and answer them with the composer; add *Insert Citation* to the note editor's toolbar and ⇧⌘A in the menu bar. *Add Note from Annotations* (`PARITY_PLAN.md` §8) then carries citations the same way desktop does.

### 3.4 Export (gaps 4, 5)

- **Engine:** an `ExportController` that loads the `translate` runtime (already in `ZShare/Assets/translation`) in a hidden `WKWebView`, the same pattern as `CitationWebViewHandler`, runs `Zotero.Translate.Export` with `setItems(...)`, and returns a string. Items go in as Zotero JSON with notes, tags, collections and annotations; `CitationController.data(for:)` already builds most of it and should be shared. Translator metadata (label, file extension, `displayOptions`) comes from each translator's header.
- **Export sheet:** a list of formats (recent first), and under the chosen format only the options that translator declares (Export Notes, Include Annotations, Use Journal Abbreviation, Character Set). The action is **Share**, producing e.g. `Thesis.bib`; Save to Files is in the share sheet. On iPad also File ▸ Export Items… / Export Collection… / Export Library… in the menu bar.
- **Share button on the items list:** instead of opening the bibliography form, it opens the system share sheet whose items are provided lazily (`UIActivityItemProvider` / `NSItemProvider` with several representations): the formatted bibliography by default, plus custom activities "Create Bibliography…" and "Export…".
- "Export files" (attachments) produces a folder; offer it only for Zotero RDF and zip it before sharing.
- **Quick Copy settings** then list export formats beside styles, and a separate **Note format** row (Markdown, HTML).

### 3.5 Styles and settings (gaps 9, 10)

- **Add style from a file:** declare `.csl` as a document type the app opens, so tapping a style in Files, Mail or Safari offers Zotero; plus "Add from Files…" in Settings ▸ Cite using `UIDocumentPickerViewController`. Validate it with the existing `StyleParserDelegate`.
- **Restore default styles** button.
- **Preview:** in the style picker and repository search, show a sample citation under each style name, rendered from the selected items (or a built-in sample). This replaces desktop's separate CSL Preview window.
- **Settings ▸ Cite:** "Include URLs of journal articles" (default off) and "Abbreviate journal titles" (default off, matching desktop's Quick Copy), applied in the citeproc wrapper. Done in Phase 0.

### 3.6 Reports (gap 11)

Generate an HTML report from the same item JSON (a Swift or JS template modelled on desktop's `report.js`), shown in a reader-style view with Share and Print. Reached from the Cite menu and the collection menu. Done in Phase 5, in Swift (`ReportGenerator`) rather than from the item JSON.

### 3.7 Beyond desktop: system integration

Not desktop features, but the iOS equivalents of "cite from anywhere":

- **App Intents**: `ZoteroItemEntity` with a string query; intents *Get Citation*, *Get Bibliography* (items or collection, style parameter), *Export Items* (format parameter), *Open Item*. They work in Shortcuts, Spotlight and the Action button, and return rich text. Done in Phase 5.
- **Spotlight search**: App Intents only put actions in Spotlight. Items show up as Spotlight results because `SpotlightIndexer` puts them in Core Spotlight (title, creators, year, publication, tags, DOI/ISBN/ISSN, citation key, abstract), and tapping a result opens the item. Done in Phase 5.
- **Split View / Stage Manager**: dragging items or annotations into Pages, Word or Notes already inserts a bibliography; after 3.1 it inserts RTF.

---

## 4. Deliberately left out

- **Live word-processor plugins.** Word and Pages on iOS have no plugin API that Zotero can use, and Google Docs on iPad runs in its own app. The replacements are 3.1 (instant copy with RTF), 3.3 (composer and Copy with Citation), drag and drop, and the App Intents. Citations pasted this way are static text, so they will not refresh when the style changes.
- **Style Editor.** A developer tool; desktop remains the place for it.
- **Per-website Quick Copy.** Not possible on iOS and not needed once the pasteboard carries several representations.
- **RTF Scan** could be ported (Files in, Files out) but is rarely used; low priority, size M.

---

## 5. Order of work

| Phase | Contents | Size | Notes |
|---|---|---|---|
| 0 | Fidelity fixes (§1 items 1–4); RTF on the pasteboard and in drags; instant Copy Citation with "Add Page…" | S | **Done.** Ordered item IDs (`[String]`) through `CitationController`; URL rule; `wrap_url_and_doi`; renamed styles; opt-in `getAbbreviation`; Cite settings toggles. 72/72 entries match desktop 10.0.10 (text and links) across APA, Chicago notes, AMA and Nature for 9 test items |
| 1 | Cite submenu; bibliography sheet with live preview, Share (RTF/HTML/PDF/text) and Print | M | **Done.** UIKit sheet (`CitationBibliographyExportViewController`) replaces `CitationBibliographyExportView`: Bibliography/Citations (Notes) segment, Style menu of recent styles, Language picker, live preview; Copy puts HTML, RTF and text on the pasteboard; Share As RTF (desktop's preamble), PDF (Letter or A4, Times 12 pt), HTML, text; Print and ⌘P. Cite submenu in item context menus, item detail, PDF reader share menu and the menu bar. Form sheet on iPad, medium/large sheet in compact widths. Collection exports are named after the collection |
| 2 | Export engine, Export sheet, Share button using the share sheet, Quick Copy export and note formats, menu-bar items | M | **Done, except Export Files.** `ExportController` runs `Zotero.Translate.Export` in a hidden web view (`export.html`/`export.js`, `ExportWebViewHandler`) on Zotero JSON built from Realm (notes, tags, collections, annotations). Export sheet: formats with recent ones first, only the options the translator declares (Character Set only with `exportCharset`), Copy and Share (`Novels.bib`, `Exported Items.bib`). The items-list Share button opens the system share sheet with the Quick Copy bibliography made lazily, plus "Create Bibliography…" and "Export…". Settings ▸ Quick Copy lists export formats under the styles (desktop's list, without note formats, Zotero RDF and Dublin Core RDF) and adds Note Format. Cite menu "Copy as …" and "Export…"; File ▸ Export Items…/Collection…/Library… on iPad. The repository parser now keeps `displayOptions`/`configOptions`, with a fallback to the bundled translator headers. Compared with desktop 10: BibTeX (one item and a collection) and RIS match. Known differences: tags come out by name, since desktop uses the order they were added on that computer, which sync doesn't keep; no `file`/`localPath` (CSV, BibTeX), since iOS paths mean nothing elsewhere; CSL JSON `issued` year as a number (upstream translator). Not every one of the 17 translators was compared line by line. Export Files (zipped Zotero RDF with attachments) is left for later |
| 3 | Citation composer; reader "Copy with Citation"; note editor Insert/Edit Citation; Annotations tab | M–L | **Done, except copying an annotation from the sidebar with its citation.** `CitationComposer` replaces `SingleCitation`. It uses one row per source rather than search-field tokens: locator label menu and locator, then Prefix, Suffix, Omit Author behind one row. Move Up/Down, swipe to remove and a Keep Sources Sorted toggle sit under the sources, and a live preview sits on top. Search covers title, creators, year and DOI (with base fields), as desktop's dialog does; not ISBN or citation key, and not every field (abstracts matched too much). From a reader the page label is prefilled, and a Citation/Annotations segment quotes the document's highlights and underlines, each with its citation, as HTML, RTF and text. **Copy with Citation** is in the snapshot/EPUB, PDF.js and PDFKit selection menus, right after Copy. The Nutrient reader got the same hook but was not tested, since it only runs with the PDF.js and PDFKit flags off. Note editor: the toolbar's Insert menu has Citation, and tapping a citation offers Edit Citation. Both open the composer titled Add Citation/Insert or Edit Citation/Update. Cancelling a new citation removes its placeholder; cancelling an edit leaves the citation as it was. Citations carry `uris` and `itemData` whose `id` is the item URI, as desktop writes them. Sources from another library or missing from the database get an alert. `updateCitationItemsList` is still not answered on purpose: refreshing item data whenever a note opens would change notes just by opening them. The `note-editor` changes (`index.ios.js`, the citation popup, the Insert menu, the toolbar) are local to the submodule, which has no fork to push to, and `bundled/note_editor` holds a build of them. ⇧⌘A stays Copy Citation in the menu bar, so the note editor has no shortcut of its own. The composer hides its search bar on the Annotations tab and offsets the room UIKit leaves for it |
| 4 | Styles from files, restore defaults, previews | S | **Done.** `.csl` is a document type (`org.citationstyles.csl`, imported as XML), so Files, Mail and Safari offer Zotero; the app asks before adding the style. Settings ▸ Cite has "Add from Files…" (document picker, .csl only). `StyleImporter` validates with `StyleParserDelegate` (which now needs an ID and title and falls back to the ID for the link and to now for the date), asks before replacing a style with the same ID, and fetches a dependent style's parent when it isn't installed. "Restore Default Styles" removes added styles, reinstalls the bundled ones and resets Quick Copy and export styles that no longer exist. Style pickers show a citation and bibliography entry under each name, rendered by citeproc from the first selected item, or a built-in sample article in Settings. Repository search shows the zotero.org preview for each style. Cite settings toggles moved to Phase 0 |
| 5 | Reports; App Intents; Spotlight; retraction warning | M | **Done, except the retraction warning**, which waits on the retraction list from `PARITY_PLAN.md` §1. **Reports:** `ReportGenerator` builds desktop's report page in Swift (desktop's `detail.css`, screen and print sheets embedded in `ReportStyles`; fields in desktop's order; selected child items listed under their parent; related items; subcollections follow "Show Items from Subcollections"). `ReportViewController` shows it with Share (Web Page, PDF in the print styles) and Print/⌘P. Reached from Cite ▸ Generate Report… and the collection menu's "Generate Report from Collection…". Not compared line by line with desktop's output. **Spotlight:** `SpotlightIndexer` indexes regular top-level items in all libraries after each sync, incrementally (`SpotlightIndex-<user>.json` keeps the identifiers and last run; bumping `indexVersion` reindexes everything), removes deleted ones, and clears the index on logout or when Settings ▸ General ▸ "Show Items in Spotlight" is turned off. A result's identifier is the item's `zotero://select` URL, which the scene delegate opens, also at cold launch. **App Intents:** `ZoteroAppIntents.swift` has item, collection, style and export-format entities, the four intents above and four App Shortcuts. Intents run citeproc and translators in a headless web view when no window provides one. On iOS 18 items are `IndexedEntity`s linked to their Spotlight entries. Tested in the simulator: Spotlight results and opening one, Get Citation and Open Item from Shortcuts while the app was running. Not tested: Get Bibliography and Export Items, an intent starting the app from cold, the Action button, and Siri phrases |

Phases 0 and 4 are independent of the rest. Phase 2's item JSON builder is shared with phases 3 and 5, so it is worth extracting first.

### Data and sync

Nothing here writes new synced data except citations inserted into notes, which use the note HTML format the note editor already produces and desktop already reads. Quick Copy and Cite settings are local to the device, as they are on desktop.
