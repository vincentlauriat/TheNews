#!/usr/bin/env bash
# Build → sign (Developer ID + Hardened Runtime) → DMG → notarize → staple →
# Sparkle-sign + appcast. macOS-only (iOS/watchOS/tvOS ship via Xcode/TestFlight).
#
# Usage:   ./Scripts/release.sh <version>
# Example: ./Scripts/release.sh 1.0.0
#
# Reuses Vincent's shared Apple credentials (same account for all Mac apps):
#   - Developer ID Application: Vincent LAURIAT (KFLACS69T9)
#   - notary keychain profile "AppliMacVincentGithub" (apple-id vincent@lauriat.fr)
# If you ever need to recreate the profile:
#   xcrun notarytool store-credentials "AppliMacVincentGithub" \
#     --apple-id "vincent@lauriat.fr" --team-id "KFLACS69T9"
#
# ┌──────────────────────────────────────────────────────────────────────────┐
# │ SPARKLE SIGNING KEY — DO NOT REGENERATE                                    │
# │                                                                            │
# │ Updates are EdDSA-signed with the private key in the login keychain under  │
# │ account "TheNews" (used by sign_update below). Its public half is         │
# │ embedded as SUPublicEDKey in project.yml (key regenerated 2026-12-03 for  │
# │ 1.6.0 after the original was lost; backup: ~/Documents/SparkleKeys/       │
# │ TheNews-sparkle-private-key.txt):                                          │
# │     CECmoOCX3/mIy04HwXobb1uPghXOs22D6Vg3VZoOooA=                          │
# │                                                                            │
# │ NEVER run `generate_keys` again or import a new key into this account, and │
# │ NEVER change SUPublicEDKey — every already-installed app would reject all  │
# │ future auto-updates (this bit MarkdownViewer once; see its release.sh).   │
# │ Back this key up (`generate_keys -x backup.txt --account TheNews`)         │
# │ somewhere safe so it can never be lost.                                   │
# └──────────────────────────────────────────────────────────────────────────┘
#
# Overridable via env: APP_NAME, SCHEME, PROJECT, SIGNING_IDENTITY, NOTARY_PROFILE
set -euo pipefail

# Notary credentials: an App Store Connect API key (.p8) when NOTARY_KEY_ID, NOTARY_ISSUER_ID and
# NOTARY_KEY_PATH are set or read from ~/.config/notarytool/api-key.env (it survives a keychain
# reset); otherwise the keychain profile given as first argument. Usage: notary_run <profile> <args>
notary_run() {
  _np="$1"; shift
  _nf="${NOTARY_ENV_FILE:-$HOME/.config/notarytool/api-key.env}"
  if [ -z "${NOTARY_KEY_ID:-}" ] && [ -f "$_nf" ]; then . "$_nf"; fi
  if [ -n "${NOTARY_KEY_ID:-}" ]; then
    xcrun notarytool "$@" --key "${NOTARY_KEY_PATH/#\~/$HOME}" --key-id "$NOTARY_KEY_ID" --issuer "${NOTARY_ISSUER_ID:-}"
  else
    xcrun notarytool "$@" --keychain-profile "$_np"
  fi
}

VERSION="${1:-}"
if [ -z "$VERSION" ]; then
  echo "usage: $0 <version>   (e.g. $0 1.0.0)" >&2
  exit 1
fi

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

# ── Project identity (bootstrap.sh rewrites these when you clone the template) ──
APP_NAME="${APP_NAME:-TheNews}"      # PRODUCT_NAME / .app bundle name
SCHEME="${SCHEME:-TheNews}"           # macOS scheme (see project.yml)
PROJECT="${PROJECT:-TheNews.xcodeproj}"

DMG_SLUG="$(echo "$APP_NAME" | tr -d ' ')"
DMG_VOLNAME="$APP_NAME $VERSION"
RELEASE_DIR="$ROOT/release"
mkdir -p "$RELEASE_DIR"
DMG="$RELEASE_DIR/$DMG_SLUG-$VERSION.dmg"
SIGNING_IDENTITY="${SIGNING_IDENTITY:-Developer ID Application: Vincent LAURIAT (KFLACS69T9)}"
NOTARY_PROFILE="${NOTARY_PROFILE:-AppliMacVincentGithub}"
BUILD_NUMBER="$(git rev-list --count HEAD 2>/dev/null || echo 1)"

