import Foundation
import CArchiveBridge

enum ArchiveChange {
    case edit(String)
    case replace(URL)
    case add(URL)
    case remove

    var operation: Int32 {
        switch self {
        case .edit, .replace: return 1
        case .add: return 2
        case .remove: return 3
        }
    }
}

enum ArchiveEditing {
    static func format(_ url: URL) -> String? {
        guard Archives.isArchive(url) else { return nil }
        switch url.pathExtension.lowercased() {
        case "zip", "7z", "tar", "gz", "bz2", "xz": return url.pathExtension.lowercased()
        case "tgz": return "gz"
        case "tbz", "tbz2": return "bz2"
        default: return nil
        }
    }

    static func text(in archive: URL, path: String) throws -> String {
        var data = Data(count: 4 * 1024 * 1024 + 1)
        let size = data.withUnsafeMutableBytes { buffer in
            MCReadMember(archive.path, path, buffer.baseAddress, buffer.count)
        }
        guard size >= 0 else {
            throw FileProblem.message(size == -2 ? "内置编辑器支持 4 MiB 以内的文本，请使用替换文件。" : "无法读取。请检查加密、链接或重名项目。")
        }
        data.count = Int(size)
        guard !data.contains(0), let text = String(data: data, encoding: .utf8) else {
            throw FileProblem.message("内置编辑器支持 UTF-8 文本，其他类型请使用替换文件。")
        }
        return text
    }

    @discardableResult
    static func update(_ archive: URL, expected: FileStamp, path: String, change: ArchiveChange) throws -> URL {
        guard let format = format(archive), expected.regular, expected.links == 1,
              path.components(separatedBy: "/").allSatisfy(FileRules.validName) else {
            throw FileProblem.message("此归档或条目不适合回写。")
        }
        try expected.check(archive)
        let parent = archive.deletingLastPathComponent()
        let id = UUID().uuidString
        let temp = parent.appendingPathComponent(".mtp-part-\(id)")
        let backup = parent.appendingPathComponent("\(archive.lastPathComponent).\(id.prefix(8)).bak")
        let fm = FileManager.default
        var input: URL?
        let textFile = fm.temporaryDirectory.appendingPathComponent(id)
        var removeText = false
        defer { if removeText { try? fm.removeItem(at: textFile) } }
        switch change {
        case .edit(let text):
            try Data(text.utf8).write(to: textFile, options: .withoutOverwriting)
            removeText = true
            input = textFile
        case .add(let url), .replace(let url): input = url
        case .remove: break
        }
        let inputStamp = try input.map(FileStamp.init)
        guard inputStamp?.regular != false, inputStamp?.identity != expected.identity else {
            throw FileProblem.message("请选择另一个普通文件。")
        }
        let handle = try input.map { try FileHandle(forReadingFrom: $0) }
        defer { try? handle?.close() }
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw FileProblem.message("无法创建临时归档") }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        let identity = try FileStamp(temp).identity
        defer { fm.removeTemporary(temp, identity: identity) }
        let status = MCRewriteArchive(archive.path, path, change.operation, handle?.fileDescriptor ?? -1,
                                      inputStamp?.bytes ?? 0, fd, format)
        guard status == 0 else { throw FileProblem.message("重建归档失败，已保留原件。请检查重名、加密、特殊条目和可用空间。") }
        try output.synchronize()
        try output.close()
        if let input, let inputStamp { try inputStamp.check(input) }
        let members = try ArchiveIndex.read(temp)
        guard members.contains(where: { $0.path == path }) == (change.operation != 3) else {
            throw FileProblem.message("回写校验未通过，已保留原件。")
        }
        if case .edit(let text) = change {
            guard try self.text(in: temp, path: path).utf8.elementsEqual(text.utf8) else {
                throw FileProblem.message("文本校验未通过。")
            }
        }
        try fm.setAttributes([.posixPermissions: NSNumber(value: expected.mode & 0o777)], ofItemAtPath: temp.path)
        try expected.replace(archive, with: temp, backup: backup)
        return backup
    }
}
