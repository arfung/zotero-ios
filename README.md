# Zotero for iOS

## About this branch

This branch of a fork of [Zotero for iOS](https://github.com/zotero/zotero-ios) is experimental. On top of the fork's [`snapshot-spike`](https://github.com/arfung/zotero-ios/tree/snapshot-spike) branch, which saves webpage snapshots from the share sheet, it opens PDFs in the PDF.js view of the [reader](https://github.com/arfung/reader/tree/snapshot-pinch-zoom) that Zotero uses on the desktop, instead of the Nutrient (PSPDFKit) SDK. It is not an official Zotero build.

## Building

### Requirements

- A Mac with a recent version of Xcode.
- [Homebrew](https://brew.sh), with SwiftGen and SwiftLint, which the build uses, and Node.js, which builds the reader: `brew install swiftgen swiftlint node`

### Build and run in the iOS Simulator

1. `git clone --recursive -b pdfjs-reader https://github.com/arfung/zotero-ios.git`
1. `cd zotero-ios`
1. `./scripts/setup.sh`
1. If you have your own PSPDFKit (Nutrient) license, add it to `licenses/licenses.plist`. Otherwise you will be using a time-limited evaluation version.
1. Open `Zotero.xcodeproj`, choose the **Zotero** scheme and an iPhone or iPad simulator, and press Run.

The reader submodule points to a fork, for which Zotero publishes no prebuilt bundle, so the first build compiles the reader itself (`scripts/bundle_reader.sh`). This takes a few minutes and needs a network connection.

If the build fails with `swiftgen: command not found`, Xcode can't see Homebrew's tools, which are in `/opt/homebrew/bin` on Apple silicon Macs. Add this line at the top of the **SwiftGen** script (in the **ZShare** target's **Build Phases**) and the **SwiftLint** script (in the **Zotero** target's **Build Phases**):

```sh
export PATH="/opt/homebrew/bin:$PATH"
```

To run the app on your own device it has to be signed as your own app. The steps are in the [README of the fork's `master` branch](https://github.com/arfung/zotero-ios#run-on-your-own-iphone-or-ipad).
