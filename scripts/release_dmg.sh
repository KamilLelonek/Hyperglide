#!/usr/bin/env bash
# Creates a signed Hyperglide DMG (and optionally notarizes + staples + verifies Gatekeeper).
#
#   scripts/release_dmg.sh             dry run: build, sign Developer ID + Hardened Runtime, create signed DMG + SHA-256 (nothing sent to Apple)
#   scripts/release_dmg.sh --notarize  also notarize app and DMG with notarytool, staple, validate Gatekeeper, copy to ~/Downloads
#
# Environment overrides:
#   RELEASE_DIR      output directory outside the repo (default: ~/Library/Developer/Hyperglide/release)
#   NOTARY_PROFILE   notarytool keychain profile for --notarize (default: hyperglide-notary)
#   CODESIGN_IDENTITY optional Developer ID Application signing identity passed through to build_app.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

notarize=0
usage() {
    echo "usage: $(basename "$0") [--notarize]"
    echo "  --notarize   submit app and DMG to Apple notarization, staple, verify Gatekeeper, copy to ~/Downloads"
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --notarize) notarize=1 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "error: unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
    shift
done

for tool in swift codesign hdiutil shasum plutil lipo security ditto; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "error: '$tool' not found. Install the Xcode command line tools: xcode-select --install" >&2
        exit 1
    fi
done

source "$SCRIPT_DIR/lib/arch.sh"
require_apple_silicon

source "$SCRIPT_DIR/lib/swift_version.sh"
require_swift_version "6.2"

source "$SCRIPT_DIR/lib/signing.sh"
source "$SCRIPT_DIR/lib/release.sh"

profile="${NOTARY_PROFILE:-hyperglide-notary}"
if [[ "$notarize" -eq 1 ]]; then
    echo "==> Validating notarytool profile '$profile'"
    validate_notary_profile "$profile"
fi

out="${RELEASE_DIR:-$HOME/Library/Developer/Hyperglide/release}"
stage="$out/stage"
rm -rf "$stage"
mkdir -p "$stage"

notary_zip=""
cleanup() {
    if [[ -n "$notary_zip" && -f "$notary_zip" ]]; then
        rm -f "$notary_zip"
    fi
}
trap cleanup EXIT

# 1. Build and sign Hyperglide.app outside the repository.
BUILD_DIR="$stage" "$SCRIPT_DIR/build_app.sh"
app="$stage/Hyperglide.app"

verify_release_app_signature "$app" "app.hyperglide.mac"
sig="$(codesign -dvv "$app" 2>&1)"
identity="$(extract_developer_id_identity "$sig")"
display_identity="$(redact_identity_label "$identity" "$identity")"
version="$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
dmg_name="$(dmg_filename "$version")"
dmg_stem="${dmg_name%.dmg}"
echo "PASS app signature: $display_identity (Hardened Runtime, arm64, version $version)"

# 2. Notarize the app bundle before packing it into the DMG.
if [[ "$notarize" -eq 1 ]]; then
    notary_zip="$out/$dmg_stem.zip"
    rm -f "$notary_zip"
    ditto -c -k --keepParent "$app" "$notary_zip"
    echo "==> Submitting app archive for notarization (profile: $profile)"
    xcrun notarytool submit "$notary_zip" --keychain-profile "$profile" --wait
    xcrun stapler staple "$app"
    rm -f "$notary_zip"
    notary_zip=""
fi

# 3. Assemble and sign the DMG image.
dmgroot="$stage/dmg"
mkdir -p "$dmgroot"
ditto "$app" "$dmgroot/Hyperglide.app"
ln -s /Applications "$dmgroot/Applications"
cp "$ROOT/LICENSE" "$dmgroot/LICENSE"
cp "$ROOT/THIRD_PARTY_NOTICES.md" "$dmgroot/THIRD_PARTY_NOTICES.md"

dmg="$out/$dmg_name"
rm -f "$dmg"
hdiutil create -volname "Hyperglide $version" -srcfolder "$dmgroot" -fs HFS+ -format UDZO -ov "$dmg" >/dev/null
codesign --force --timestamp --sign "$identity" "$dmg"
codesign --verify --strict "$dmg"
echo "PASS DMG signed ($display_identity): $dmg"

# 4. Notarize the DMG, staple, validate Gatekeeper, and copy to ~/Downloads.
if [[ "$notarize" -eq 1 ]]; then
    echo "==> Submitting DMG for notarization (profile: $profile)"
    xcrun notarytool submit "$dmg" --keychain-profile "$profile" --wait
    xcrun stapler staple "$dmg"
    xcrun stapler validate "$app"
    xcrun stapler validate "$dmg"

    gate_app="$(spctl -a -vv -t exec "$app" 2>&1 || true)"
    redact_spctl_output "$gate_app"
    check_gatekeeper_output "$gate_app" || { echo "error: Gatekeeper check failed for app" >&2; exit 1; }

    gate_dmg="$(spctl -a -vv -t open --context context:primary-signature "$dmg" 2>&1 || true)"
    redact_spctl_output "$gate_dmg"
    check_gatekeeper_output "$gate_dmg" || { echo "error: Gatekeeper check failed for DMG" >&2; exit 1; }

    mkdir -p "$HOME/Downloads"
    cp "$dmg" "$HOME/Downloads/$dmg_name"
    for old in "$HOME/Downloads"/Hyperglide-*.dmg; do
        [[ -e "$old" ]] || continue
        [[ "$(basename "$old")" == "$dmg_name" ]] || rm -f "$old"
    done
    dmg="$HOME/Downloads/$dmg_name"
    echo "PASS notarization and Gatekeeper"
fi

sha="$(shasum -a 256 "$dmg" | cut -d' ' -f1)"
printf '%s  %s\n' "$sha" "$dmg_name" > "$out/$dmg_name.sha256"
echo "SHA256 $sha"
echo "SIZE $(du -h "$dmg" | cut -f1)"
echo "$dmg"
