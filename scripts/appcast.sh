#!/bin/bash
# Generates appcast.xml and Sparkle binary .delta updates from a newly built DMG and previous releases.
#
#   scripts/appcast.sh --dmg PATH --download-url-prefix URL [options]
#
# Options:
#   --dmg PATH                  newly built Greenroom-VERSION.dmg (required)
#   --download-url-prefix URL   base URL where the DMG and .delta files will be hosted (required)
#   --out DIR                   output directory for appcast.xml and *.delta (default: build/appcast)
#   --feed DIR                  keep the working feed (the DMGs, the deltas, Sparkle's cache of unpacked apps) in DIR
#                               for a second run. release.yml runs this once on the image before Apple has notarized
#                               it, which makes the deltas (minutes), and again on the stapled image with --restamp.
#   --restamp                   with the --feed an earlier run kept: no new appcast, that run's made true of --dmg, the
#                               same image stapled. The deltas depend on the app alone, which stapling does not touch;
#                               the image's length and signature are new. A second generate_appcast took half a minute.
#   --previous-dir DIR          local directory of previous Greenroom-*.dmg files to diff against
#   --fetch-previous N          download the last N published GitHub releases' DMGs to diff against (default: 0)
#   --repo OWNER/NAME           GitHub repo for --fetch-previous (default: aglose/greenroom)
#   --exclude-tag TAG           release tag to skip when fetching previous releases
#   --max-deltas N              maximum number of delta updates to generate (default: 5)
#   --ed-key-file PATH          EdDSA private key file, or "-" to read from stdin
#   --account NAME              keychain account for the EdDSA private key (local runs)
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SPARKLE="$ROOT/.build/artifacts/sparkle/Sparkle/bin"

DMG=; PREFIX=; OUT="$ROOT/build/appcast"; KEEP=; RESTAMP=
PREVIOUS_DIR=; FETCH_PREVIOUS=0; REPO="aglose/greenroom"; EXCLUDE_TAG=
MAX_DELTAS=5; ED_KEY_FILE=; ACCOUNT=

while [[ $# -gt 0 ]]; do case "$1" in
  --dmg) DMG=$2; shift 2 ;;
  --download-url-prefix) PREFIX=$2; shift 2 ;;
  --out) OUT=$2; shift 2 ;;
  --feed) KEEP=$2; shift 2 ;;
  --restamp) RESTAMP=1; shift ;;
  --previous-dir) PREVIOUS_DIR=$2; shift 2 ;;
  --fetch-previous) FETCH_PREVIOUS=$2; shift 2 ;;
  --repo) REPO=$2; shift 2 ;;
  --exclude-tag) EXCLUDE_TAG=$2; shift 2 ;;
  --max-deltas) MAX_DELTAS=$2; shift 2 ;;
  --ed-key-file) ED_KEY_FILE=$2; shift 2 ;;
  --account) ACCOUNT=$2; shift 2 ;;
  *) echo "unknown option $1" >&2; exit 2 ;;
esac; done

[[ -n "$DMG" && -f "$DMG" ]] || { echo "error: --dmg PATH is required and must exist" >&2; exit 2; }
[[ -n "$PREFIX" ]] || { echo "error: --download-url-prefix URL is required" >&2; exit 2; }
[[ -x "$SPARKLE/generate_appcast" ]] || { echo "error: $SPARKLE/generate_appcast not found (run swift build first)" >&2; exit 1; }
[[ "$PREFIX" == */ ]] || PREFIX="$PREFIX/"
[[ -z "$RESTAMP" || -f "$KEEP/appcast.xml" ]] || { echo "error: --restamp needs the --feed DIR an earlier run kept, with its appcast.xml" >&2; exit 2; }

