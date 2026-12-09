# Zotero for iOS

## Why this fork?

This fork is my sandbox for adding improvements to Zotero for iOS quickly, with LLM-assisted coding. My goals are to (i) add features from desktop Zotero that aren't in iOS yet, (ii) update interface to be consistent with iOS26/27 Liquid Glass, (iii) update some of the underlying dependences (e.g. use PDFKit, PencilKit). It is not an official Zotero build. Zotero developers, please please please incorporate anything useful and attractive here into Zotero!

Improvements so far:

1. **Web snapshots from the share sheet.** Saving a web page from the share sheet also saves a snapshot of the page as an attachment, as the desktop version of Zotero does.
2. **Better zoom in the snapshot viewer.** Snapshots zoom in a more consistent and functional way, with pinch, trackpad pinch and keyboard shortcuts. The same change works in the desktop version of Zotero.
3. **PDFKit instead of Nutrient.** PDFs open in the PDFkit (iOS Apple tools) instead of the Nutrient (PSPDFKit) commercial SDK. This source code has a switch for which underlying PDF engine-PDF.js (used by desktop Zotero); Nutrient (current Zotero iOS); PDFKit - which is Apple’s PDF framework.
4. **Menus** Added a full set of menus and menu items according to iPadOS standards.
5. **EPUB Import** Added EPUB importing of meta-data, as the desktop version does.
6. **Advanced Search** Added advanced search dialog and functionality, matching desktop version.
7. **Look and feel.** The reader follows iOS 27's Liquid Glass conventions more closely: documents run to the top of the screen and scroll under the floating buttons.

Smaller changes:

- A "Draw with Finger" setting for the PDF.js reader, and scrolling with a finger while an annotation tool is active.
- PDF reader pages thumbnails allow Rotate Left / Rotate Right / Delete.
- Fixes for a crash in the share extension and for the app being stopped while it writes to its database.
- Fixes for the tag filter drawer and the item counts in the collections sidebar.

The first improvement is on the [`snapshot-spike`](https://github.com/arfung/zotero-ios/tree/snapshot-spike) branch. The [`pdfjs-reader`](https://github.com/arfung/zotero-ios/tree/pdfjs-reader) branch has all of them; it is a work in progress and has its own [build instructions](https://github.com/arfung/zotero-ios/tree/pdfjs-reader#building). The changes to the reader itself are in a [fork of zotero/reader](https://github.com/arfung/reader/tree/snapshot-pinch-zoom).

## Building

The snapshot feature is on the [`snapshot-spike`](https://github.com/arfung/zotero-ios/tree/snapshot-spike) branch. This fork's `master` branch is the official Zotero code.

### Requirements

- A Mac with a recent version of Xcode.
- [Homebrew](https://brew.sh), with SwiftGen and SwiftLint, which the build uses: `brew install swiftgen swiftlint`

### Build and run in the iOS Simulator

1. `git clone --recursive -b snapshot-spike https://github.com/arfung/zotero-ios.git`
1. `cd zotero-ios`
1. `./scripts/setup.sh`
1. If you have your own PSPDFKit (Nutrient) license, add it to `licenses/licenses.plist`. Otherwise you will be using a time-limited evaluation version, and the PDF reader shows a "For Evaluation Purposes Only" watermark.
1. Open `Zotero.xcodeproj`, choose the **Zotero** scheme and an iPhone or iPad simulator, and press Run.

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
1. Connect your device, tap **Trust** on it, choose it as the run destination in Xcode, and press Run. If Xcode asks for Developer Mode, turn it on in the device's **Settings → Privacy & Security → Developer Mode**.

The app installs next to the official Zotero app, with its own database, so sign in and let it sync. To save a page with a snapshot, open it in Safari, tap Share and choose your build of Zotero. Snapshots can be turned off in the app's **Settings → Saving → Save Webpage Snapshots**.
