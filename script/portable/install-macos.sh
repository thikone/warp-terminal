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
# Usage: ./install-macos.sh [--dir <folder>] [--quiet] [--adhoc]
#
#   --dir     where to put Warp.app, default /Applications
#   --adhoc   do not sign with "Warp Local Signing", even if this Mac has it

set -euo pipefail

DEST_DIR="/Applications"
QUIET=0
ADHOC=0

while [ $# -gt 0 ]; do
    case "$1" in
        --dir)     DEST_DIR="${2:?--dir needs a value}"; shift 2 ;;
        --quiet)   QUIET=1; shift ;;
        --adhoc)   ADHOC=1; shift ;;
        -h|--help) sed -n '3,18p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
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

# A Finder service, listed in the context menu of files and folders. $2 is the
# method it calls in crates/warpui/src/platform/mac/objc/services.m.
service() {
    cat <<EOF
        <dict>
            <key>NSMenuItem</key><dict><key>default</key><string>$1</string></dict>
            <key>NSMessage</key><string>$2</string>
            <key>NSRequiredContext</key><dict><key>NSTextContent</key><string>FilePath</string></dict>
            <key>NSSendTypes</key><array><string>NSFilenamesPboardType</string><string>public.plain-text</string></array>
        </dict>
EOF
}

# A kind of file Warp can open: name, role, then its type identifiers. Claimed as an
# alternative: "Open With" lists Warp, and it only becomes the default for types no
# other app claims specifically, such as .rs or .toml on a Mac without an editor.
document_type() {
    printf '        <dict><key>CFBundleTypeName</key><string>%s</string><key>CFBundleTypeRole</key><string>%s</string>' "$1" "$2"
    printf '<key>LSHandlerRank</key><string>Alternate</string><key>LSItemContentTypes</key><array>'
    shift 2
    printf '<string>%s</string>' "$@"
    printf '</array></dict>\n'
}

# macOS has no type of its own for many of these, so "All Documents" does not cover
# them and they have to be claimed by extension.
SOURCE_EXTENSIONS="
    c h cc cpp cxx c++ hpp hxx hh h++ m mm cs csx css dart dockerfile
    containerfile go htm html xhtml java jav js mjs cjs json jsx less lua
    makefile mk cmake php pl pm py pyi r rb gemspec rs rst sass scss sql
    swift ts tsx txt vue xml xaml dtd plist yaml yml eyaml eyml toml cfg
    conf config csv diff env gradle groovy ini log properties svg tex cls
    lock bat cmd ps1 psd1 psm1 sh bash zsh fish bashrc bash_profile zshrc
    zshenv profile gitignore gitconfig gitattributes editorconfig hbs
    handlebars erb tf tfvars proto graphql gql wgsl zig kt kts scala ex exs
    erl clj cljs coffee fs fsi fsx ml mli vb pug jade ipynb
"
source_code_type() {
    printf '        <dict><key>CFBundleTypeName</key><string>Source Code</string><key>CFBundleTypeRole</key><string>Editor</string>'
    printf '<key>LSHandlerRank</key><string>Alternate</string><key>CFBundleTypeExtensions</key><array>'
    # Unquoted on purpose: one <string> per extension.
    # shellcheck disable=SC2086
    printf '<string>%s</string>' $SOURCE_EXTENSIONS
    printf '</array></dict>\n'
}

# macOS asks on Warp's behalf when a program running in it wants one of these, and
# refuses or kills the program if the text is missing.
usage() {
    printf '    <key>NS%sUsageDescription</key><string>A program in Warp wants %s.</string>\n' "$1" "$2"
}

# Written out rather than read from the binary: that takes otool, which needs the
# Xcode command line tools. Keep the basics in step with app/src/bin/oss.rs, and
# the services, document types and usage texts with upstream's script/macos/bundle
# and script/update_plist.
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
    <key>NSServices</key>
    <array>
$(service "New Warp Tab Here" openTab)
$(service "New Warp Window Here" openWindow)
    </array>
    <key>CFBundleDocumentTypes</key>
    <array>
