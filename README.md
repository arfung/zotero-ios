# Zotero for iOS

## Why this fork?
This fork incorporates one much-desired feature to the iOS fork: when using the share sheet to save web pages, this version also saves a snapshot of the web page as an attachment to the Zotero record. The desktop versions of Zotero already do this.

### Experimental: PDF.js reader

The [`pdfjs-reader`](https://github.com/arfung/zotero-ios/tree/pdfjs-reader) branch builds on the snapshot feature and opens PDFs in the PDF.js view of the reader that Zotero uses on the desktop, instead of the Nutrient (PSPDFKit) SDK. It is a work in progress. That branch has its own [build instructions](https://github.com/arfung/zotero-ios/tree/pdfjs-reader#building); the steps below for running on your own device apply to it as well.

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
