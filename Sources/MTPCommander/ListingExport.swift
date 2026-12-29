import AppKit
import UniformTypeIdentifiers

enum ListingExport {
    static func lines(_ entries: [LocalEntry]) -> [[String]] {
        [["名称", "种类", "大小（字节）", "修改日期", "路径"]] + entries.map {
            [$0.name, $0.typeText, $0.isDirectory ? "" : String($0.size), $0.dateText, $0.id]
        }
    }

    static func csv(_ entries: [LocalEntry]) -> String {
        lines(entries).map { columns in
            columns.map { value in
                let protect = value.first.map { "=+-@\t\r\n".contains($0) } ?? false
                return "\"" + (protect ? "'" : "") + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            }.joined(separator: ",")
        }.joined(separator: "\r\n")
    }

    static func save(_ store: LocalStore) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = store.currentDirectory.folderLabel + ".csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let entries = store.entries
        DispatchQueue.global(qos: .utility).async {
            do { try ("\u{feff}" + csv(entries)).write(to: url, atomically: true, encoding: .utf8) }
            catch { DispatchQueue.main.async { store.alertMessage = AlertMessage(text: error.localizedDescription) } }
        }
    }

    static func printList(_ store: LocalStore) {
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 500, height: 700))
        view.string = lines(store.entries).map { $0.joined(separator: "\t") }.joined(separator: "\n")
        view.font = .systemFont(ofSize: 10)
        view.sizeToFit()
        NSPrintOperation(view: view).run()
    }
}
