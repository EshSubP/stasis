#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/packages
stage=$(mktemp -d build/packages/stage.XXXXXX)
package_variant() {
    local name=$1
    shift
    STASIS_BUILD_DIR="$stage/$name" ./scripts/build-app.sh "$@"
    local app="$stage/$name/Stasis.app"
    codesign --verify --deep --strict "$app"
    case "$name" in
        *Terminal*) test -f "$app/Contents/Resources/SwiftTerm-LICENSE.txt" ;;
        *) test ! -e "$app/Contents/Resources/SwiftTerm_SwiftTerm.bundle" ;;
    esac
    case "$name" in
        *MCP*) test -x "$app/Contents/MacOS/StasisMCP" ;;
        *) test ! -e "$app/Contents/MacOS/StasisMCP" ;;
    esac
    ditto -c -k --keepParent "$app" "$stage/$name.zip"
    mv "$stage/$name.zip" build/packages/
}
package_variant Stasis
package_variant Stasis-MCP --mcp
package_variant Stasis-Terminal --terminal
package_variant Stasis-Terminal-MCP --terminal --mcp
ditto -c -k --keepParent "$stage/Stasis-MCP/Stasis.app/Contents/MacOS/StasisMCP" "$stage/StasisMCP-standalone.zip"
mv "$stage/StasisMCP-standalone.zip" build/packages/
# Only remove the temporary bundles produced above, after all archives verify.
if [[ "$stage" == build/packages/stage.?????? ]]; then
    rm -r "$stage"
fi
