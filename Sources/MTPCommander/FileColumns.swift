import AppKit
import SwiftUI

struct ColumnWidths: Codable, Equatable {
    var date: CGFloat = 126
    var size: CGFloat = 84
    var kind: CGFloat = 86

    subscript(field: SortField) -> CGFloat {
        get {
            switch field {
            case .modified: return date
            case .size: return size
            case .kind: return kind
            case .name: return 0 // Name always takes the space left over.
            }
        }
        set {
            switch field {
            case .modified: date = newValue
            case .size: size = newValue
            case .kind: kind = newValue
            case .name: break
            }
        }
    }
}

/// Share column preferences across tabs within one pane. Only persist completed drags.
final class PaneColumns: ObservableObject {
    private let defaults: UserDefaults
    private let key: String?
    @Published var widths: ColumnWidths {
        didSet {
            if let key, oldValue != widths {
                defaults.set(try? JSONEncoder().encode(widths), forKey: key)
            }
        }
    }

    init(slot: Int? = nil, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let key = slot.map { "columns.pane.\($0)" }
        self.key = key
        widths = key.flatMap { defaults.data(forKey: $0) }
            .flatMap { try? JSONDecoder().decode(ColumnWidths.self, from: $0) } ?? ColumnWidths()
    }
}

struct FileColumns {
    struct Band: Identifiable {
        let id: SortField
        let x: CGFloat
        let width: CGFloat
    }

    // The inset list supplies the outer margins, including room for a persistent scrollbar.
    static let leading: CGFloat = 26
    static let trailing: CGFloat = 42
    static let rowInsets = EdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 0)
    static let minimum = ColumnWidths(date: 82, size: 58, kind: 59)
    static let minimumName: CGFloat = 100
    let bands: [Band]
    let displayed: ColumnWidths

    init(width: CGFloat, fields: [SortField], preferred: ColumnWidths) {
        var actual = preferred
        var space = max(0, width - Self.leading - Self.trailing - Self.minimumName)
        let metadata = fields.filter { $0 != .name }
        let minimum = metadata.reduce(CGFloat.zero) { $0 + Self.minimum[$1] }
        // Preserve the trailing column where possible. Never overwrite stored widths on resize.
        var reserve = minimum
        for field in metadata.reversed() {
            reserve -= Self.minimum[field]
            actual[field] = max(0, min(space - reserve, max(Self.minimum[field], preferred[field])))
            space -= actual[field]
        }
        displayed = actual
        var x = max(0, width - Self.trailing - metadata.reduce(CGFloat.zero) { $0 + actual[$1] })
        var result = [Band(id: .name, x: 0, width: metadata.isEmpty ? width : x)]
        for field in metadata {
            let span = actual[field] + (field == metadata.last ? Self.trailing : 0)
            result.append(Band(id: field, x: x, width: span))
            x += span
        }
        bands = result
    }

    /// Move the boundary immediately before field. Borrow from the next neighbour only
    /// once the adjacent column hits its minimum, keeping the pointer on the boundary.
    func dragged(before field: SortField, by offset: CGFloat) -> ColumnWidths {
        guard let index = bands.firstIndex(where: { $0.id == field }), index > 0 else { return displayed }
        var result = displayed
        let after = bands[index...].map(\.id)
        let before = bands[1..<index].map(\.id).reversed()
        let delta = offset.rounded()
        if delta > 0 {
            var remaining = delta
            for id in after {
                let take = min(remaining, max(0, result[id] - Self.minimum[id]))
                result[id] -= take
                remaining -= take
            }
            if let previous = before.first { result[previous] += delta - remaining }
        } else {
            var remaining = -delta
            for id in before {
                let take = min(remaining, max(0, result[id] - Self.minimum[id]))
                result[id] -= take
                remaining -= take
            }
            let available = max(0, bands[0].width - Self.leading - Self.minimumName)
            result[field] += -delta - remaining + min(remaining, available)
        }
        return result
    }
}

