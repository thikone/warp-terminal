#!/usr/bin/env bash
#
# Reverse script/portable/install-macos.sh.
#
# Removes only Warp.app, and only if it is this build. Settings and history are
# left alone, as is the portable folder -- deleting them is not this script's
# business.
#
# Usage: ./uninstall-macos.sh [--dir <folder>] [--quiet]
#
#   --dir     folder that holds Warp.app, default /Applications

set -euo pipefail

DEST_DIR="/Applications"
QUIET=0
while [ $# -gt 0 ]; do
    case "$1" in
        --dir)     DEST_DIR="${2:?--dir needs a value}"; shift 2 ;;
        --quiet)   QUIET=1; shift ;;
        -h|--help) sed -n '3,11p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *)         echo "Unknown argument: $1" >&2; exit 2 ;;
    esac
done

BUNDLE_ID="dev.warp.WarpOss"

# Whether the app at $DEST is running, including when it was started through a
# symlinked path. ps rather than pgrep: pgrep hides its own ancestors, so it would
# miss the very Warp this script is being run from.
is_running() {
    local exe
    while IFS= read -r exe; do
        case "$exe" in
            */Warp.app/Contents/MacOS/warp-oss)
                if [ "$(cd "${exe%/*}" 2>/dev/null && pwd -P)" = "$DEST/Contents/MacOS" ]; then
                    return 0
                fi ;;
        esac
    done < <(ps -axo comm=)
    return 1
}

if [ ! -e "$DEST_DIR/Warp.app" ]; then
    [ "$QUIET" -eq 1 ] || echo "Nothing to remove: no Warp.app in $DEST_DIR."
    exit 0
fi
DEST="$(cd "$DEST_DIR" && pwd -P)/Warp.app"

existing="$(plutil -extract CFBundleIdentifier raw -o - "$DEST/Contents/Info.plist" 2>/dev/null || true)"
if [ "$existing" != "$BUNDLE_ID" ]; then
    echo "$DEST is a different app (${existing:-unknown}); leaving it alone." >&2
    exit 1
fi

if is_running; then
    echo "Warp is running. Quit it, then run this from another terminal, such as Terminal.app." >&2
    exit 1
fi

rm -rf "$DEST"

if [ "$QUIET" -eq 0 ]; then
    echo "removed  $DEST"
    echo
    echo "Settings and history were kept. They live in:"
    echo "  $HOME/Library/Application Support/$BUNDLE_ID"
    echo "  $HOME/.warp-oss"
fi
