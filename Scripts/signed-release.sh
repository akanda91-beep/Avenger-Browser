#!/bin/bash
# Run on the distribution Mac with signing certificates and profiles installed.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${TEAM_ID:?Set the Apple developer team ID}"
: "${EXPORT_OPTIONS:?Set an absolute path to the distribution ExportOptions.plist}"
out="$(mktemp -d "$PWD/release.XXXXXX")"
swiftc Sources/AvPolicy.swift Tests/main.swift -o "$out/av-policy"
"$out/av-policy"
node Tests/check.mjs
xcodegen generate
project=(-project DesktopBrowser.xcodeproj -scheme DesktopBrowser)
xcodebuild "${project[@]}" -resolvePackageDependencies
cp DesktopBrowser.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved "$out/"
python3 Scripts/check-packages.py "$out/Package.resolved"
xcodebuild "${project[@]}" -disableAutomaticPackageResolution -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$out/Browser.xcarchive" \
  DEVELOPMENT_TEAM="$TEAM_ID" CODE_SIGNING_ALLOWED=YES archive
xcodebuild -exportArchive -archivePath "$out/Browser.xcarchive" \
  -exportOptionsPlist "$EXPORT_OPTIONS" -exportPath "$out/export"
ipa=("$out"/export/*.ipa)
[[ ${#ipa[@]} == 1 ]]
ditto -x -k "${ipa[0]}" "$out/verified"
app=("$out"/verified/Payload/*.app)
[[ ${#app[@]} == 1 ]]
codesign --verify --deep --strict --verbose=2 "${app[0]}"
codesign -dv --verbose=4 "${app[0]}" 2>"$out/signature.txt"
grep -Fx "TeamIdentifier=$TEAM_ID" "$out/signature.txt"
grep -Fx 'Identifier=com.desktopbrowser.app' "$out/signature.txt"
grep -E '^Authority=(Apple Distribution|iPhone Distribution):' "$out/signature.txt"
codesign -d --entitlements :- "${app[0]}" > "$out/entitlements.plist"
plutil -lint "$out/entitlements.plist"
python3 - "${app[0]}" "$out/entitlements.plist" "$TEAM_ID" <<'PY'
import pathlib, plistlib, sys, subprocess, datetime
app = pathlib.Path(sys.argv[1])
ent = plistlib.loads(pathlib.Path(sys.argv[2]).read_bytes())
info = plistlib.loads((app / 'Info.plist').read_bytes())
if ent.get('get-task-allow') or ent.get('com.apple.developer.team-identifier') != sys.argv[3]:
    sys.exit('Unexpected debug entitlement or signing team')
if info.get('NSAppTransportSecurity', {}).get('NSAllowsArbitraryLoads'):
    sys.exit('Unexpected global ATS exception')
profile = app / 'embedded.mobileprovision'
if profile.exists():
    data = plistlib.loads(subprocess.check_output(['security','cms','-D','-i',str(profile)]))
    if sys.argv[3] not in data['TeamIdentifier'] or data['ExpirationDate'] <= datetime.datetime.utcnow():
        sys.exit('Wrong team or expired profile')
PY
find "${app[0]}" -type f -exec shasum -a 256 {} + > "$out/inventory.sha256"
shasum -a 256 "${ipa[0]}" | tee "$out/verified.sha256"
