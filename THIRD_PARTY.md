# Third-party components

The MIT license in this repository applies to MTP Commander source code. Dependencies are not vendored in Git. Each component remains under its upstream license.

- [libmtp](https://github.com/libmtp/libmtp/tree/40861abb00e3414fc75254069883b2b9f6706c36) and [libusb](https://github.com/libusb/libusb) provide MTP and USB transport. Both are LGPL libraries. The build script downloads the pinned libmtp source into the ignored Vendor directory, then links the locally built archive and the libusb archive.
- [libarchive](https://github.com/libarchive/libarchive) provides archive streaming under BSD-style terms. The build uses installed headers and the macOS system library.
- iOS file sharing uses the LGPL libraries [libimobiledevice](https://github.com/libimobiledevice/libimobiledevice), [libimobiledevice-glue](https://github.com/libimobiledevice/libimobiledevice-glue), [libplist](https://github.com/libimobiledevice/libplist), [libusbmuxd](https://github.com/libimobiledevice/libusbmuxd) and, when required by the installed build, [libtatsu](https://github.com/libimobiledevice/libtatsu). Only the libraries are used. The optional transport can also link to [OpenSSL](https://www.openssl.org/source/) under its upstream license.
- [rclone](https://github.com/rclone/rclone) is an optional external program under the MIT license. It is not included in the application.
- SwiftUI, AppKit, ImageCaptureCore, Quick Look and the command-line tools supplied by Apple are macOS or Xcode components.

To rebuild against modified libraries, use the corresponding source tree in Vendor/libmtp, set LIBUSB_PREFIX and LIBARCHIVE_PREFIX, or select iOS dependencies through PKG_CONFIG_PATH. Rebuild with the included build_app.sh script. If redistributing a binary, include the required third-party notices and satisfy the applicable source and relinking requirements.
