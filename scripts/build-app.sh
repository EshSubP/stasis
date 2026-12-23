#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export STASIS_TERMINAL=0
mcp=0
scratch=.build
for option in "$@"; do
    case "$option" in
        --terminal) export STASIS_TERMINAL=1; scratch=.build-terminal ;;
        --mcp) mcp=1 ;;
        *) echo "Usage: $0 [--terminal] [--mcp]" >&2; exit 2 ;;
    esac
done
build=(swift build --scratch-path "$scratch" -c release)
"${build[@]}" --product Stasis
"${build[@]}" --product StasisTabMap
if [[ $mcp == 1 ]]; then "${build[@]}" --product StasisMCP; fi
bin=$("${build[@]}" --show-bin-path)
output=${STASIS_BUILD_DIR:-build}
# Only the local build opts into development signing. Packages stay ad hoc.
identity=-
if [[ "$output" == build && -f build/.use-apple-development ]]; then
    identity="Apple Development:"
fi
app="$output/Stasis.app"
resources="$app/Contents/Resources"
mkdir -p "$app/Contents/MacOS" "$resources"
install -m 755 "$bin/Stasis" "$app/Contents/MacOS/Stasis"
cp "$bin/Stasis_Stasis.bundle/"*.png "$resources/"
# Chrome Tabs: the relay and the unpacked extension that Set Up copies into the user's Library.
install -m 755 "$bin/StasisTabMap" "$app/Contents/MacOS/StasisTabMap"
codesign --force --sign "$identity" --identifier local.stasis.monitor.tabmap "$app/Contents/MacOS/StasisTabMap"
mkdir -p "$resources/TabMap"
install -m 644 Chrome/TabMap/* "$resources/TabMap/"
helper="$app/Contents/MacOS/StasisMCP"
if [[ $mcp == 1 ]]; then
    install -m 755 "$bin/StasisMCP" "$helper"
    codesign --force --sign "$identity" --identifier local.stasis.monitor.mcp "$helper"
elif [[ -f $helper ]]; then
    unlink "$helper"
fi
if [[ $STASIS_TERMINAL == 1 ]]; then
    install -m 644 "$scratch/checkouts/SwiftTerm/LICENSE" "$resources/SwiftTerm-LICENSE.txt"
    ditto "$bin/SwiftTerm_SwiftTerm.bundle" "$resources/SwiftTerm_SwiftTerm.bundle"
elif [[ -f "$resources/SwiftTerm-LICENSE.txt" ]]; then
    unlink "$resources/SwiftTerm-LICENSE.txt"
    if [[ -d "$resources/SwiftTerm_SwiftTerm.bundle" ]]; then
        mv "$resources/SwiftTerm_SwiftTerm.bundle" "$(mktemp -d "$output/unused.XXXXXX")/"
    fi
fi
icons="$output/Stasis.iconset"
mkdir -p "$icons"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$resources/Stasis.png" --out "$icons/icon_${size}x${size}.png" >/dev/null
    sips -z "$((size*2))" "$((size*2))" "$resources/Stasis.png" --out "$icons/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$icons" -o "$resources/Stasis.icns"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Stasis</string>
<key>CFBundleIdentifier</key><string>local.stasis.monitor</string>
<key>CFBundleName</key><string>Stasis</string>
<key>CFBundleIconFile</key><string>Stasis.icns</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>0.1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
<key>NSAppleEventsUsageDescription</key><string>Stasis opens a terminal tab when you resume something you froze.</string>
</dict></plist>
PLIST
codesign --force --sign "$identity" "$app"
codesign --verify --strict "$app"
echo "Built $app"
