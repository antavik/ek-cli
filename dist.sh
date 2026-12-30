#!/bin/bash

# Builds a release into dist/: a universal (arm64 + x86_64) ek-cli, signed with
# a Developer ID certificate and notarized by Apple, packed with LICENSE and
# README.md as ek-cli_<version>_darwin_universal.tar.gz, plus checksums.txt.
# With --publish it also makes the GitHub release and updates the Homebrew
# formula in antavik/homebrew-apps.
#
#   ./dist.sh 2.0.0              or: make dist VERSION=2.0.0
#   ./dist.sh 2.0.0 --publish    or: make dist VERSION=2.0.0 PUBLISH=1
#
# Publishing tags HEAD as v<version>; HEAD must be on origin/main.
#
# The signing identity is the first "Developer ID Application" in the keychain,
# or EK_CLI_SIGN_IDENTITY. With none, or with EK_CLI_SIGN_IDENTITY=-, the build
# is ad-hoc signed and not notarized: a dry run that refuses to publish. The
# notary credentials come from a keychain profile made with
# `xcrun notarytool store-credentials` (ek-cli-notary, or EK_CLI_NOTARY_PROFILE).

set -euo pipefail

usage() {
    echo "usage: dist.sh <version> [--publish], such as 2.0.0" >&2
    exit 1
}

VERSION="${1:-}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || usage
case "${2:-}" in
    "") PUBLISH=0 ;;
    --publish) PUBLISH=1 ;;
    *) usage ;;
esac

cd "$(dirname "$0")"

# Named in full for gh: this clone has other remotes too.
REPO="antavik/ek-cli"
TAP_REPO="antavik/homebrew-apps"
TAG="v$VERSION"
NAME="ek-cli_${VERSION}_darwin_universal"
ARCHIVE="dist/$NAME.tar.gz"
NOTARY_PROFILE="${EK_CLI_NOTARY_PROFILE:-ek-cli-notary}"

SIGN_ID="${EK_CLI_SIGN_IDENTITY:-}"
if [ -z "$SIGN_ID" ]; then
    # Its hash, as a renewed certificate has the same name as the old one. awk
    # reads to the end: leaving early could SIGPIPE security under pipefail.
    SIGN_ID="$(security find-identity -v -p codesigning |
        awk '/Developer ID Application/ && !id { id = $2 } END { print id }')"
fi
if [ -n "$SIGN_ID" ] && [ "$SIGN_ID" != "-" ]; then
    SIGNED=1
    echo "==> signing identity: $SIGN_ID"
else
    SIGNED=0
    echo "==> WARNING: no Developer ID Application identity: ad-hoc build, not notarized (dry run)"
fi

# The commit that is built is the one that gets the tag, whatever HEAD is by then.
COMMIT="$(git rev-parse HEAD)"
if [ "$PUBLISH" = 1 ]; then
    [ "$SIGNED" = 1 ] || { echo "refusing to --publish an ad-hoc build" >&2; exit 1; }
    [ -z "$(git status --porcelain)" ] || { echo "commit or stash changes first" >&2; exit 1; }
    # The release tags the commit on GitHub: check here, not after a long
    # notarization.
    git fetch -q --tags origin
    git merge-base --is-ancestor "$COMMIT" origin/main ||
        { echo "HEAD is not on origin/main: merge and push it first" >&2; exit 1; }
    # A second run may finish a release of this commit, never of another one.
    if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null &&
        [ "$(git rev-list -n 1 "$TAG")" != "$COMMIT" ]; then
        echo "$TAG already tags another commit" >&2
        exit 1
    fi
fi

BUILD=(swift build -c release --arch arm64 --arch x86_64)
BINARY="$("${BUILD[@]}" --show-bin-path)/ek-cli"

# `ek-cli --version` prints Info.plist's version: set it for this build only
# and put the file back on exit.
WORK="$(mktemp -d)"
cp Info.plist "$WORK/Info.plist"
trap 'cp "$WORK/Info.plist" Info.plist; rm -rf "$WORK"' EXIT
plutil -replace CFBundleShortVersionString -string "$VERSION" Info.plist
plutil -replace CFBundleVersion -string "$VERSION" Info.plist

# SwiftPM does not link again for a changed Info.plist alone.
rm -f "$BINARY"
"${BUILD[@]}"

if [ "$SIGNED" = 1 ]; then
    # Notarization requires the hardened runtime and a secure timestamp.
    codesign --force --options runtime --timestamp \
        --entitlements ek-cli.entitlements --sign "$SIGN_ID" "$BINARY"
