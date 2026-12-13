#!/bin/bash
# Synthetic input only. No connected device, Xcode account or keychain access.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
tmp="$(mktemp -d "${TMPDIR:-/tmp}/tizzyq-tests.XXXXXXXX")"
trap 'rm -f "$tmp/select" "$tmp/verify" "$tmp/signed"; rmdir "$tmp" 2>/dev/null || true' EXIT
compiler=(swiftc -use-ld=lld)
if [[ "$(uname -s)" = Darwin ]]; then compiler=(xcrun --sdk macosx swiftc); fi
"${compiler[@]}" -swift-version 5 Support/FindPhone.swift -o "$tmp/select"
"${compiler[@]}" -swift-version 5 Support/VerifyInstall.swift -o "$tmp/verify"
s6=00008301-0000000000000001
ultra=00008310-0000000000000002
watch() {
  printf '{"hardwareProperties":{"productType":"%s","deviceType":"appleWatch","reality":"physical","platform":"watchOS","udid":"%s"},"deviceProperties":{"developerModeStatus":"%s","osVersionNumber":"26.6"},"connectionProperties":{"pairingState":"paired","tunnelState":"connected"},"identifier":"AAAA1111-1111-4111-8111-00000000000%s"}' "$1" "$2" "$3" "${2: -1}"
}
list() { printf '{"result":{"devices":[%s]}}' "$1"; }
must_reject() {
  if "$@" >/dev/null 2>&1; then echo "Expected refusal" >&2; exit 1; else [[ "$?" == 7 ]]; fi
}
other="$(watch Watch7,12 "$ultra" enabled)"
for product in Watch6,1 Watch6,2 Watch6,3 Watch6,4; do
  item="$(watch "$product" "$s6" enabled)"
  [[ "$(list "$item,$other" | "$tmp/select" --watch-id s6)" == "$s6" ]]
  [[ "$(list "$other,$item" | "$tmp/select" --watch-id ultra3)" == "$ultra" ]]
done
list "$item,$item" | must_reject "$tmp/select" --watch-id s6
list "$other" | must_reject "$tmp/select" --watch-id s6
list "$(watch Watch6,1 "$s6" disabled)" | must_reject "$tmp/select" --watch-id s6
printf '{ platform:watchOS, arch:arm64_32, id:%s, name:Test }\n' "$s6" | "$tmp/verify" destination "$s6"
printf 'Ineligible destinations:\n{ platform:watchOS, id:%s }\n' "$s6" | must_reject "$tmp/verify" destination "$s6"
profile() {
  printf '<plist version="1.0"><dict><key>ExpirationDate</key><date>%s-01-01T00:00:00Z</date><key>ProvisionedDevices</key><array><string>%s</string></array><key>TeamIdentifier</key><array><string>LOCAL</string></array><key>ApplicationIdentifierPrefix</key><array><string>LOCAL</string></array><key>Entitlements</key><dict><key>application-identifier</key><string>LOCAL.example.watchkitapp</string></dict></dict></plist>' "$1" "$s6"
}
[[ "$(profile 2099 | "$tmp/verify" profile "$s6" example.watchkitapp)" == LOCAL ]]
profile 2001 | must_reject "$tmp/verify" profile "$s6" example.watchkitapp
profile 2099 | must_reject "$tmp/verify" profile "$ultra" example.watchkitapp
apps() { printf '{"result":{"apps":[{"bundleIdentifier":"example.watchkitapp","version":"3.4.0","bundleVersion":"%s"}]}}' "$1"; }
apps 8 | "$tmp/verify" installed example.watchkitapp 3.4.0 8
apps 7 | must_reject "$tmp/verify" installed example.watchkitapp 3.4.0 8
apps 8 | must_reject "$tmp/verify" installed other.watchkitapp 3.4.0 8
previous() {
  printf '{"result":{"apps":[{"bundleIdentifier":"%s.WristPad","name":"TizzyQ Dot","teamIdentifier":"EXAMPLE123","version":"%s","bundleVersion":"%s"}%s]}}' "$1" "$2" "$3" "${4:-}"
}
[[ "$(previous example.test 3.4.0 8 | "$tmp/verify" previous 3.5.0 9)" == "example.test EXAMPLE123 3.4.0 8" ]]
previous example.test 3.10.0 1 | must_reject "$tmp/verify" previous 3.5.0 9
previous example.test 3.5.0 10 | must_reject "$tmp/verify" previous 3.5.0 9
previous 'example with spaces' 3.4.0 8 | must_reject "$tmp/verify" previous 3.5.0 9
previous example.test 3.4.0 8 ',{"bundleIdentifier":"other.WristPad"}' | must_reject "$tmp/verify" previous 3.5.0 9
signed() {
  printf '<plist version="1.0"><dict><key>application-identifier</key><string>LOCAL.example.watchkitapp</string><key>com.apple.developer.team-identifier</key><string>LOCAL</string><key>com.apple.developer.healthkit</key><%s/></dict></plist>' "$1" > "$tmp/signed"
}
granted() {
  profile 2099 | sed 's|<key>application-identifier</key>|<key>com.apple.developer.healthkit</key><true/><key>application-identifier</key>|'
}
signed true
verify_on=("$tmp/verify" signed "$s6" example.watchkitapp LOCAL on "$tmp/signed")
[[ "$(granted | "${verify_on[@]}")" == LOCAL ]]
profile 2099 | must_reject "${verify_on[@]}"
granted | must_reject "$tmp/verify" signed "$s6" example.watchkitapp OTHER on "$tmp/signed"
signed false
granted | must_reject "${verify_on[@]}"
[[ "$(profile 2099 | "$tmp/verify" signed "$s6" example.watchkitapp LOCAL off "$tmp/signed")" == LOCAL ]]
echo '通过 · 两款手表、四种 S6 硬件、开发者模式、安装版本、防降级、重复标识、签名与 HealthKit 授权核验'
