#!/bin/bash
# Signs a built .app with your own certificate and provisioning profile (macOS only).
#   Tools/sign-ipa.sh <MellorCraft.app> <output.ipa>
# Needs: BUILD_CERTIFICATE_BASE64, P12_PASSWORD, BUILD_PROVISION_PROFILE_BASE64
set -euo pipefail
app=$1 output=$2
work=$(mktemp -d)
keychain="$work/signing.keychain-db"
original=$(security list-keychains -d user | tr -d '"' | xargs)
cleanup() {
  # shellcheck disable=SC2086
  security list-keychains -d user -s $original || true
  security delete-keychain "$keychain" 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT

printf '%s' "$BUILD_CERTIFICATE_BASE64" | base64 --decode > "$work/certificate.p12"
printf '%s' "$BUILD_PROVISION_PROFILE_BASE64" | base64 --decode > "$work/app.mobileprovision"

password=$(uuidgen)
security create-keychain -p "$password" "$keychain"
security set-keychain-settings -lut 3600 "$keychain"
security unlock-keychain -p "$password" "$keychain"
security import "$work/certificate.p12" -k "$keychain" -P "$P12_PASSWORD" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$keychain" >/dev/null
# shellcheck disable=SC2086
security list-keychains -d user -s "$keychain" $original
identity=$(security find-identity -v -p codesigning "$keychain" | awk '/[0-9]+\)/ { print $2; exit }')
[ -n "$identity" ] || { echo "error: the .p12 holds no valid code-signing identity (expired, or exported without its private key?)"; exit 1; }

security cms -D -i "$work/app.mobileprovision" > "$work/profile.plist"
/usr/libexec/PlistBuddy -x -c 'Print :Entitlements' "$work/profile.plist" > "$work/entitlements.plist"
app_id=$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:application-identifier' "$work/profile.plist")
team=${app_id%%.*} bundle=${app_id#*.}
if [[ $bundle == *'*' ]]; then
  # Wildcard profile: keep the app's own id when the pattern covers it.
  current=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist")
  if [[ $current == "${bundle%\*}"* ]]; then bundle=$current; else bundle="${bundle%\*}mellorcraft"; fi
  /usr/libexec/PlistBuddy -c "Set :application-identifier $team.$bundle" "$work/entitlements.plist"
fi

mkdir "$work/Payload"
cp -R "$app" "$work/Payload/MellorCraft.app"
signed="$work/Payload/MellorCraft.app"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $bundle" "$signed/Info.plist"
cp "$work/app.mobileprovision" "$signed/embedded.mobileprovision"
codesign --force --sign "$identity" --keychain "$keychain" --entitlements "$work/entitlements.plist" --generate-entitlement-der "$signed"
codesign --verify --deep --strict "$signed"
rm -f "$output"
(cd "$work" && zip -qry app.ipa Payload)
mv "$work/app.ipa" "$output"
echo "Signed as $bundle"
