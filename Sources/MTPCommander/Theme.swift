import SwiftUI

extension Color {
    static let brand = Color(nsColor: .brand)
    static let folder = Color(nsColor: .folder)
    static let paper = Color(nsColor: .textBackgroundColor)
    static let rail = Color(nsColor: .surface(light: 0xF3F6F8, dark: 0x202326))
    static let chrome = Color(nsColor: .surface(light: 0xF8F9FB, dark: 0x282A2E))
    static let rule = Color(nsColor: .surface(light: 0xE0E5E8, dark: 0x3A3D41))
    static let secondaryInk = Color(nsColor: .surface(light: 0x687581, dark: 0xA7B2BB))
}

extension NSColor {
    static let brand = surface(light: 0x087F77, dark: 0x50D5C1)
    static let folder = surface(light: 0x4D9DE0, dark: 0x69B8F5)

    static func surface(light: Int, dark: Int) -> NSColor {
        NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
    }
}

struct ToolButton: View {
    let icon: String
    let title: String
    var selected = false
    var size: CGFloat = 27
    var action: () -> Void
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .frame(width: size, height: size)
                .foregroundStyle(selected ? Color.brand : .primary.opacity(0.8))
                .background(selected ? Color.brand.opacity(0.11) : .primary.opacity(hovered ? 0.065 : 0),
                            in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.3)
        .onHover { hovered = $0 }
        .help(title)
        .accessibilityLabel(title)
    }
}

struct Rule: View {
    var vertical = false
    var body: some View {
        if vertical { Color.rule.frame(width: 1) }
        else { Color.rule.frame(height: 1) }
    }
}

extension URL {
    var folderLabel: String {
        if path == "/" { return "Macintosh HD" }
        if self == FileManager.default.homeDirectoryForCurrentUser { return "个人文件夹" }
        switch path {
        case "/Applications": return "应用程序"
        case "/System/Applications/Utilities": return "实用工具"
        default: return lastPathComponent
        }
    }
}

extension LocalEntry {
    var tint: NSColor {
        switch iconName {
        case "folder.fill": return .folder
        case "archivebox": return .systemOrange
        case "music.note", "doc.richtext.fill": return .systemRed
        case "film", "photo": return .systemPurple
        case "tablecells": return .systemGreen
        case "doc": return .secondaryLabelColor
        default: return .brand
        }
    }
}

struct LayoutSymbol: View {
    let layout: PaneLayout
    var body: some View {
        HStack(spacing: 2) {
            column(split: layout == .four)
            if layout != .one { column(split: layout.rawValue >= 3) }
        }.frame(width: 17, height: 13)
    }

    private func column(split: Bool) -> some View {
        VStack(spacing: 1.5) {
            RoundedRectangle(cornerRadius: 1.7).strokeBorder(lineWidth: 1.3)
            if split { RoundedRectangle(cornerRadius: 1.7).strokeBorder(lineWidth: 1.3) }
        }
    }
}