/// Use the same boundaries as the header. Extra space from auto-hiding scrollbars
/// stays to the right, so the columns never jump when the folder contents change.
struct FileCells<Label: View>: View {
    let columns: FileColumns
    let value: (SortField) -> String
    @ViewBuilder let label: () -> Label

    var body: some View {
        HStack(spacing: 0) {
            let name = columns.bands[0]
            label()
                .padding(.trailing, columns.bands.count == 1 ? FileColumns.trailing : 8)
                .frame(width: max(0, name.width - FileColumns.leading), alignment: .leading)
            ForEach(columns.bands.dropFirst()) { band in
                let full = value(band.id)
                let width = columns.displayed[band.id]
                let date = band.id == .modified
                let last = band.id == columns.bands.last?.id
                let short = date && width < (last ? 111 : 119)
                Text(short ? String(full.prefix(10)) : full)
                    .font(.system(size: 11)).monospacedDigit()
                    .foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.9)
                    .help(full)
                    .padding(.leading, 8).padding(.trailing, last ? 0 : 8)
                    .frame(width: width, alignment: date ? .leading : .trailing)
            }
            Spacer(minLength: 0)
        }.contentShape(Rectangle())
    }
}

struct FileTable<Rows: View>: View {
    @ObservedObject var preferences: PaneColumns
    let fields: [SortField]
    let order: SortOrder
    let sort: (SortField) -> Void
    let sample: (SortField) -> [String]
    var local: LocalStore? = nil
    @ViewBuilder let rows: (FileColumns) -> Rows
    @State private var draft: ColumnWidths?

    var body: some View {
        GeometryReader { geometry in
            let layout = FileColumns(width: geometry.size.width, fields: fields, preferred: draft ?? preferences.widths)
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    ForEach(layout.bands) { band in
                        ColumnHeader(band: band, last: band.id == layout.bands.last?.id, order: order,
                                     hiddenSort: band.id == .name && !fields.contains(order.field), sort: sort)
                    }
                }
                .frame(height: 28)
                .background(Color.chrome)
                .overlay(alignment: .leading) {
                    ForEach(layout.bands.dropFirst()) { band in
                        ResizeGrip(hint: "拖动调整列宽，双击适应「\(band.id.rawValue)」内容") { delta, done in
                            let widths = layout.dragged(before: band.id, by: delta)
                            if done {
                                preferences.widths = widths
                                draft = nil
                            } else { draft = widths }
                        } reset: { fit([band.id]) }
                        .frame(width: 10, height: 28)
                        .offset(x: band.x - 5)
                    }
                }
                .contextMenu {
                    if let local {
                        LocalColumnMenu(store: local)
                        Divider()
                    }
                    Button("按内容调整列宽") { fit(fields) }.disabled(fields.count == 1)
                    Button("恢复默认列宽") { preferences.widths = ColumnWidths() }
                }
                Rule()
                rows(layout)
            }
        }
    }

    private func fit(_ targets: [SortField]) {
        var widths = preferences.widths
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        for field in targets where field != .name {
            let longest = Set(sample(field)).map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
            widths[field] = min(320, max(FileColumns.minimum[field], ceil(longest) + 20))
        }
        preferences.widths = widths
    }
}

private struct ColumnHeader: View {
    let band: FileColumns.Band
    let last: Bool
    let order: SortOrder
    let hiddenSort: Bool
    let sort: (SortField) -> Void
    @State private var hovered = false

