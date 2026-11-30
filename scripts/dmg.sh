#!/bin/bash
# Turns build/Greenroom.app (from scripts/bundle.sh) into build/Greenroom-VERSION.dmg.
#   scripts/dmg.sh [--identity NAME] [--notarize | --only-notarize]
# --identity  sign the disk image (use the identity the app was signed with)
# --notarize  build the image, have Apple notarize it and staple the ticket to it. One submission: Apple's ticket
#             for the image covers the app inside, which is checked at the end. The app itself is not stapled (that
#             took a second wait for Apple, as long as the first); the image is, and it is what people download.
#             Needs a Developer ID identity and credentials for notarytool, either
#               NOTARY_PROFILE   a keychain profile (`xcrun notarytool store-credentials NAME ...`), or
#               NOTARY_KEY, NOTARY_KEY_ID, NOTARY_ISSUER_ID   an App Store Connect API key file and its ids
# --only-notarize  the same for the image that is there already, without building it again: release.yml builds the
#             image, starts this, and makes the delta updates while Apple answers. The app is not touched, so what
#             was made from it meanwhile stays right.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
IDENTITY=; NOTARIZE=; BUILD=1
while [[ $# -gt 0 ]]; do case "$1" in
  --identity) IDENTITY=$2; shift 2 ;;
  --notarize) NOTARIZE=1; shift ;;
  --only-notarize) NOTARIZE=1; BUILD=; shift ;;
  *) echo "unknown option $1" >&2; exit 2 ;;
esac; done
APP="$ROOT/build/Greenroom.app"
[[ -d "$APP" ]] || { echo "error: run scripts/bundle.sh first" >&2; exit 1; }
codesign --verify --deep --strict "$APP" || { echo "error: the app's signature does not verify; run scripts/bundle.sh again" >&2; exit 1; }
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")
DMG="$ROOT/build/Greenroom-$VERSION.dmg"

notary() { # FILE
  local auth
  if [[ -n "${NOTARY_PROFILE:-}" ]]; then auth=(--keychain-profile "$NOTARY_PROFILE")
  elif [[ -n "${NOTARY_KEY:-}" ]]; then auth=(--key "$NOTARY_KEY" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID")
  else echo "error: set NOTARY_PROFILE, or NOTARY_KEY with NOTARY_KEY_ID and NOTARY_ISSUER_ID" >&2; exit 1; fi
  local out; out=$(xcrun notarytool submit "$1" "${auth[@]}" --wait --output-format json)
  echo "$out"
  if ! grep -q '"status" *: *"Accepted"' <<<"$out"; then
    local id; id=$(sed -n 's/.*"id" *: *"\([^"]*\)".*/\1/p' <<<"$out" | head -1)
    [[ -n "$id" ]] && xcrun notarytool log "$id" "${auth[@]}" >&2 || true
    echo "error: notarization of $(basename "$1") was not accepted" >&2; exit 1
  fi
}

if [[ -n "$NOTARIZE" ]]; then
  [[ -n "$IDENTITY" ]] || { echo "error: --notarize needs --identity (a Developer ID Application identity)" >&2; exit 1; }
  signer=$(codesign -dvv "$APP" 2>&1 || true)
  [[ "$signer" == *"Authority=Developer ID Application"* ]] \
    || { echo "error: the app is not signed with a Developer ID identity; Apple will refuse it" >&2; exit 1; }
fi

STAGE=$(mktemp -d); MNT=; trap '[[ -z "$MNT" ]] || hdiutil detach -quiet "$MNT" 2>/dev/null || true; rm -rf "$STAGE"' EXIT
if [[ -n "$BUILD" ]]; then
  # The image: the app and a link to /Applications, compressed with LZFSE (macOS 10.11+ reads it).
  cp -Rc "$APP" "$STAGE/Greenroom.app"
  ln -s /Applications "$STAGE/Applications"
  rm -f "$DMG"
  hdiutil create -quiet -volname "Greenroom $VERSION" -srcfolder "$STAGE" -fs HFS+ -format ULFO -ov "$DMG"

  if [[ -n "$IDENTITY" ]]; then
    ts=(); [[ "$IDENTITY" == - ]] || ts=(--timestamp)
    codesign --force --sign "$IDENTITY" ${ts[@]+"${ts[@]}"} "$DMG"   # (an empty array is unset to bash 3.2)
  fi
else
  [[ -f "$DMG" ]] || { echo "error: --only-notarize needs $DMG: run scripts/dmg.sh --identity NAME first" >&2; exit 1; }
  codesign --verify "$DMG" || { echo "error: $DMG is not signed: run scripts/dmg.sh --identity NAME first" >&2; exit 1; }
fi
if [[ -n "$NOTARIZE" ]]; then
  notary "$DMG"
  xcrun stapler staple "$DMG"
  spctl --assess --type open --context context:primary-signature -v "$DMG"
  # The app inside was sent only as part of the image: Gatekeeper has to take it as notarized too.
  MNT="$STAGE/mnt"; mkdir "$MNT"
  hdiutil attach -quiet -nobrowse -readonly -mountpoint "$MNT" "$DMG"
  inside=$(spctl --assess --type execute -vv "$MNT/Greenroom.app" 2>&1) || { echo "$inside" >&2; echo "error: Gatekeeper refuses the app inside the image" >&2; exit 1; }
  echo "$inside"
  grep -q "source=Notarized Developer ID" <<<"$inside" || { echo "error: the app inside the image is not taken as notarized" >&2; exit 1; }
  hdiutil detach -quiet "$MNT"; MNT=
fi
hdiutil verify -quiet "$DMG"
(cd "$ROOT/build" && shasum -a 256 "$(basename "$DMG")" > "$(basename "$DMG").sha256")
echo "$DMG ($(du -h "$DMG" | cut -f1))"
