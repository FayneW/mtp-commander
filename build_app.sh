#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

revision=40861abb00e3414fc75254069883b2b9f6706c36
archive="Vendor/libmtp-$revision.tar.gz"
if [[ ! -f Vendor/libmtp/configure.ac ]]; then
    mkdir -p Vendor/libmtp
    curl -fsSL --retry 3 "https://codeload.github.com/libmtp/libmtp/tar.gz/$revision" -o "$archive"
    echo "04e1ab56e2d2347d1be4715ba0d61346dd6428d83c05d0b1af87cb8aaf3e06f8  $archive" | shasum -a 256 -c -
    tar -xzf "$archive" -C Vendor/libmtp --strip-components=1
fi
if [[ ! -f Vendor/libmtp/src/Makefile ]]; then
    (cd Vendor/libmtp && ./autogen.sh --enable-static --disable-shared </dev/null)
fi
make -C Vendor/libmtp/src libmtp.la

# A prebuilt libusb or libmtp may require a newer OS than the Swift sources.
if [[ -z "${LIBUSB_PREFIX:-}" ]]; then
    if [[ -d /opt/homebrew/opt/libusb ]]; then
        export LIBUSB_PREFIX=/opt/homebrew/opt/libusb
    else
        export LIBUSB_PREFIX=/usr/local/opt/libusb
    fi
fi
MTP_MACOS_TARGET=$(otool -l Vendor/libmtp/src/.libs/libmtp.a "$LIBUSB_PREFIX/lib/libusb-1.0.a" |
    awk 'BEGIN { major=14; minor=0 }
        $1=="minos" {
            split($2, v, ".")
            if (v[1]+0>major || (v[1]+0==major && v[2]+0>minor)) { major=v[1]+0; minor=v[2]+0 }
        }
        END { print major "." minor }')
export MTP_MACOS_TARGET
echo "Building for macOS $MTP_MACOS_TARGET or later"
swift build -c release

APP_NAME="MTP Commander"
BUNDLE="dist/${APP_NAME}.app"

ICONSET=".build/Commander.iconset"
mkdir -p "$ICONSET"
swift Tools/MakeIcon.swift "$ICONSET"
iconutil -c icns "$ICONSET" -o .build/Commander.icns
if [ -d "$BUNDLE" ]; then
    python3 -c 'import shutil, sys; shutil.rmtree(sys.argv[1])' "$BUNDLE"
fi

mkdir -p "$BUNDLE/Contents/MacOS" "$BUNDLE/Contents/Resources"
cp .build/Commander.icns "$BUNDLE/Contents/Resources/"
cp ".build/release/MTPCommander" "$BUNDLE/Contents/MacOS/MTPCommander"

cat > "$BUNDLE/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>MTP Commander</string>
    <key>CFBundleDisplayName</key>
    <string>MTP Commander</string>
    <key>CFBundleIconFile</key>
    <string>Commander.icns</string>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleIdentifier</key>
    <string>com.mtpcommander.app</string>
    <key>CFBundleVersion</key>
    <string>1.2.1</string>
    <key>CFBundleShortVersionString</key>
    <string>1.2.1</string>
    <key>CFBundleExecutable</key>
    <string>MTPCommander</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSCameraUsageDescription</key>
    <string>用于浏览并导入已连接 iPhone 或 iPad 上所选的照片和视频。</string>
    <key>NSRemovableVolumesUsageDescription</key>
    <string>用于在已连接的磁盘上管理文件和分析空间占用。</string>
    <key>NSDesktopFolderUsageDescription</key>
    <string>用于在文件管理器中浏览桌面上的文件并进行设备传输。</string>
    <key>NSDocumentsFolderUsageDescription</key>
    <string>用于在文件管理器中浏览文稿中的文件并进行设备传输。</string>
    <key>NSDownloadsFolderUsageDescription</key>
    <string>用于在文件管理器中浏览下载文件夹并进行设备传输。</string>
    <key>UTExportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>com.mtpcommander.local-items</string>
            <key>UTTypeConformsTo</key>
            <array><string>public.data</string></array>
        </dict>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>com.mtpcommander.device-items</string>
            <key>UTTypeDescription</key>
            <string>MTP Device Items</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.data</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
PLIST

/usr/bin/plutil -replace LSMinimumSystemVersion -string "$MTP_MACOS_TARGET" "$BUNDLE/Contents/Info.plist"
mkdir -p "$BUNDLE/Contents/Resources/Licenses"
cp THIRD_PARTY.md "$BUNDLE/Contents/Resources/Licenses/"
cp LICENSE "$BUNDLE/Contents/Resources/Licenses/MTP-Commander.txt"
cp Vendor/libmtp/COPYING "$BUNDLE/Contents/Resources/Licenses/libmtp-LGPL-2.1.txt"
cp "$LIBUSB_PREFIX/COPYING" "$BUNDLE/Contents/Resources/Licenses/libusb.txt"
if [[ -d Vendor/mobile/lib/pkgconfig ]]; then
    export PKG_CONFIG_PATH="$PWD/Vendor/mobile/lib/pkgconfig:${PKG_CONFIG_PATH:-}"
fi
if pkg-config --exists libimobiledevice-1.0 libplist-2.0; then
    python3 Tools/BundlePhone.py "$BUNDLE"
else
    echo "iOS file sharing disabled. Install libimobiledevice and libplist to enable it." >&2
fi
codesign --force --deep --sign - "$BUNDLE"
echo "Built $BUNDLE"