    var body: some View {
        let active = order.field == band.id
        let nextAscending = active ? !order.ascending : band.id == .name || band.id == .kind
        return Button { sort(band.id) } label: {
            HStack(spacing: 4) {
                Text(band.id.rawValue).lineLimit(1)
                if hiddenSort {
                    Spacer(minLength: 0)
                    Text("按" + order.field.rawValue).font(.system(size: 10)).lineLimit(1)
                }
                if active || hiddenSort {
                    Image(systemName: order.ascending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9, weight: .bold)).foregroundStyle(Color.brand)
                }
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(active ? Color.primary : Color.secondaryInk)
            .padding(.leading, band.id == .name ? FileColumns.leading : 8)
            .padding(.trailing, last ? FileColumns.trailing : 8)
            .frame(width: band.width, height: 28, alignment: band.id == .size || band.id == .kind ? .trailing : .leading)
            .background(hovered ? Color.primary.opacity(0.055) : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel(band.id.rawValue)
        .accessibilityValue(hiddenSort ? "按" + order.field.rawValue + (order.ascending ? "升序" : "降序")
                            : active ? (order.ascending ? "升序" : "降序") : "未排序")
        .help("按\(band.id.rawValue)\(nextAscending ? "升序" : "降序")排列 · 右键设置列")
    }
}

struct LocalColumnMenu: View {
    @ObservedObject var store: LocalStore
    @AppStorage("dateColumn") private var dateColumn = true
    @AppStorage("sizeColumn") private var sizeColumn = true

    var body: some View {
        if store.viewMode == .details {
            Toggle("修改日期列", isOn: $dateColumn)
            Toggle("大小列", isOn: $sizeColumn)
            Divider()
        }
        Menu("排序方式") {
            Picker("排序依据", selection: Binding(get: { store.sort.field }, set: { store.chooseSort($0) })) {
                ForEach(SortField.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.inline)
            Divider()
            Picker("顺序", selection: $store.sort.ascending) {
                Text("升序").tag(true)
                Text("降序").tag(false)
            }.pickerStyle(.inline)
            Toggle("文件夹排在前面", isOn: $store.sort.foldersFirst)
        }
    }
}

/// AppKit owns the mouse sequence so a drag can never trigger the sort button below it.
struct ResizeGrip: NSViewRepresentable {
    let hint: String
    var fullHeight = false
    let resize: (CGFloat, Bool) -> Void
    let reset: () -> Void

    func makeNSView(context: Context) -> Grip { Grip() }
    func updateNSView(_ view: Grip, context: Context) {
        view.resize = resize
        view.reset = reset
        view.toolTip = hint
        view.fullHeight = fullHeight
    }

    final class Grip: HandleCursorView {
        var resize: ((CGFloat, Bool) -> Void)?
        var reset: (() -> Void)?
        var fullHeight = false
        private var start: CGFloat = 0
        private var session: ((CGFloat, Bool) -> Void)?
        private var dragging = false

        override var handleCursor: NSCursor { WindowCursorRouter.dividerCursor(vertical: true) }

        override func draw(_ dirtyRect: NSRect) {
            let highlight = hovered || dragging
            (highlight ? NSColor.brand : NSColor.separatorColor).setFill()
            let inset: CGFloat = fullHeight ? 0 : 6
            NSRect(x: bounds.midX - (highlight ? 1 : 0.5), y: inset,
                   width: highlight ? 2 : 1, height: max(0, bounds.height - 2 * inset)).fill()
        }
        override func mouseDown(with event: NSEvent) {
            beginPress()
            if event.clickCount == 2 { reset?(); return }
            start = event.locationInWindow.x
            session = resize // Retain the original layout while live updates move the grip.
        }
        override func mouseDragged(with event: NSEvent) {
            let delta = event.locationInWindow.x - start
            guard session != nil, dragging || abs(delta) >= 2 else { return }
            dragging = true
            needsDisplay = true
            session?(delta, false)
            maintainPress()
        }
        override func mouseUp(with event: NSEvent) {
            if dragging { session?(event.locationInWindow.x - start, true) }
            dragging = false
            session = nil
            needsDisplay = true
            endPress(at: event.locationInWindow)
            // Double-click fitting or a clamped resize can move the divider away
            // from the pointer without another mouse event.
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window, !self.pressed, self.hovered else { return }
                if !window.isKeyWindow || !self.visibleRect.contains(self.convert(window.mouseLocationOutsideOfEventStream, from: nil)) {
                    self.relinquishCursor()
                }
            }
        }
    }
}
