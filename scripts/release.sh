#!/bin/zsh
# Builds, notarizes and (with --publish) releases Afterimage from the command line.
#
#   scripts/release.sh            # build, notarize, staple, package into build/ship-<version>/
#   scripts/release.sh --publish  # ...then create the GitHub release v<version>
#
# Before running: bump MARKETING_VERSION and CURRENT_PROJECT_VERSION in project.yml
# and add a "## X" section to CHANGELOG.md, which becomes the release notes.
#
# One-time setup, all outside the repo:
#  - A "Developer ID Application" certificate (with its private key) in your login keychain.
#  - A Developer ID provisioning profile for com.leohanon.Afterimage containing that
#    certificate, installed in ~/Library/Developer/Xcode/UserData/Provisioning Profiles.
#    The app needs it for the system-extension entitlement; the extension needs none.
#    PROFILE_NAME is its name (default "Afterimage Developer ID").
#  - An App Store Connect API key for notarizing: ASC_ENV (default
#    ~/.config/afterimage/asc.env) is a file that sets ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH.
#  - Sparkle's update-signing key in your login keychain under the account "afterimage"
#    (made with Sparkle's `generate_keys --account afterimage`). Its public half is
#    SUPublicEDKey in App/Updates-Info.plist; installed copies only accept updates signed with it.
#
# The release carries appcast.xml, the feed the app's updater reads from
# releases/latest/download/appcast.xml, so publishing a release is all it takes
# for installed copies to offer the update. This builds the downloadable app (scheme
# Afterimage); the App Store build is the AfterimageAppStore scheme, without the updater.
set -euo pipefail

PUBLISH=false
[[ "${1:-}" == "--publish" ]] && PUBLISH=true

cd "${0:A:h}/.."
ROOT=$PWD

PROFILE_NAME=${PROFILE_NAME:-Afterimage Developer ID}
ASC_ENV=${ASC_ENV:-$HOME/.config/afterimage/asc.env}
[[ -f "$ASC_ENV" ]] || { echo "✗ Missing $ASC_ENV (set ASC_ENV to a file with ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH)" >&2; exit 1; }
set -a; source "$ASC_ENV"; set +a
: "${ASC_KEY_ID:?not set by $ASC_ENV}" "${ASC_ISSUER_ID:?not set by $ASC_ENV}" "${ASC_KEY_PATH:?not set by $ASC_ENV}"

VERSION=$(sed -nE 's/^ *MARKETING_VERSION: *"?([^"]+)"? *$/\1/p' project.yml)
BUILD=$(sed -nE 's/^ *CURRENT_PROJECT_VERSION: *"?([^"]+)"? *$/\1/p' project.yml)
TAG="v$VERSION"
echo "→ Afterimage $VERSION ($BUILD)"