echo "▶︎ Releasing $APP_NAME $VERSION (build $BUILD_NUMBER)"

# 1. Regenerate the Xcode project from project.yml
echo "▶︎ xcodegen generate"
xcodegen generate >/dev/null

# 2. Build Release. CODE_SIGNING_ALLOWED=NO avoids the macOS Sequoia
#    com.apple.provenance xattr that breaks CLI codesign; we sign manually below.
echo "▶︎ xcodebuild Release"
xcodebuild -project "$PROJECT" -scheme "$SCHEME" -configuration Release \
  -derivedDataPath build \
  MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
  CODE_SIGNING_ALLOWED=NO \
  build >/dev/null
APP="$ROOT/build/Build/Products/Release/$APP_NAME.app"
[ -d "$APP" ] || { echo "✗ App not found: $APP" >&2; exit 1; }

# 3. Stage to a clean dir, stripping extended attributes
STAGING_DIR="$(mktemp -d)"
trap 'rm -rf "$STAGING_DIR"' EXIT
STAGING="$STAGING_DIR/$APP_NAME.app"
ditto --norsrc --noextattr --noacl "$APP" "$STAGING"

# 4. Codesign the app with Hardened Runtime + secure timestamp (retry: Apple TS is flaky)
codesign_ts() {
  local target="$1" entitlements="${2:-}" i
  local args=(--force --options runtime --timestamp --sign "$SIGNING_IDENTITY")
  [ -n "$entitlements" ] && args+=(--entitlements "$entitlements")
  for i in 1 2 3 4 5; do
    if codesign "${args[@]}" "$target"; then
      return 0
    fi
    echo "  …codesign retry $i/5 (timestamp server) in 5s" >&2
    sleep 5
  done
  echo "✗ codesign failed for $target" >&2
  return 1
}
echo "▶︎ codesign (Developer ID, Hardened Runtime)"
# Sign nested code first — codesign refuses to seal a wrapping bundle whose
# embedded components aren't already signed. Deepest first: Sparkle's own
# nested binaries, then the WidgetKit extension, then the app itself.
SPARKLE_FW="$STAGING/Contents/Frameworks/Sparkle.framework"
if [ -d "$SPARKLE_FW" ]; then
  echo "  … signing Sparkle.framework nested binaries"
  SPARKLE_VER="$SPARKLE_FW/Versions/B"
  codesign_ts "$SPARKLE_VER/Autoupdate"
  codesign_ts "$SPARKLE_VER/XPCServices/Downloader.xpc"
  codesign_ts "$SPARKLE_VER/XPCServices/Installer.xpc"
  codesign_ts "$SPARKLE_VER/Updater.app"
  codesign_ts "$SPARKLE_FW"
fi
if [ -d "$STAGING/Contents/PlugIns" ]; then
  while IFS= read -r -d '' appex; do
    echo "  … signing $(basename "$appex")"
    codesign_ts "$appex"
  done < <(find "$STAGING/Contents/PlugIns" -maxdepth 1 -name "*.appex" -print0)
fi
# Embedded screensaver (cf. project.yml postbuildScripts) — a nested bundle in
# Resources, not covered by the app's own codesign pass. Needs its own
# entitlements (sandboxed .saver, distinct from the host app's).
SCREENSAVER="$STAGING/Contents/Resources/TheNewsBriefing.saver"
if [ -d "$SCREENSAVER" ]; then
  echo "  … signing TheNewsBriefing.saver (embedded screensaver)"
  codesign_ts "$SCREENSAVER" "$ROOT/TheNewsScreenSaver/TheNewsScreenSaver.entitlements"
fi
codesign_ts "$STAGING"
codesign --verify --strict --deep --verbose=1 "$STAGING"

# 5. Build the DMG with a custom Finder layout
echo "▶︎ build DMG"
DMG_LAYOUT="$STAGING_DIR/dmg-layout"
mkdir -p "$DMG_LAYOUT/.background"
ditto --norsrc --noextattr --noacl "$STAGING" "$DMG_LAYOUT/$APP_NAME.app"
ln -s /Applications "$DMG_LAYOUT/Applications"
"$ROOT/Scripts/make-dmg-background.swift" "$DMG_LAYOUT/.background/background.png" >/dev/null

