import Foundation
import UniformTypeIdentifiers

struct StorageInfo: Identifiable, Equatable {
    let id: UInt32
    let description: String
    let maxCapacity: UInt64
    let freeSpace: UInt64
}

struct DeviceInfo: Equatable {
    let friendlyName: String
    let model: String
    let manufacturer: String
    let serialNumber: String
    var storages: [StorageInfo]
    var vendorID: UInt16 = 0
    var productID: UInt16 = 0
    var partialRead = false
    var partialWrite = false
    var transferID: String { serialNumber.isEmpty ? "" : "\(vendorID)-\(productID)-" + serialNumber }
}

struct LocalEntry: Identifiable, Hashable {
    let id: String
    let url: URL
    let name: String
    let isDirectory: Bool
    let size: UInt64
    let modificationDate: Date

    var isPackage = false
    var isLink = false

    var iconName: String {
        if isLink { return "arrow.turn.up.right" }
        if isPackage { return "app.fill" }
        if isDirectory {
            return "folder.fill"
        }
        return LocalEntry.iconName(for: name)
    }

    var sizeText: String {
        if isDirectory || isPackage {
            return "—"
        }
        return MTPStore.formatSize(size)
    }

    var dateText: String {
        return LocalEntry.dateFormatter.string(from: modificationDate)
    }

    var typeText: String {
        if isDirectory {
            return "文件夹"
        }
        if isLink { return "替身" }
        if url.pathExtension == "app" { return "应用程序" }
        let ext = (name as NSString).pathExtension
        if ext.isEmpty {
            return "文件"
        }
        return ext.uppercased()
    }

    private static let dateFormatter: DateFormatter = makeDateFormatter()

    private static func makeDateFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }

    private static func iconName(for fileName: String) -> String {
        let ext = (fileName as NSString).pathExtension.lowercased()
        switch ext {
        case "swift", "c", "cpp", "h", "py", "js", "ts", "css", "html": return "chevron.left.forwardslash.chevron.right"
        case "pdf": return "doc.richtext.fill"
        case "xlsx", "csv", "xls", "numbers": return "tablecells"
        case "mp3", "m4a", "wav", "flac", "ogg", "aac":
            return "music.note"
        case "jpg", "jpeg", "png", "gif", "bmp", "tiff":
            return "photo"
        case "mp4", "mov", "avi", "mkv":
            return "film"
        case "fit", "gpx", "tcx":
            return "figure.run"
        case "txt", "md", "json", "xml", "log":
            return "doc.text"
        case "zip", "gz", "bz2", "xz", "tar", "tgz", "tbz2", "7z", "rar":
            return "archivebox"
        default:
            return "doc"
        }
    }
}

enum ArchiveFormat: String, CaseIterable, Identifiable {
    case zip
    case tarGz
    case tarBz2

    var id: String {
        return rawValue
    }

    var title: String {
        switch self {
        case .zip:
            return "ZIP"
        case .tarGz:
            return "TAR.GZ"
        case .tarBz2:
            return "TAR.BZ2"
        }
    }

    var fileExtension: String {
        switch self {
        case .zip:
            return "zip"
        case .tarGz:
            return "tar.gz"
        case .tarBz2:
            return "tar.bz2"
        }
    }
}

extension UTType {
    static let localItems = UTType(exportedAs: "com.mtpcommander.local-items")
    static let deviceItems = UTType(exportedAs: "com.mtpcommander.device-items")
}

struct FolderNode: Identifiable, Hashable {
    let id: UInt32
    let parentId: UInt32
    let storageId: UInt32
    let name: String
    let children: [FolderNode]?
}

struct FileItem: Identifiable, Hashable {
    let id: UInt32
    let parentId: UInt32
    let storageId: UInt32
    let name: String
    let size: UInt64
    let modificationDate: Date
    let typeDescription: String
}

struct DownloadRequest {
    let item: FileItem
    let destination: URL
}

struct TransferProgress {
    let sent: UInt64
    let total: UInt64