# Release notes: this version's section of CHANGELOG.md, a Markdown list.
NOTES=$(awk -v h="## $VERSION" '
  $0 == h { on = 1; next }
  on && /^## / { exit }
  on && NF { print }
' CHANGELOG.md)
[[ -n "$NOTES" ]] || { echo "✗ No \"## $VERSION\" section in CHANGELOG.md" >&2; exit 1; }

if $PUBLISH; then
  gh release view "$TAG" >/dev/null 2>&1 && { echo "✗ Release $TAG already exists. Bump the version in project.yml." >&2; exit 1; }
  [[ -z "$(git status --porcelain)" ]] || { echo "✗ Commit your changes first: the release is tagged at HEAD." >&2; exit 1; }
  git fetch -q origin
  [[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] || { echo "✗ HEAD isn't origin/main. Merge and pull first." >&2; exit 1; }
fi

OUT="$ROOT/build/ship-$VERSION"
rm -rf "$OUT"; mkdir -p "$OUT"

# The Xcode project is generated: without this, a version bump in project.yml is ignored.
xcodegen generate >/dev/null

echo "→ Archiving"
xcodebuild -project Afterimage.xcodeproj -scheme Afterimage -configuration Release \
  -archivePath "$OUT/Afterimage.xcarchive" -allowProvisioningUpdates \
  archive -quiet

ARCHIVED=$(/usr/libexec/PlistBuddy -c "Print :ApplicationProperties:CFBundleShortVersionString" "$OUT/Afterimage.xcarchive/Info.plist")
[[ "$ARCHIVED" == "$VERSION" ]] || { echo "✗ Archive says $ARCHIVED, expected $VERSION" >&2; exit 1; }

echo "→ Signing with Developer ID"
cat > "$OUT/ExportOptions.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>developer-id</string>
  <key>destination</key><string>export</string>
  <key>signingStyle</key><string>manual</string>
  <key>signingCertificate</key><string>Developer ID Application</string>
  <key>teamID</key><string>7BR5ZAMV2Z</string>
  <key>provisioningProfiles</key><dict>
    <key>com.leohanon.Afterimage</key><string>$PROFILE_NAME</string>
  </dict>
</dict></plist>
EOF
xcodebuild -exportArchive -archivePath "$OUT/Afterimage.xcarchive" -exportOptionsPlist "$OUT/ExportOptions.plist" \
  -exportPath "$OUT/export" -quiet
APP="$OUT/export/Afterimage.app"

echo "→ Notarizing (usually a few minutes)"
ditto -c -k --keepParent "$APP" "$OUT/notarize.zip"
xcrun notarytool submit "$OUT/notarize.zip" --key "$ASC_KEY_PATH" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID" --wait \
  | tee "$OUT/notarize.log"
grep -q "status: Accepted" "$OUT/notarize.log" || { echo "✗ Notarization failed; see $OUT/notarize.log and 'xcrun notarytool log <id>'" >&2; exit 1; }
xcrun stapler staple -q "$APP"
spctl -a -vv "$APP" 2>&1 | grep -q "source=Notarized Developer ID" || { echo "✗ Gatekeeper doesn't accept the stapled app" >&2; exit 1; }
rm "$OUT/notarize.zip"

echo "→ Packaging"
ditto -c -k --keepParent "$APP" "$OUT/Afterimage.zip"
zsh scripts/make-dmg.sh "$APP" "$OUT/Afterimage.dmg"

echo "→ Signing the update feed"
find_sign_update() { find "$ROOT/build/SourcePackages" -path "*artifacts/sparkle/Sparkle/bin/sign_update" 2>/dev/null | head -1; }
SIGN_UPDATE=$(find_sign_update)
if [[ -z "$SIGN_UPDATE" ]]; then
  xcodebuild -resolvePackageDependencies -project Afterimage.xcodeproj -scheme Afterimage -derivedDataPath "$ROOT/build" -quiet
  SIGN_UPDATE=$(find_sign_update)
fi
SIGNATURE=$("$SIGN_UPDATE" --account afterimage "$OUT/Afterimage.dmg")  # sparkle:edSignature="…" length="…"
[[ "$SIGNATURE" == *edSignature* ]] || { echo "✗ sign_update failed: $SIGNATURE" >&2; exit 1; }
NOTES_HTML="<ul>$(print -r -- "$NOTES" | sed -E 's#^- (.*)$#<li>\1</li>#' | tr -d '\n')</ul>"
PUBDATE=$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")
cat > "$OUT/appcast.xml" <<APPCAST
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Afterimage</title>
    <item>
      <title>Afterimage $VERSION</title>
      <pubDate>$PUBDATE</pubDate>
      <sparkle:version>$BUILD</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <description><![CDATA[$NOTES_HTML]]></description>
      <enclosure url="https://github.com/leohanon/afterimage/releases/download/$TAG/Afterimage.dmg" type="application/octet-stream" $SIGNATURE />
    </item>
  </channel>
</rss>
APPCAST
xmllint --noout "$OUT/appcast.xml"

if ! $PUBLISH; then
  echo "✓ Built $OUT/Afterimage.dmg, Afterimage.zip and appcast.xml. Run again with --publish to release $TAG."
  exit 0
fi

echo "→ Publishing $TAG"
gh release create "$TAG" "$OUT/Afterimage.dmg" "$OUT/Afterimage.zip" "$OUT/appcast.xml" --target "$(git rev-parse HEAD)" \
  --title "Afterimage $VERSION" --notes "$NOTES

Updating: choose Check for Updates… in the Afterimage menu (from 1.3 on), or quit Afterimage, open the disk image, drag Afterimage to Applications and choose Replace, then open it. macOS may ask you to approve the camera again in System Settings. Then choose Afterimage again in your video app, or reopen that app."
echo "✓ Released $TAG. The site's Download button now serves it, and installed copies will offer it as an update."
