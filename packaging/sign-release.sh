#!/bin/bash
# Run on a clean, ephemeral macOS runner. Do not build or execute the apps here.
set -euo pipefail
set +x
umask 077
[[ "${GITHUB_REPOSITORY:-}" == zhangyxXyz/macrdp && "${GITHUB_REF_TYPE:-}" == tag ]]
[[ "$GITHUB_REF_NAME" =~ ^v0\.[0-9]+\.[0-9]+-dev$ ]]
[[ "$GITHUB_REF_NAME" == "v$(awk -F'"' '/^version = /{print $2;exit}' Cargo.toml)" ]]
[[ "$(git rev-parse HEAD)" == "$GITHUB_SHA" ]]
[[ "$(cat target/app-pair/SOURCE_COMMIT)" == "$GITHUB_SHA" ]]
: "${DEVELOPER_ID_P12_BASE64:?}" "${DEVELOPER_ID_P12_PASSWORD:?}" "${CONTROLLER_PROFILE_BASE64:?}"
: "${APPLE_NOTARY_ID:?}" "${APPLE_NOTARY_PASSWORD:?}" "${TEAM_ID:?}" "${CONTROLLER_BUNDLE_PREFIX:?}"

work=$(mktemp -d "$RUNNER_TEMP/macrdp-sign.XXXXXXXX")
keychain="$work/release.keychain-db"
cleanup() {
    security delete-keychain "$keychain" >/dev/null 2>&1 || true
    rm -rf "$work"
}
trap cleanup EXIT
password=$(openssl rand -hex 32)
security create-keychain -p "$password" "$keychain"
security set-keychain-settings -lut 3600 "$keychain"
security unlock-keychain -p "$password" "$keychain"
security list-keychains -d user -s "$keychain"
security import "$RUNNER_TEMP/DeveloperIDG2CA.cer" -k "$keychain" >/dev/null
printf '%s' "$DEVELOPER_ID_P12_BASE64" | /usr/bin/base64 -D > "$work/identity.p12"
security import "$work/identity.p12" -k "$keychain" -f pkcs12 -P "$DEVELOPER_ID_P12_PASSWORD" -T /usr/bin/codesign >/dev/null
rm "$work/identity.p12"
unset DEVELOPER_ID_P12_BASE64 DEVELOPER_ID_P12_PASSWORD
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$keychain" >/dev/null
unset password
# Select exactly one valid Developer ID Application identity for this team.
identity=$(security find-identity -v -p codesigning "$keychain" | awk -v id="($TEAM_ID)" '/"Developer ID Application: / && index($0,id) {print $2}')
[[ "$identity" =~ ^[A-F0-9]{40}$ ]] || { echo 'Missing or ambiguous Developer ID Application identity' >&2; exit 1; }
xcrun notarytool store-credentials release --keychain "$keychain" --apple-id "$APPLE_NOTARY_ID" \
    --team-id "$TEAM_ID" --password "$APPLE_NOTARY_PASSWORD" --validate >/dev/null
unset APPLE_NOTARY_ID APPLE_NOTARY_PASSWORD

pair=target/app-pair
server="$pair/macrdp.app"
host="$pair/macrdpController.app"
provider="$server/Contents/Helpers/macrdpFiles.app"
camera="$host/Contents/Library/SystemExtensions/$CONTROLLER_BUNDLE_PREFIX.macrdp.controller.camera.systemextension"
printf '%s' "$CONTROLLER_PROFILE_BASE64" | /usr/bin/base64 -D > "$host/Contents/embedded.provisionprofile"
unset CONTROLLER_PROFILE_BASE64
chmod 644 "$host/Contents/embedded.provisionprofile"
umask 022
sed "s#__APP_GROUP__#$TEAM_ID.$CONTROLLER_BUNDLE_PREFIX.macrdp#g" packaging/camera-extension.entitlements > "$work/camera.plist"
python3 - "$work/files.plist" <<'PY'
import pathlib, plistlib, sys
pathlib.Path(sys.argv[1]).write_bytes(plistlib.dumps({
    'com.apple.security.app-sandbox': True, 'com.apple.security.network.client': True,
}))
PY
sign() {
    codesign --force --options runtime --timestamp --keychain "$keychain" --sign "$identity" "$@"
}
for app in "$server" "$host"; do
    sign "$app/Contents/Resources/macrdp-mic.driver"
done
sign "$server/Contents/Resources/ifd-macrdp.bundle"
sign "$server/Contents/Resources/macrdphud"
sign "$server/Contents/Resources/macrdpshield"
sign --entitlements "$work/files.plist" "$provider/Contents/PlugIns/macrdpFiles.appex"
sign --entitlements "$work/files.plist" "$provider"
sign "$server"
sign --entitlements "$work/camera.plist" "$camera"
sign --entitlements packaging/macrdp-controller.entitlements "$host"
python3 scripts/check-camera-bundle.py "$host" --mode signed
python3 scripts/check-app-bundles.py --app-root "$pair" --source-sha "$GITHUB_SHA" --team-id "$TEAM_ID"
# A single submission covers both bundles and all their nested code.
ditto -c -k "$pair" "$work/apps.zip"
xcrun notarytool submit "$work/apps.zip" --keychain "$keychain" --keychain-profile release \
    --wait --timeout 35m --output-format json > "$work/result.json"
python3 - "$work/result.json" <<'PY'
import json, sys
with open(sys.argv[1]) as stream:
    result = json.load(stream)
print('Apple notarization', result.get('id'), result.get('status'))
if result.get('status') != 'Accepted':
    raise SystemExit('Notarization failed')
PY
for app in "$server" "$host"; do
    xcrun stapler staple "$app"
    xcrun stapler validate "$app"
    spctl --assess --type execute --verbose=2 "$app"
done
python3 scripts/check-camera-bundle.py "$host" --mode distribution
