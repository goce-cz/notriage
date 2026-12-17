#!/bin/zsh
# Publish a GitHub release with the built app zipped: scripts/release.sh v0.1.0
# Builds the app (Apple silicon), zips it to build/Notriage.zip and attaches it to a new release.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${1:?usage: scripts/release.sh v0.1.0}"
[[ -z "$(git status --porcelain)" ]] || { echo "Commit or stash your changes first." >&2; exit 1; }
scripts/make-app.sh >/dev/null
codesign --verify --deep build/Notriage.app
ZIP="build/Notriage.zip"
rm -f "$ZIP"
ditto -c -k --keepParent build/Notriage.app "$ZIP"
gh release create "$VERSION" "$ZIP" --title "Notriage $VERSION" --notes "Apple silicon, macOS 14 or later. Needs the gh command line tool, signed in.

Install from Terminal (a browser download gets blocked by macOS, this does not):

    curl -L -o Notriage.zip https://github.com/goce-cz/notriage/releases/download/$VERSION/Notriage.zip
    ditto -x -k Notriage.zip /Applications
    open /Applications/Notriage.app

If you downloaded the zip in a browser, run this once after unzipping:

    xattr -dr com.apple.quarantine Notriage.app"
