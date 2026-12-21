import SwiftUI
import HarborCore
import UniformTypeIdentifiers

enum DiskLayout: String, CaseIterable {
    case chart = "Диаграмма", map = "Карта", list = "Список"
}

struct DiskFilter {
    var minimumMB = 0
    var suffix = ""
    var active: Bool { minimumMB > 0 || !suffix.isEmpty }

    func apply(_ entries: [Entry], age: AgeFilter) -> [Entry] {
        let ext = suffix.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return entries.filter {
            $0.bytes >= Int64(minimumMB) * 1_000_000 && age.matches($0.activity) &&
                (ext.isEmpty || (!$0.folder && $0.url.pathExtension.lowercased() == ext))
        }
    }
}

struct MapTile: Identifiable {
    let id: Int
    let frame: CGRect

    // Bisect on the long axis at the boundary nearest half the remaining weight.
    static func layout(_ weights: [Int64], in bounds: CGRect) -> [Self] {
        let indices = weights.indices.filter { weights[$0] > 0 }
        var result: [Self] = []
        func split(_ ids: ArraySlice<Int>, _ box: CGRect) {
            guard let first = ids.first else { return }
            if ids.count == 1 { result.append(Self(id: first, frame: box)); return }
            let total = ids.reduce(0.0) { $0 + Double(weights[$1]) }
            var sum = Double(weights[first])
            var count = 1
            for index in ids.dropFirst().dropLast() {
                let next = sum + Double(weights[index])
                if abs(next - total / 2) >= abs(sum - total / 2) { break }
                sum = next
                count += 1
            }
            let horizontal = box.width >= box.height
            let (left, right) = box.divided(atDistance: (horizontal ? box.width : box.height) * sum / total,
                                            from: horizontal ? .minXEdge : .minYEdge)
            split(ids.prefix(count), left)
            split(ids.dropFirst(count), right)
        }
        split(indices[...], bounds)
        return result
    }
}

struct Treemap: View {
    let entries: [Entry]
    let open: (Entry) -> Void
    let preview: (URL) -> Void
    let clean: (URL) -> Void
    let list: () -> Void
    @Binding var pointed: URL?
    @State private var hovered: Int?

    private func color(_ item: Entry) -> Color {
        if item.folder { return .blue }
        guard let type = UTType(filenameExtension: item.url.pathExtension) else { return .gray }
        if type.conforms(to: .audiovisualContent) { return .purple }
        if type.conforms(to: .image) { return .teal }
        if type.conforms(to: .archive) { return .orange }
        return .indigo
    }

    var body: some View {
        let visible = Array(entries.prefix(100))
        let weights = visible.map(\.bytes) + [entries.dropFirst(100).reduce(Int64(0)) { $0 + $1.bytes }]
        VStack(spacing: 8) {
            GeometryReader { geo in
                ForEach(MapTile.layout(weights, in: CGRect(origin: .zero, size: geo.size))) { tile in
                    let item = tile.id < visible.count ? visible[tile.id] : nil
                    cell(tile, item: item, bytes: weights[tile.id])
                }
            }
            if let hovered, hovered < visible.count {
                Text(visible[hovered].url.shortPath + " • " + visible[hovered].bytes.size)
                    .lineLimit(1).truncationMode(.middle)
            } else {
                Text("Площадь по размеру • Папки синие • Пробел для просмотра • Правый клик для очистки")
            }
        }.font(.callout).foregroundStyle(.secondary)
    }

    private func cell(_ tile: MapTile, item: Entry?, bytes: Int64) -> some View {
        let name = item?.url.lastPathComponent ?? "Остальные • \(entries.count - 100)"
        let frame = tile.frame
        return Button {
            if let item { open(item) } else { list() }
        } label: {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 6)
                    .fill((item.map(color) ?? Color.gray).gradient)
                    .opacity(hovered == tile.id ? 0.74 : 1)
                if frame.width > 54 && frame.height > 25 {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(name).font(.headline).lineLimit(1).truncationMode(.middle)
                        if frame.height > 49 {
                            Text(bytes.size).font(.callout).lineLimit(1)
                        }
                    }.foregroundStyle(.white).shadow(color: .black.opacity(0.65), radius: 2, y: 1).padding(7)
                }
            }.frame(width: max(0, frame.width - 2), height: max(0, frame.height - 2)).clipped()
        }.buttonStyle(.plain)
            .accessibilityLabel(name + " • " + bytes.size)
            .help((item?.url.path ?? name) + " • " + bytes.size)
            .onHover { inside in
                if inside { hovered = tile.id; pointed = item?.url }
                else if hovered == tile.id { hovered = nil; pointed = nil }
            }
            .contextMenu {
                if let item {
                    Button("Быстрый просмотр") { preview(item.url) }
                    Button("Найти в умной очистке") { clean(item.url) }
                    Button("Показать в Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
                } else { Button("Перейти к списку", action: list) }
            }
            .position(x: frame.midX, y: frame.midY)
    }
}
