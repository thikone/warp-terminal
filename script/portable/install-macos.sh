#!/usr/bin/env bash
#
# Optional installer for the portable terminal-only Warp build on macOS.
#
# The folder runs as-is -- this script is not required. It wraps a copy of the
# binary in a Warp.app bundle, which is what Spotlight, Launchpad and the Dock
# need. The data/ folder is deliberately not copied: the installed app keeps its
# state in the normal per-user locations, not in the portable folder.
#
# Uses only tools that ship with macOS, so no Xcode is needed. Running it again
# replaces the installed app and keeps its settings and history.
#
# Run uninstall-macos.sh to reverse it.
#
# Usage: ./install-macos.sh [--dir <folder>] [--quiet]
#
#   --dir     where to put Warp.app, default /Applications

set -euo pipefail

DEST_DIR="/Applications"
QUIET=0

while [ $# -gt 0 ]; do
    case "$1" in
        --dir)     DEST_DIR="${2:?--dir needs a value}"; shift 2 ;;
        --quiet)   QUIET=1; shift ;;
        -h|--help) sed -n '3,17p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *)         echo "Unknown argument: $1" >&2; exit 2 ;;
    esac
done

[ "$(uname -s)" = Darwin ] || { echo "This script is for macOS." >&2; exit 1; }

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BIN="$HERE/warp-oss"
[ -f "$BIN" ] || { echo "warp-oss not found next to this script." >&2; exit 1; }
codesign --verify --strict "$BIN" 2>/dev/null || {
    echo "warp-oss is damaged: its signature does not verify. Download the archive again." >&2
    exit 1
}

# Must match app/src/bin/oss.rs, or the app would lose its settings and history.
BUNDLE_ID="dev.warp.WarpOss"

[ -d "$DEST_DIR" ] || mkdir -p "$DEST_DIR"
DEST_DIR="$(cd "$DEST_DIR" && pwd -P)"
[ -w "$DEST_DIR" ] || {
    echo "Cannot write to $DEST_DIR. Try: $0 --dir \"\$HOME/Applications\"" >&2
    exit 1
}
DEST="$DEST_DIR/Warp.app"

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

# Upstream's own Warp is also called Warp.app; never replace that one.
if [ -e "$DEST" ]; then
    existing="$(plutil -extract CFBundleIdentifier raw -o - "$DEST/Contents/Info.plist" 2>/dev/null || true)"
    if [ "$existing" != "$BUNDLE_ID" ]; then
        echo "$DEST is a different app (${existing:-unknown}). Use --dir to install elsewhere." >&2
        exit 1
    fi
    if is_running; then
        echo "Warp is running. Quit it, then run this from another terminal, such as Terminal.app." >&2
        exit 1
    fi
fi

# Staged on the destination volume so that the final step is a rename, and a
# failure at any earlier point leaves an existing install untouched.
STAGE="$(mktemp -d "$DEST_DIR/.warp-install.XXXXXX")"
cleanup() {
    if [ -d "$STAGE/previous.app" ] && [ ! -e "$DEST" ]; then
        mv "$STAGE/previous.app" "$DEST"
    fi
    rm -rf "$STAGE"
}
trap cleanup EXIT

APP="$STAGE/Warp.app"
PLIST="$APP/Contents/Info.plist"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
install -m 755 "$BIN" "$APP/Contents/MacOS/warp-oss"
# The build is not notarized, so Gatekeeper would refuse a copy that a browser
# marked as downloaded. The counterpart of Unblock-File in the Windows installer.
xattr -d com.apple.quarantine "$APP/Contents/MacOS/warp-oss" 2>/dev/null || true

reported="$("$APP/Contents/MacOS/warp-oss" --version 2>&1 || true)"
if [[ $reported =~ v([0-9]+\.[0-9]{4}\.[0-9]{2}\.[0-9]{2}\.[0-9]{2}\.[0-9]{2})\.terminal_([0-9]{2}) ]]; then
    TAG="${BASH_REMATCH[0]}"
    # Same conversion as script/update_plist.
    VERSION="${BASH_REMATCH[1]}.${BASH_REMATCH[2]}"
else
    echo "Could not run warp-oss. This archive may be for a different kind of Mac ($(uname -m) here)." >&2
    [ -z "$reported" ] || printf '  %s\n' "$reported" >&2
    exit 1
fi

# Written out rather than read from the binary: that takes otool, which needs the
# Xcode command line tools. Keep in step with the plist in app/src/bin/oss.rs.
cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple Computer//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>English</string>
    <key>CFBundleDisplayName</key><string>Warp</string>
    <key>CFBundleExecutable</key><string>warp-oss</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>Warp</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>UIDesignRequiresCompatibility</key><true/>
    <key>CFBundleURLTypes</key>
    <array><dict><key>CFBundleURLName</key><string>Custom App</string><key>CFBundleURLSchemes</key><array><string>warposs</string></array></dict></array>
    <key>NSHumanReadableCopyright</key><string>© 2026, Denver Technologies, Inc</string>
</dict>
</plist>
EOF

if [ -f "$HERE/icon.png" ]; then
    ICONSET="$STAGE/Warp.iconset"
    mkdir "$ICONSET"
    for size in 16 32 128 256 512; do
        sips -z "$size" "$size" "$HERE/icon.png" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
        # The source is 512 px, so there is no real 1024 px version to offer.
        [ "$size" -eq 512 ] && continue
        sips -z $((size * 2)) $((size * 2)) "$HERE/icon.png" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
    done
    iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/Warp.icns"
    plutil -insert CFBundleIconFile -string Warp "$PLIST"
fi
plutil -lint -s "$PLIST"

# Last, because any later change to the bundle would break the seal.
codesign --force --sign - "$APP" 2>/dev/null
codesign --verify --strict "$APP"

[ ! -e "$DEST" ] || mv "$DEST" "$STAGE/previous.app"
mv "$APP" "$DEST"

if [ "$QUIET" -eq 0 ]; then
    echo "Installed $TAG"
    echo "  app        $DEST"
    echo "  history    $HOME/Library/Application Support/$BUNDLE_ID"
    echo
    echo "To keep it in the Dock: open it, right-click its Dock icon, Options > Keep in Dock."
    if [ -d "$HERE/data/state" ]; then
        echo
        echo "Settings and history from this portable folder were not copied to the installed app."
    fi
    if [ "$DEST_DIR" = /Applications ]; then
        echo "Reverse this with: \"$HERE/uninstall-macos.sh\""
    else
        echo "Reverse this with: \"$HERE/uninstall-macos.sh\" --dir \"$DEST_DIR\""
    fi
fi
