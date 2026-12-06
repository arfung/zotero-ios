# Zotero for iOS

## Why this fork?
This fork incorporates one much-desired feature to the iOS fork: when using the share sheet to save web pages, this version also saves a snapshot of the web page as an attachment to the Zotero record. The desktop versions of Zotero already do this.

## Building

1. `git clone --recursive https://github.com/zotero/zotero-ios.git`
1. `cd zotero-ios`
1. `./scripts/setup.sh`
1. If you have your own PSPDFKit license, add it to `licenses/licenses.plist`. Otherwise you will be using a time-limited evaluation version.
1. Open `Zotero.xcodeproj` and build the project.