$(document_type "Folder" Editor public.folder)
$(document_type "Terminal shell script" Shell com.apple.terminal.shell-script)
$(document_type "Unix Executable File" Shell public.unix-executable)
$(document_type "Markdown File" Editor net.daringfireball.markdown com.unknown.md net.ia.markdown public.markdown)
$(document_type "Plain Text File" Editor public.plain-text)
$(document_type "Source Code File" Editor public.source-code)
$(source_code_type)
$(document_type "All Documents" Editor public.data)
    </array>
$(usage AppleEvents "to use AppleScript")
$(usage Camera "to use the camera")
$(usage Microphone "to use your microphone")
$(usage Contacts "to use your contacts")
$(usage Calendars "to use your calendar")
$(usage CalendarsFullAccess "full access to your calendar")
$(usage Reminders "to use your reminders")
$(usage RemindersFullAccess "full access to your reminders")
$(usage Location "to use your location information")
$(usage PhotoLibrary "to use your photo library")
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

# The images for Settings > Appearance > Icon. Warp looks for them in upstream's Dock
# plugin, and sets the chosen one on the app itself, so it stays after quitting.
#
# Unlike upstream, the plugin is not registered in the Info.plist (NSDockTilePlugIn).
# It reads the choice from the user defaults, but it is stored in settings.toml, so it
# would always see "default", and it writes a log file to /tmp each time it loads.
PLUGIN=WarpDockTilePlugin.docktileplugin
if [ -d "$HERE/$PLUGIN" ]; then
    mkdir "$APP/Contents/PlugIns"
    cp -R "$HERE/$PLUGIN" "$APP/Contents/PlugIns/"
    xattr -dr com.apple.quarantine "$APP/Contents/PlugIns/$PLUGIN" 2>/dev/null || true
    # Shown when switching back to the default icon, until the next start. icon.png has
    # no margin, which macOS adds to an app icon but not to an image set later.
    if [ -f "$HERE/icon.png" ]; then
        sips -z 412 412 "$HERE/icon.png" --out "$STAGE/default.png" >/dev/null
        sips --padToHeightWidth 512 512 "$STAGE/default.png" \
            --out "$APP/Contents/PlugIns/$PLUGIN/Contents/Resources/warp_2.png" >/dev/null
    fi
    # Ad hoc is enough here: the signature of the app covers it, and signing it with
    # the certificate as well would make macOS ask for the key twice.
    codesign --force --sign - "$APP/Contents/PlugIns/$PLUGIN" 2>/dev/null
fi
plutil -lint -s "$PLIST"

# Last, because any later change to the bundle would break the seal.
#
# Ad hoc, macOS knows the app by the hash of this exact build and forgets its
# permissions at the next one. With the certificate from create-signing-identity.sh
# it goes by bundle ID and certificate, which stay the same.
SIGN_NAME="Warp Local Signing"
IDENTITY=""
[ "$ADHOC" -eq 1 ] || IDENTITY="$(security find-identity -p codesigning | awk -v name="\"$SIGN_NAME\"" 'index($0, name) && !n++ { print $2 }')"
if [ -n "$IDENTITY" ]; then
    # Not falling back to ad hoc on failure: that would quietly drop the permissions.
    output="$(codesign --force --sign "$IDENTITY" --timestamp=none "$APP" 2>&1)" || {
        printf '%s\n' "$output" >&2
        echo "Could not sign with \"$SIGN_NAME\". Nothing was changed." >&2
        echo "If macOS asked to use the key, allow it. Over SSH, the keychain may be locked." >&2
        echo "Use --adhoc to install without it; macOS then asks for permissions again." >&2
        exit 1
    }
    SIGNED="with \"$SIGN_NAME\""
else
    codesign --force --sign - "$APP" 2>/dev/null
    SIGNED="ad hoc, so macOS asks for permissions again after each update"
fi
codesign --verify --strict "$APP"

[ ! -e "$DEST" ] || mv "$DEST" "$STAGE/previous.app"
mv "$APP" "$DEST"

if [ "$QUIET" -eq 0 ]; then
    echo "Installed $TAG"
    echo "  app        $DEST"
    echo "  signed     $SIGNED"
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