WORK=$(mktemp -d "${TMPDIR:-/tmp}/greenroom-appcast.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

FEED="${KEEP:-$WORK/feed}"
mkdir -p "$FEED"
[[ -n "$RESTAMP" ]] || rm -f "$FEED/appcast.xml"   # an earlier run's: written afresh, for the image as it is now

# Capture piped key before any subcommand (such as gh) can touch stdin.
KEY_ARGS=()
if [[ -n "$ED_KEY_FILE" ]]; then
  if [[ "$ED_KEY_FILE" == - ]]; then
    KEY_TMP="$WORK/ed.key"
    (umask 077 && cat > "$KEY_TMP")
    [[ -s "$KEY_TMP" ]] || { echo "error: empty EdDSA key on stdin" >&2; exit 1; }
    KEY_ARGS=(--ed-key-file "$KEY_TMP")
  else
    KEY_ARGS=(--ed-key-file "$ED_KEY_FILE")
  fi
elif [[ -n "$ACCOUNT" ]]; then
  KEY_ARGS=(--account "$ACCOUNT")
fi

copy_dmg() { # SRC DST
  cp -c "$1" "$2" 2>/dev/null || cp "$1" "$2"
}

DMG_NAME=$(basename "$DMG")
enclosure() { { grep -oE "<enclosure[^>]*/$1\"[^>]*>" "$FEED/appcast.xml" || true; } | head -1; }
signature() { enclosure "$1" | sed -n 's/.*sparkle:edSignature="\([^"]*\)".*/\1/p'; }
if [[ -n "$RESTAMP" ]]; then
  # The key is the one the earlier run signed with, which generate_appcast took only as the app's SUPublicEDKey: what
  # it said of the image as it was holds with this key.
  [[ -f "$FEED/$DMG_NAME" && -n "$(signature "$DMG_NAME")" ]] || { echo "error: --restamp: $FEED has no signed $DMG_NAME from an earlier run" >&2; exit 1; }
  "$SPARKLE/sign_update" --verify "${KEY_ARGS[@]}" "$FEED/$DMG_NAME" "$(signature "$DMG_NAME")" </dev/null \
    || { echo "error: --restamp: the key is not the one the earlier run signed $DMG_NAME with" >&2; exit 1; }
fi
rm -f "$FEED/$DMG_NAME"
copy_dmg "$DMG" "$FEED/$DMG_NAME"

shopt -s nullglob
if [[ -n "$RESTAMP" ]]; then
  # sign_update gives the attributes as the enclosure has them: sparkle:edSignature="..." length="..."
  stamp=$("$SPARKLE/sign_update" "${KEY_ARGS[@]}" "$FEED/$DMG_NAME" </dev/null)
  sig=$(sed -n 's/.*sparkle:edSignature="\([^"]*\)".*/\1/p' <<<"$stamp"); len=$(sed -n 's/.* length="\([0-9]*\)".*/\1/p' <<<"$stamp")
  [[ -n "$sig" && -n "$len" ]] || { echo "error: sign_update gave no signature and length for $DMG_NAME: $stamp" >&2; exit 1; }
  NAME="$DMG_NAME" SIG="$sig" LEN="$len" perl -pi -e \
    's{(<enclosure[^>]*/\Q$ENV{NAME}\E"[^>]*>)}{my $e = $1; $e =~ s/ length="\d*"/ length="$ENV{LEN}"/; $e =~ s/ sparkle:edSignature="[^"]*"/ sparkle:edSignature="$ENV{SIG}"/; $e}e' \
    "$FEED/appcast.xml"
  echo "restamped $DMG_NAME in appcast.xml: $len bytes, signature $sig" >&2
elif [[ -n "$PREVIOUS_DIR" && -d "$PREVIOUS_DIR" ]]; then
  for prev in "$PREVIOUS_DIR"/*.dmg; do
    base=$(basename "$prev")
    [[ "$base" == "$DMG_NAME" ]] && continue
    copy_dmg "$prev" "$FEED/$base"
  done
fi

if [[ -z "$RESTAMP" ]] && (( FETCH_PREVIOUS > 0 )); then
  if ! command -v gh >/dev/null 2>&1; then
    echo "warning: gh not installed; skipping previous release fetch for delta updates" >&2
  else
    fetched=0
    tags=$(gh release list --repo "$REPO" --limit $((FETCH_PREVIOUS + 10)) \
      --json tagName,isDraft,isPrerelease \
      -q '.[] | select(.isDraft == false and .isPrerelease == false) | .tagName' </dev/null 2>/dev/null || true)
    while IFS= read -r tag; do
      [[ -z "$tag" || "$tag" == "$EXCLUDE_TAG" ]] && continue
      (( fetched >= FETCH_PREVIOUS )) && break
      echo "fetching previous release $tag for delta generation..." >&2
      if gh release download "$tag" --repo "$REPO" --pattern "Greenroom-*.dmg" --dir "$FEED" --skip-existing </dev/null 2>&1 >&2; then
        fetched=$((fetched + 1))
      else
        echo "warning: could not download DMG for $tag; skipping" >&2
      fi
    done <<< "$tags"
  fi
fi

[[ -n "$RESTAMP" ]] || "$SPARKLE/generate_appcast" \
  "${KEY_ARGS[@]}" \
  --maximum-versions 1 \
  --maximum-deltas "$MAX_DELTAS" \
  --download-url-prefix "$PREFIX" \
  "$FEED"

[[ -f "$FEED/appcast.xml" ]] || { echo "error: generate_appcast did not produce appcast.xml" >&2; exit 1; }
grep -q 'sparkle:edSignature=' "$FEED/appcast.xml" || { echo "error: appcast.xml is missing sparkle:edSignature" >&2; exit 1; }
grep -Fq "$DMG_NAME" "$FEED/appcast.xml" || { echo "error: appcast.xml does not contain $DMG_NAME (is a previous release newer?)" >&2; exit 1; }

# What the appcast says of a file is true of the file as it is here: its length, and for the image its signature by
# this key. (A second run on the stapled image must not keep the first one's.)
length_holds() { # NAME
  local len; len=$(enclosure "$1" | sed -n 's/.* length="\([0-9]*\)".*/\1/p')
  [[ "$len" == "$(stat -f%z "$FEED/$1")" ]] || { echo "error: appcast.xml says $1 is ${len:-?} bytes, it is $(stat -f%z "$FEED/$1")" >&2; exit 1; }
}
length_holds "$DMG_NAME"
# generate_appcast leaves the image unsigned when the key is not the app's SUPublicEDKey: no installed copy would take it.
SIG=$(signature "$DMG_NAME")
[[ -n "$SIG" ]] || { echo "error: appcast.xml has no signature for $DMG_NAME (is the key the app's SUPublicEDKey?)" >&2; exit 1; }
"$SPARKLE/sign_update" --verify "${KEY_ARGS[@]}" "$FEED/$DMG_NAME" "$SIG" </dev/null \
  || { echo "error: the signature appcast.xml gives for $DMG_NAME is not that file's" >&2; exit 1; }

