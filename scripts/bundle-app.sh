#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

version="${NANOPANDA_VERSION:-0.1.0}"
build_number="${NANOPANDA_BUILD:-1}"

swift build -c release "$@"
binary_directory="$(swift build -c release --show-bin-path "$@")"
destination="$root/dist/NanoPanda.app"
mkdir -p "$root/dist"
staging="$(mktemp -d "$root/dist/.bundle.XXXXXX")"
cleanup() {
    if [[ -d "$staging/previous.app" && ! -e "$destination" ]]; then
        mv "$staging/previous.app" "$destination"
    fi
    rm -rf "$staging"
}
trap cleanup EXIT

bundle="$staging/NanoPanda.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
install -m 0755 "$binary_directory/NanoPanda" "$bundle/Contents/MacOS/NanoPanda"
install -m 0644 Assets/NanoPanda.icns "$bundle/Contents/Resources/NanoPanda.icns"
cat > "$bundle/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDisplayName</key><string>Nano Panda</string>
    <key>CFBundleName</key><string>Nano Panda</string>
    <key>CFBundleExecutable</key><string>NanoPanda</string>
    <key>CFBundleIconFile</key><string>NanoPanda.icns</string>
    <key>CFBundleIdentifier</key><string>dev.orvice.nanopanda</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${version}</string>
    <key>CFBundleVersion</key><string>${build_number}</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsLocalNetworking</key><true/>
    </dict>
    <key>NSLocalNetworkUsageDescription</key>
    <string>Nano Panda 使用局域网连接你配置的 SSH 环境、S3 兼容服务或 WebDAV 服务器，以应用或同步 MCP 配置。</string>
</dict>
</plist>
PLIST
plutil -lint "$bundle/Contents/Info.plist"
codesign --sign - "$bundle"
codesign --verify --strict "$bundle"
if [[ -e "$destination" ]]; then
    mv "$destination" "$staging/previous.app"
fi
mv "$bundle" "$destination"
printf '%s\n' "$destination"