RW_DMG="$STAGING_DIR/temp.dmg"
hdiutil create -volname "$DMG_VOLNAME" -srcfolder "$DMG_LAYOUT" \
  -fs HFS+ -format UDRW -ov "$RW_DMG" >/dev/null

MOUNT="$(hdiutil attach -nobrowse -noverify -noautoopen "$RW_DMG" | awk -F '\t' 'END {print $NF}')"
osascript <<APPLESCRIPT >/dev/null || true
tell application "Finder"
    tell disk "$DMG_VOLNAME"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {200, 100, 740, 480}
        set view_options to the icon view options of container window
        set arrangement of view_options to not arranged
        set icon size of view_options to 128
        set background picture of view_options to file ".background:background.png"
        set position of item "$APP_NAME.app" of container window to {140, 200}
        set position of item "Applications" of container window to {400, 200}
        update without registering applications
        delay 1
        close
    end tell
end tell
APPLESCRIPT
sync
hdiutil detach "$MOUNT" -quiet
hdiutil convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -ov -o "$DMG" >/dev/null

# 6. Notarize + staple
if ! notary_run "$NOTARY_PROFILE" history >/dev/null 2>&1; then
  cat >&2 <<EOF
✗ Notary profile "$NOTARY_PROFILE" not found.
  Create it once (interactive):
    xcrun notarytool store-credentials "$NOTARY_PROFILE" \\
      --apple-id "vincent@lauriat.fr" --team-id "KFLACS69T9"
  The DMG was built and signed at: $DMG (NOT yet notarized).
EOF
  exit 1
fi
echo "▶︎ notarize (this takes a few minutes)"
notary_run "$NOTARY_PROFILE" submit "$DMG" --wait
echo "▶︎ staple"
xcrun stapler staple "$DMG"
xcrun stapler validate "$DMG"

# 7. Sign the DMG with the Sparkle EdDSA key and write appcast.xml so the
# in-app updater (Sparkle 2) can serve this version.
SPARKLE_VERSION="2.9.1"
SPARKLE_TOOLS="$ROOT/.sparkle-tools"
if [ ! -x "$SPARKLE_TOOLS/bin/sign_update" ]; then
  echo "▶︎ fetching Sparkle $SPARKLE_VERSION tools (one-time setup)"
  mkdir -p "$SPARKLE_TOOLS"
  curl -fsSL "https://github.com/sparkle-project/Sparkle/releases/download/$SPARKLE_VERSION/Sparkle-$SPARKLE_VERSION.tar.xz" \
    | tar -xJ -C "$SPARKLE_TOOLS"
fi

echo "▶︎ Sparkle-signing $DMG"
# sign_update prints: sparkle:edSignature="..." length="<bytes>" — don't add
# our own length= on <enclosure>, that would duplicate the attribute.
SPARKLE_SIG_LINE="$("$SPARKLE_TOOLS/bin/sign_update" --account TheNews "$DMG")"

echo "▶︎ writing $ROOT/appcast.xml (sparkle:version=$BUILD_NUMBER)"
PUB_DATE="$(date -R)"
cat > "$ROOT/appcast.xml" <<APPCAST
<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>TheNews</title>
    <link>https://raw.githubusercontent.com/vincentlauriat/TheNews/main/appcast.xml</link>
    <description>TheNews release feed</description>
    <language>fr</language>
    <item>
      <title>v$VERSION</title>
      <pubDate>$PUB_DATE</pubDate>
      <sparkle:version>$BUILD_NUMBER</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <sparkle:releaseNotesLink>https://github.com/vincentlauriat/TheNews/releases/tag/v$VERSION</sparkle:releaseNotesLink>
      <enclosure
        url="https://github.com/vincentlauriat/TheNews/releases/download/v$VERSION/$(basename "$DMG")"
        type="application/octet-stream"
        $SPARKLE_SIG_LINE />
    </item>
  </channel>
</rss>
APPCAST

SIZE="$(du -h "$DMG" | cut -f1 | tr -d ' ')"
echo
echo "✅ Built, signed, notarized, stapled & Sparkle-signed: $(basename "$DMG") ($SIZE)"
echo "✅ appcast.xml written for v$VERSION"
echo
echo "Publish on GitHub, then push the appcast so existing installs see the update:"
echo "  gh release create v$VERSION \"$DMG\" --title \"v$VERSION\" --generate-notes"
echo "  git add appcast.xml && git commit -m 'docs: appcast for v$VERSION' && git push"