# Every delta referenced in appcast.xml exists in $FEED, with the length the appcast gives.
while IFS= read -r delta_name; do
  [[ -z "$delta_name" ]] && continue
  [[ -f "$FEED/$delta_name" ]] || { echo "error: appcast.xml references missing delta $delta_name" >&2; exit 1; }
  length_holds "$delta_name"
done < <(grep -oE '[^/"'\'']+\.delta' "$FEED/appcast.xml" | sort -u || true)

mkdir -p "$OUT"
rm -f "$OUT/appcast.xml" "$OUT"/*.delta
cp "$FEED/appcast.xml" "$OUT/appcast.xml"

full_bytes=$(stat -f%z "$DMG")
printf 'full:  %s (%.1f MB)\n' "$DMG_NAME" "$(awk -v b="$full_bytes" 'BEGIN { print b / 1048576 }')"
for delta in "$FEED"/*.delta; do
  grep -Fq "/$(basename "$delta")\"" "$FEED/appcast.xml" || continue   # one the appcast does not offer
  cp "$delta" "$OUT/$(basename "$delta")"
  delta_bytes=$(stat -f%z "$delta")
  pct=$(awk -v f="$full_bytes" -v d="$delta_bytes" 'BEGIN { printf "%.1f", (1 - d / f) * 100 }')
  printf 'delta: %s (%.2f MB, -%s%%)\n' "$(basename "$delta")" "$(awk -v b="$delta_bytes" 'BEGIN { print b / 1048576 }')" "$pct"
done

if [[ -n "${GITHUB_ACTIONS:-}" && -z "$KEEP" ]]; then
  rm -rf "$HOME/Library/Caches/Sparkle_generate_appcast"
fi
