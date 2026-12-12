# Zotero for iOS

## Why this fork?

This fork is my sandbox for adding improvements to Zotero for iOS quickly, with LLM-assisted coding. My goals are to (i) add features from desktop Zotero that aren't in iOS yet (I use Zotero on iPad much more than desktop, so I would close-to-parity for the two versions, (ii) update the interface to be consistent with iOS 26/27 Liquid Glass, (iii) update some of the underlying dependencies (e.g. use PDFKit, PencilKit). It is not an official Zotero build. Zotero developers, please please please incorporate anything useful and attractive here into Zotero!

## Improvements so far:

1. **Three panel view.** Like Zotero desktop (and native apps like Mail), Zotero now has three panel view on wider screens: (1) collections, (2) items in collection, (3) info for selected item.
1. **Web snapshots from the share sheet.** Saving a web page from the share sheet also saves a snapshot of the page as an attachment, as the desktop version of Zotero does. I believe that web snapshot here is superior to the desktop implementation, as it brings over more WebGL graphics.
1. **Save web snapshot from the Zotero web viewer.** When viewing a web page through URL in Zotero record, the viewer has a “save snapshot” option that will save a web snapshot and attach it to the Zotero record.
1. **Better zoom in the snapshot viewer.** Snapshots zoom in a more consistent and functional way, with pinch, trackpad pinch and keyboard shortcuts. The change is in a [fork of zotero/reader](https://github.com/arfung/reader/tree/snapshot-pinch-zoom), the reader that desktop Zotero also uses.
1. **Nested rows in items list.** Rows in item list now match Desktop. Attachments are nested under each item and showable by tapping ">" at the left-most part of the item row.
1. **PDFKit instead of Nutrient.** PDFs open in PDFKit, Apple's PDF framework, instead of the Nutrient (PSPDFKit) commercial SDK. A switch in `FeatureGates.xcconfig` chooses the PDF engine: PDFKit (the default), PDF.js (used by desktop Zotero) or Nutrient (used by the official Zotero for iOS). Apple Pencil ink is drawn with PencilKit.
1. **Menus.** Added a full set of menus and menu items according to iPadOS standards.
1. **Metadata for added files.** When you add a PDF or EPUB with Add File, Zotero looks up its metadata and creates a parent item, as the desktop version does.
1. **EPUB reading.** Added vertical scroll for reading EPUB. Can select between page swipes and vertical scroll.
1. **Advanced Search.** Added the advanced search dialog and functionality, matching the desktop version (Edit → Find → Advanced Search…, or the filter menu in the items list).
1. **Look and feel.** The reader follows iOS 27's Liquid Glass conventions more closely: documents run to the top of the screen and scroll under the floating buttons, and the items list uses Liquid Glass bars. Note that these edits changed a lot of the interface code.
1. **Citation and Bibliography.** Extensive citation and bibliography formats, copying, report generation, and export.
1. **Tags.** Feature parity on tags: colors, split, merge, delete (contextual menu click on tags to expose).
1. **Spotlight search.** Spotlight search results now include Zotero items.
1. **Shortcuts support.** Zotero now provides shortcut commands.

## Smaller changes:

- A "Draw with Finger" setting for the PDF.js reader, and scrolling with a finger while an annotation tool is active.
- PDF reader pages thumbnails allow Rotate Left / Rotate Right / Delete.
- PDFs zoom with a trackpad pinch.
- Layouts for the iPhone Duo's inner and outer screens.
- Improved search to that typing in the Search bar above references list is more responsive, returns results faster.
- Fixes for a crash in the share extension and for the app being stopped while it writes to its database.
- Fixes for the tag filter drawer and the item counts in the collections sidebar.
- Fixed upstream bug in tag search. Successive searches were not working properly because filter list not cleared between them.

This `master` branch has all of them. Work in progress happens on the [`pdfjs-reader`](https://github.com/arfung/zotero-ios/tree/pdfjs-reader) branch, and the snapshot feature on its own is on [`snapshot-spike`](https://github.com/arfung/zotero-ios/tree/snapshot-spike). The changes to the reader itself are in a [fork of zotero/reader](https://github.com/arfung/reader/tree/snapshot-pinch-zoom).

## Building

These steps build this fork's `master` branch, which has all the improvements above.

### Requirements

- A Mac with a recent version of Xcode.
- [Homebrew](https://brew.sh), with SwiftGen and SwiftLint, which the build uses, and Node.js, which builds the reader: `brew install swiftgen swiftlint node`

### Build and run in the iOS Simulator

1. `git clone --recursive https://github.com/arfung/zotero-ios.git`
1. `cd zotero-ios`
1. `./scripts/setup.sh`
1. Open `Zotero.xcodeproj`, choose the **Zotero** scheme and an iPhone or iPad simulator, and press Run.

The reader submodule points to a fork, for which Zotero publishes no prebuilt bundle, so the first build compiles the reader itself (`scripts/bundle_reader.sh`). This takes a few minutes and needs a network connection.

No Nutrient (PSPDFKit) license is needed while PDFs open in PDFKit or PDF.js. If you switch to the Nutrient reader in `FeatureGates.xcconfig`, it runs as a time-limited evaluation that shows a "For Evaluation Purposes Only" watermark unless you put your own license key in a `licenses/licenses.plist` file under the key `pspdfkit`.

If the build fails with `swiftgen: command not found`, Xcode can't see Homebrew's tools, which are in `/opt/homebrew/bin` on Apple silicon Macs. Add this line at the top of the **SwiftGen** script (in the **ZShare** target's **Build Phases**) and the **SwiftLint** script (in the **Zotero** target's **Build Phases**):

```sh
export PATH="/opt/homebrew/bin:$PATH"
```

### Run on your own iPhone or iPad

The project is set up to be signed by Zotero's team, so to install it on a device you need to sign it as your own app. This was tested with a paid Apple Developer Program membership.

1. In Xcode, open **Settings → Accounts** and add your Apple ID. If signing fails with a "PLA Update available" error, sign in at [developer.apple.com/account](https://developer.apple.com/account) and accept the latest Program License Agreement.
1. For the **Zotero** and **ZShare** targets, open **Signing & Capabilities** and set **Team** to your team.
1. Change the bundle identifiers to your own, for example `com.example.ZoteroDev` for **Zotero** and `com.example.ZoteroDev.ZShare` for **ZShare**. The share extension's identifier must start with the app's.
1. Replace the app group `group.org.zotero.ios.Zotero` with your own, for example `group.com.example.ZoteroDev`, in all three places it appears:
    - `Zotero/Zotero.entitlements`
    - `ZShare/ZShare.entitlements`
    - `Zotero/Models/AppGroup.swift`
1. In `Zotero/Zotero.entitlements`, remove the entitlements only Zotero's team can use: associated domains, CarPlay audio, and the iCloud entries (iCloud container identifiers, iCloud services, ubiquity container identifiers and the key-value store identifier).
1. Optionally, to tell the two apps apart on the home screen, add a `CFBundleDisplayName` such as `Zotero Dev` to `Zotero/Info.plist`.
1. Connect your device, tap **Trust** on it, choose it as the run destination in Xcode, and press Run. If Xcode asks for Developer Mode, turn it on in the device's **Settings → Privacy & Security → Developer Mode**.

The app installs next to the official Zotero app, with its own database, so sign in and let it sync. To save a page with a snapshot, open it in Safari, tap Share and choose your build of Zotero. Snapshots can be turned off in the app's **Settings → Saving → Save Webpage Snapshots**.

I've made a bunch of back-end modernization updates to the app. I'm putting these at the bottom of the readme because most users will be interested in the features rather than the plumbing.

## Framework updates:

Beyond the Liquid Glass changes, the fork moves the app onto newer Apple frameworks and APIs. Everything new is behind availability checks, so iOS 16–25 keep working.

**Documents and reading**

- **PDFKit reader.** By default, PDFs open in a reader drawn by Apple's PDFKit, using the same toolbar, sidebar and view model as the snapshot/EPUB reader.
- **No Nutrient (PSPDFKit) dependency in the PDF path.** With PDFKit or PDF.js, annotated-PDF export and reading-mode figures go through the document worker, cover previews use PDFKit, and CarPlay page counts use Core Graphics.
- **PencilKit.** Apple Pencil ink is drawn on a `PKCanvasView` over the document, which cuts latency. Each stroke is then saved as a Zotero ink annotation (iOS 17+).
- **Trackpad and keyboard zoom.** Pinch gestures from an indirect pointer are recognized and passed to the reader, and ⌘+ / ⌘− / ⌘0 zoom.
- **`UIFindInteraction`.** Find on Page in the snapshot browser uses the system find bar.

**System integration**

- **App Intents and App Shortcuts.** Get Citation, Get Bibliography, Export Items and Open Item, with item, collection, style and export-format entities.
- **Core Spotlight.** Items in all libraries are indexed after each sync, and a result opens the item. This can be turned off in Settings ▸ General.
- **iPad menu bar (`UIMenuBuilder`).** File, Edit, View, Go, Item, Tools and Help menus with key commands. Commands go through the responder chain, and the screens handle the iPadOS 27 system commands (Close, Show Sidebar, Undo/Redo).
- **Document types (`UTType`).** `.csl` citation styles are a declared document type, so Files, Mail and Safari offer Zotero, and styles can be imported with `UIDocumentPickerViewController`.
- **Printing.** Bibliographies and reports print through `UIPrintInteractionController`.
- **Share sheet.** The Quick Copy bibliography is built only when an activity asks for it (`UIActivityItemProvider`). Copy puts HTML, RTF and plain text on the pasteboard.
- **Background tasks.** Each database write holds a background task, so iOS no longer kills the app while it is suspended holding the database file lock (0xdead10cc).

**Windows, multitasking and iPhone Duo**

- **Layouts follow the window, not the device.** Size classes decide popover vs. sheet, sidebars and toolbar placement instead of checking iPad vs. iPhone. Display scale is read from traits instead of `UIScreen.main`. This makes Stage Manager and resizable windows work.
- **`registerForTraitChanges` (iOS 17+).** Replaces `traitCollectionDidChange`, which stays as the iOS 16 fallback.
- **Scene geometry.** Uses `windowScene(_:didUpdateEffectiveGeometry:)` on iOS 26 and each view's own window scene, instead of walking the app's global windows.
- **Vertical bar (`UIVerticalBarBehavior`).** The library's controls use the system's side bar on the iPhone Duo outer screen and stay at the top when it is unfolded.
- **Column-style `UISplitViewController`**, with the system sidebar button.
- **Sheet detents (`UISheetPresentationController`).** Short sheets (tool options, font size, filters) open at half height.

**Modernized UI code**

- **SwiftUI.** `NavigationStack`, `foregroundStyle`, and `toolbar` with cancellation and confirmation placements.
- **Standard bar items.** Spinners become the system progress item, and toggles become selectable items with menu fallbacks. Reading-mode progress shows as a badge.
- **SF Symbols, semantic system colors and Dynamic Type text styles** replace custom images, hand-made light/dark colors and fixed font sizes. The app icon is a single `AppIcon.icon`.
- **UICollectionView.** Main items list moved from table to `UICollectionView` [in progress]

**Web views and the share extension**

- **Webpage snapshots with SingleFile in `WKWebView`.** The share extension captures the page as Safari shows it and fetches its resources natively.
- **Snapshot browser.** An in-app browser keeps sign-ins between visits, so you can log into paywalled pages and save them. Item links now open in this browser instead of `SFSafariViewController`.
- **Headless web views.** Citeproc and Zotero's export translators (BibTeX, RIS and others) run on data from the local database, with no window needed. App Intents use this too.
- **Threading.** Shared items are processed on the main thread, which WebKit requires, and each loading stage has a time limit so the share sheet no longer hangs.
