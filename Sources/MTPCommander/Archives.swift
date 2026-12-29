import Foundation

enum Archives {
    static func isArchive(_ url: URL) -> Bool {
        return archiveKind(for: url) != nil
    }

    static func archiveBaseName(for url: URL) -> String? {
        guard let info = archiveKind(for: url) else {
            return nil
        }
        return info.baseName
    }

    fileprivate enum ArchiveKind {
        case zip
        case tar
    }

    fileprivate static func archiveKind(for url: URL) -> (kind: ArchiveKind, baseName: String)? {
        let name = url.lastPathComponent
        let lower = name.lowercased()
        let suffixes: [(suffix: String, kind: ArchiveKind)] = [
            (".tar.gz", .tar),
            (".tar.bz2", .tar),
            (".tar.xz", .tar),
            (".tgz", .tar),
            (".tbz2", .tar),
            (".tbz", .tar),
            (".tar", .tar),
            (".zip", .zip), (".7z", .tar), (".rar", .tar)
        ]
        for item in suffixes {
            if lower.hasSuffix(item.suffix) {
                let endIndex = name.index(name.endIndex, offsetBy: -item.suffix.count)
                let base = String(name[..<endIndex])
                return (item.kind, base.isEmpty ? "解压结果" : base)
            }
        }
        return nil
    }

    fileprivate static func uniqueDirectoryURL(base: URL) -> URL {
        let manager = FileManager.default
        if !manager.fileExists(atPath: base.path) {
            return base
        }
        var index = 2
        while index < 1000 {
            let candidate = base.deletingLastPathComponent().appendingPathComponent("\(base.lastPathComponent) \(index)")
            if !manager.fileExists(atPath: candidate.path) {
                return candidate
            }
            index += 1
        }
        return base.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
    }

    fileprivate static func runCompression(directory: URL, destination: URL, names: [String], format: ArchiveFormat) -> String? {
        let executable: String
        let arguments: [String]
        switch format {
        case .zip:
            executable = "/usr/bin/zip"
            arguments = ["-r", "-q", "-y", destination.path, "--"] + names
        case .tarGz:
            executable = "/usr/bin/tar"
            arguments = ["-czf", destination.path, "--"] + names
        case .tarBz2:
            executable = "/usr/bin/tar"
            arguments = ["-cjf", destination.path, "--"] + names
        }
        if let error = runProcess(executable: executable, arguments: arguments, directory: directory) {
            return "压缩失败：\(error)"
        }
        return nil
    }

    fileprivate static func runExtraction(archive: URL, destination: URL, kind: ArchiveKind, member: ArchiveMember?) -> String? {
        do {
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        } catch {
            return "解压失败：\(error.localizedDescription)"
        }
        let executable: String
        let arguments: [String]
        if let member {
            executable = "/usr/bin/tar"
            arguments = ["-xf", archive.path, "-C", destination.path, "--", member.path]
        } else if kind == .zip {
            executable = "/usr/bin/ditto"
            arguments = ["-x", "-k", archive.path, destination.path]
        } else {
            executable = "/usr/bin/tar"
            arguments = ["-xf", archive.path, "-C", destination.path]
        }
        if let error = runProcess(executable: executable, arguments: arguments, directory: nil) {
            try? FileManager.default.removeItem(at: destination)
            return "解压失败：\(error)"
        }
        return nil
    }

    fileprivate static func runProcess(executable: String, arguments: [String], directory: URL?) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let directory = directory {
            process.currentDirectoryURL = directory
        }
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardError = pipe
        process.standardOutput = pipe
        do {
            try process.run()
        } catch {
            return error.localizedDescription
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if process.terminationStatus == 0 {
            return nil
        }
        let output = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if output.isEmpty {
            return "进程退出码 \(process.terminationStatus)"
        }
        return output
    }
}

extension FileJobs {
    func compress(_ urls: [URL], in directory: URL, name: String, format: ArchiveFormat) {
        guard !urls.isEmpty else { return }
        submit("压缩", items: [directory], changed: [directory.path]) { dir in
            guard urls.allSatisfy({ $0.deletingLastPathComponent().path == dir.path }) else {
                throw FileProblem.message("请在同一文件夹内选择要压缩的项目")
            }
            let suffix = "." + format.fileExtension
            let target = try FileRules.child(name.lowercased().hasSuffix(suffix) ? name : name + suffix, in: dir)
            try FileRules.requireAvailable(target)
            let temp = dir.appendingPathComponent(".\(UUID().uuidString)" + suffix)
            defer { try? FileManager.default.removeItem(at: temp) }
            if let error = Archives.runCompression(directory: dir, destination: temp,
                names: urls.map(\.lastPathComponent), format: format) {
                throw FileProblem.message(error)
            }
            try FileManager.default.moveItem(at: temp, to: target)
        }
    }

    func extract(_ urls: [URL], subfolder: Bool, member: ArchiveMember? = nil) {
        guard member?.canExtract != false else { return }
        submit("解压", items: urls, changed: Set(urls.map { $0.deletingLastPathComponent().path })) { archive in
            guard let info = Archives.archiveKind(for: archive) else { throw FileProblem.message("不支持此格式") }
            let parent = archive.deletingLastPathComponent()
            let staging = parent.appendingPathComponent(".\(UUID().uuidString)")
            if let error = Archives.runExtraction(archive: archive, destination: staging, kind: info.kind, member: member) {
                throw FileProblem.message(error)
            }
            let fm = FileManager.default
            defer { try? fm.removeItem(at: staging) }
            if subfolder {
                let base = try FileRules.child(info.baseName, in: parent)
                try fm.moveItem(at: staging, to: Archives.uniqueDirectoryURL(base: base))
            } else {
                let items = try fm.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil)
                for item in items { try FileRules.requireAvailable(parent.appendingPathComponent(item.lastPathComponent)) }
                for item in items { try fm.moveItem(at: item, to: parent.appendingPathComponent(item.lastPathComponent)) }
            }
        }
    }
}