else
    codesign --force --sign - --entitlements ek-cli.entitlements "$BINARY"
fi
codesign --verify --strict "$BINARY"

# Stop here rather than publish a binary that is not what its name says.
lipo "$BINARY" -verify_arch arm64 x86_64
BUILT="$("$BINARY" --version)"
if [ "$BUILT" != "$VERSION" ]; then
    echo "built ek-cli says it is version '$BUILT', not '$VERSION'" >&2
    exit 1
fi

# notarytool takes an archive, not a bare binary. Nor can a bare binary carry a
# stapled ticket: Gatekeeper asks Apple for it the first time the binary runs.
if [ "$SIGNED" = 1 ]; then
    echo "==> notarizing"
    ditto -c -k "$BINARY" "$WORK/ek-cli.zip"
    RESULT="$(xcrun notarytool submit "$WORK/ek-cli.zip" \
        --keychain-profile "$NOTARY_PROFILE" --wait --output-format json)"
    STATUS="$(jq -r .status <<<"$RESULT")"
    if [ "$STATUS" != "Accepted" ]; then
        echo "notarization failed: status=$STATUS" >&2
        xcrun notarytool log "$(jq -r .id <<<"$RESULT")" \
            --keychain-profile "$NOTARY_PROFILE" || true
        exit 1
    fi
fi

# The archive holds one folder. dist/ keeps the newest archive only.
mkdir -p dist "$WORK/$NAME"
rm -f dist/*.tar.gz dist/checksums.txt
cp "$BINARY" LICENSE README.md "$WORK/$NAME/"
# No extended attributes or local user names in the archive.
COPYFILE_DISABLE=1 tar --no-xattrs --numeric-owner -C "$WORK" -czf "$ARCHIVE" "$NAME"

(cd dist && shasum -a 256 "$NAME.tar.gz" > checksums.txt)
cat dist/checksums.txt

if [ "$PUBLISH" != 1 ]; then
    echo "==> dry run complete (pass --publish to release it and update the formula)"
    exit 0
fi

if [ "$(git rev-parse HEAD)" != "$COMMIT" ]; then
    echo "HEAD moved during the build: nothing was published" >&2
    exit 1
fi

echo "==> publishing $TAG"
NOTES="Signed with a Developer ID certificate and notarized by Apple. macOS 15 or later.

- **Homebrew:** \`brew install antavik/apps/ek-cli\`
- **Direct download:** unpack the archive and move \`ek-cli\` into a folder on your \`PATH\`."
if gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1; then
    # Never replaced: the formula may already carry its checksum. This run
    # only finishes the formula.
    echo "==> $TAG is already released: its archive is kept"
else
    # With the files in the same call, the release is not public before they
    # are uploaded.
    gh release create "$TAG" "$ARCHIVE" dist/checksums.txt --repo "$REPO" --target "$COMMIT" \
        --title "ek-cli $VERSION" --notes "$NOTES" --generate-notes
fi

# The checksum of what users download, which also proves it can be downloaded.
URL="https://github.com/$REPO/releases/download/$TAG/$NAME.tar.gz"
SHA="$(curl -fsSL "$URL" | shasum -a 256 | awk '{ print $1 }')"

# The formula in the tap: see packaging/ek-cli.rb.
TAP="$WORK/tap"
FORMULA="$TAP/Formula/ek-cli.rb"
gh repo clone "$TAP_REPO" "$TAP" -- --depth=1 >/dev/null
if [ ! -f "$FORMULA" ]; then
    mkdir -p "$TAP/Formula"
    cp packaging/ek-cli.rb "$FORMULA"
fi
sed -i '' -E \
    -e "s|^( *url )\".*\"|\1\"$URL\"|" \
    -e "s|^( *version )\".*\"|\1\"$VERSION\"|" \
    -e "s|^( *sha256 )\".*\"|\1\"$SHA\"|" "$FORMULA"
# A line that sed did not find would leave the formula on an older release.
for VALUE in "$URL" "version \"$VERSION\"" "$SHA"; do
    grep -qF "$VALUE" "$FORMULA" || { echo "formula has no line for: $VALUE" >&2; exit 1; }
done
git -C "$TAP" add Formula/ek-cli.rb
if git -C "$TAP" diff --cached --quiet; then
    echo "==> formula already at $VERSION, nothing to push"
else
    git -C "$TAP" commit -q -m "ek-cli $VERSION"
    git -C "$TAP" push -q
    echo "==> formula updated to $VERSION"
fi
echo "==> done"