    var fraction: Double {
        if total == 0 {
            return 0
        }
        return Double(sent) / Double(total)
    }
}

struct TransferState {
    var title: String
    var progress: TransferProgress?
}

struct AlertMessage: Identifiable {
    let id = UUID()
    let text: String
}

enum MTPError: LocalizedError {
    case noDevice
    case connectFailed
    case openFailed
    case notConnected
    case operation(String, String)

    var errorDescription: String? {
        switch self {
        case .noDevice:
            return "未检测到 MTP 设备，请确认设备已连接并解锁。"
        case .connectFailed:
            return "扫描 MTP 设备失败。"
        case .openFailed:
            return "无法打开 MTP 设备。若设备正被其他程序占用（例如 Commander One 的 MTP 挂载），请退出该程序后重试。"
        case .notConnected:
            return "设备尚未连接。"
        case .operation(let title, let detail):
            if detail.isEmpty {
                return title
            }
            return "\(title)：\(detail)"
        }
    }
}

enum MTPEntry: Identifiable {
    case folder(FolderNode)
    case file(FileItem)

    var id: UInt32 {
        switch self {
        case .folder(let folder):
            return folder.id
        case .file(let file):
            return file.id
        }
    }

    var name: String {
        switch self {
        case .folder(let folder):
            return folder.name
        case .file(let file):
            return file.name
        }
    }

    var isFolder: Bool {
        switch self {
        case .folder:
            return true
        case .file:
            return false
        }
    }

    var iconName: String {
        switch self {
        case .folder:
            return "folder.fill"
        case .file(let file):
            return MTPEntry.iconName(for: file.name)
        }
    }

    var sizeText: String {
        switch self {
        case .folder:
            return "—"
        case .file(let file):
            return MTPStore.formatSize(file.size)
        }
    }

    var typeText: String {
        switch self {
        case .folder:
            return "文件夹"
        case .file(let file):
            return file.typeDescription
        }
    }

    var dateText: String {
        switch self {
        case .folder:
            return "—"
        case .file(let file):
            return MTPEntry.dateFormatter.string(from: file.modificationDate)
        }
    }

    var infoText: String {
        switch self {
        case .folder(let folder):
            return """
            名称：\(folder.name)
            类型：文件夹
            对象 ID：\(folder.id)
            父目录 ID：\(folder.parentId)
            存储 ID：\(String(format: "0x%08x", folder.storageId))
            """
        case .file(let file):
            return """
            名称：\(file.name)
            类型：\(file.typeDescription)
            大小：\(file.size) 字节（\(MTPStore.formatSize(file.size))）
            修改时间：\(MTPEntry.dateFormatter.string(from: file.modificationDate))
            对象 ID：\(file.id)
            父目录 ID：\(file.parentId)
            存储 ID：\(String(format: "0x%08x", file.storageId))
            """
        }
    }

    private static let dateFormatter: DateFormatter = makeDateFormatter()

    private static func makeDateFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }

    private static func iconName(for fileName: String) -> String {
        let ext = (fileName as NSString).pathExtension.lowercased()
        switch ext {
        case "swift", "c", "cpp", "h", "py", "js", "ts", "css", "html": return "chevron.left.forwardslash.chevron.right"
        case "pdf": return "doc.richtext.fill"
        case "xlsx", "csv", "xls", "numbers": return "tablecells"
        case "mp3", "m4a", "wav", "flac", "ogg", "aac":
            return "music.note"
        case "jpg", "jpeg", "png", "gif", "bmp", "tiff":
            return "photo"
        case "mp4", "mov", "avi", "mkv":
            return "film"
        case "fit", "gpx", "tcx":
            return "figure.run"
        case "txt", "md", "json", "xml", "log":
            return "doc.text"
        case "zip", "gz", "bz2", "xz", "tar", "tgz", "tbz2", "7z", "rar":
            return "archivebox"
        default:
            return "doc"
        }
    }
}
