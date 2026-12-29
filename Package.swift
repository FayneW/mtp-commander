// swift-tools-version: 5.9
import PackageDescription
import Foundation

let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Vendor/libmtp")
let env = ProcessInfo.processInfo.environment
let usb = env["LIBUSB_PREFIX"] ?? (FileManager.default.fileExists(atPath: "/opt/homebrew/opt/libusb") ?
    "/opt/homebrew/opt/libusb" : "/usr/local/opt/libusb")
let archive = env["LIBARCHIVE_PREFIX"] ?? (FileManager.default.fileExists(atPath: "/opt/homebrew/opt/libarchive") ?
    "/opt/homebrew/opt/libarchive" : "/usr/local/opt/libarchive")
let nativeLibraries: [LinkerSetting] = [
    .unsafeFlags([source.appendingPathComponent("src/.libs/libmtp.a").path, usb + "/lib/libusb-1.0.a"]),
    .linkedLibrary("objc"), .linkedFramework("IOKit"), .linkedFramework("CoreFoundation"),
    .linkedFramework("Security")
]

let package = Package(
    name: "MTPCommander",
    platforms: [.macOS(env["MTP_MACOS_TARGET"] ?? "14.0")],
    targets: [
        .target(name: "CLibmtp", publicHeadersPath: "include", linkerSettings: nativeLibraries),
        .target(name: "CPhone", publicHeadersPath: "include"),
        .target(name: "CArchiveBridge", publicHeadersPath: "include",
                cSettings: [.unsafeFlags(["-I" + archive + "/include"])],
                linkerSettings: [.linkedLibrary("archive")]),
        .executableTarget(name: "MTPCommander", dependencies: ["CLibmtp", "CArchiveBridge", "CPhone"]),
    ]
)
