#!/bin/bash

set -eo pipefail

realpath() {
    [[ $1 = /* ]] && echo "$1" || echo "$PWD/${1#./}"
}

SCRIPT_PATH=`realpath "$0"`
SCRIPT_DIR=`dirname "$SCRIPT_PATH"`
SUBMODULE_DIR="$SCRIPT_DIR/../reader"
DESTINATION_DIR="$SCRIPT_DIR/../bundled/reader"
HASH_FILE="$DESTINATION_DIR/reader_hash.txt"
CURRENT_HASH=`git ls-tree --object-only HEAD "$SUBMODULE_DIR"`
DOWNLOAD_URL="https://zotero-download.s3.amazonaws.com/ci/reader/${CURRENT_HASH}.zip"
BUILD_SOURCE_DIR="ios"

if [ -d "$DESTINATION_DIR" ]; then
    if [ -f "$HASH_FILE" ]; then
        CACHED_HASH=`cat "$HASH_FILE"`
    else
        CACHED_HASH=0
    fi

    if [ "$CACHED_HASH" == "$CURRENT_HASH" ]; then
        echo "Build already up to date."
        exit
    else
        rm -rf "$DESTINATION_DIR"
    fi
fi

# Install a build from a directory which contains the reader's files
install_build() {
    mkdir -p "$DESTINATION_DIR"
    shopt -s dotglob
    cp -r "$1/"* "$DESTINATION_DIR"
    shopt -u dotglob

    echo "$CURRENT_HASH" > "$HASH_FILE"
    echo "Build $BUILD_SOURCE_DIR installed at $DESTINATION_DIR from hash $CURRENT_HASH"
}

# Builds are published only for commits of the official reader repository. Any other commit is built from the submodule.
build_locally() {
    # Xcode runs scripts without the paths that Homebrew installs Node.js to
    export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
    if ! command -v npm > /dev/null; then
        echo "error: There is no published reader build for $CURRENT_HASH and Node.js, which is needed to build it, was not found."
        exit 1
    fi
    if [ ! -f "$SUBMODULE_DIR/package.json" ]; then
        echo "error: The reader submodule is missing. Run: git submodule update --init --recursive"
        exit 1
    fi

    echo "Building the reader from $SUBMODULE_DIR"
    pushd "$SUBMODULE_DIR" > /dev/null
    git submodule update --init --recursive
    npm ci
    npm run build:ios
    popd > /dev/null

    install_build "$SUBMODULE_DIR/build/$BUILD_SOURCE_DIR"
}

TMP_DIR=$(mktemp -d)
echo "Created temp dir: $TMP_DIR"

echo "Downloading build from: $DOWNLOAD_URL"
if curl -fL "$DOWNLOAD_URL" -o "$TMP_DIR/build.zip"; then
    echo "Unzipping..."
    unzip -q "$TMP_DIR/build.zip" -d "$TMP_DIR/build"

    if [ ! -d "$TMP_DIR/build/$BUILD_SOURCE_DIR" ]; then
        echo "Error: $BUILD_SOURCE_DIR build not found in the archive."
        exit 1
    fi

    install_build "$TMP_DIR/build/$BUILD_SOURCE_DIR"
else
    echo "No published build for $CURRENT_HASH."
    build_locally
fi

rm -rf "$TMP_DIR"
