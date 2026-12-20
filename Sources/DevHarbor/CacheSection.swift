import HarborCore
import SwiftUI

struct CacheSection: Identifiable {
    let id: String
    let items: [Candidate]
    var first: Candidate { items[0] }
    var title: String { first.cacheGroup ?? first.title }
    var total: Int64 { items.total }
    var available: Set<String> { Set(items.filter { $0.blockedReason == nil }.map(\.id)) }

    static func sections(_ items: [Candidate]) -> [Self] {
        Dictionary(grouping: items) { $0.cacheGroup ?? $0.id }
            .map { Self(id: $0.key, items: $0.value) }
            .sorted { lhs, rhs in
                let a = lhs.total, b = rhs.total
                return a == b ? lhs.id < rhs.id : a > b
            }
    }

    var ageRange: String {
        let now = Date()
        let ages = items.compactMap { $0.activity?.days(at: now) }
        guard let minAge = ages.min(), let maxAge = ages.max() else { return "Дата неизвестна" }
        if minAge == maxAge { return first.activity.activityLabel }
        return "Последние изменения • от \(minAge) до \(maxAge) дн. назад"
    }
}

struct CacheHeader: View {
    @Bindable var model: Model
    let group: CacheSection
    @Binding var expanded: Set<String>

    var body: some View {
        let cache = group.first.risk == .cache
        let selectable = group.available
        let selected = model.selected.intersection(selectable).count
        let all = selected == selectable.count && selected > 0
        HStack(spacing: 9) {
            if selected > 0 && !all {
                Button { model.selected.subtract(selectable) } label: {
                    Image(systemName: "minus.square.fill").font(.system(size: 17)).foregroundStyle(Color.accentColor)
                        .frame(width: 16)
                }.buttonStyle(.plain).help("Частичный выбор. Снять отметки в этой группе")
            } else {
                Toggle(group.title, isOn: Binding(get: { all }, set: { on in
                    if on { model.selected.formUnion(selectable) }
                    else { model.selected.subtract(selectable) }
                })).labelsHidden().toggleStyle(.checkbox).disabled(selectable.isEmpty)
                    .help("Выбрать доступные объекты этой группы")
            }
            Button {
                if !expanded.insert(group.id).inserted { expanded.remove(group.id) }
            } label: {
                HStack(spacing: 10) {
                    Glyph(name: group.first.icon, color: cache ? .teal : .orange)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(group.title).fontWeight(.semibold)
                            Image(systemName: expanded.contains(group.id) ? "chevron.down" : "chevron.right")
                                .font(.caption)
                            Text("\(selected) из \(group.items.count)").foregroundStyle(.secondary)
                        }
                        Text(group.first.subtitle).font(.callout).foregroundStyle(.secondary)
                        Text(group.ageRange).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if selectable.count < group.items.count {
                        Label("\(group.items.count - selectable.count)", systemImage: "lock.fill")
                            .foregroundStyle(.orange).help("Часть объектов недоступна для очистки")
                    }
                    Text(cache ? "Низкий риск" : "Вручную").font(.caption.bold())
                        .foregroundStyle(cache ? Color.teal : .orange)
                        .padding(.horizontal, 7).padding(.vertical, 4)
                        .background((cache ? Color.teal : .orange).opacity(0.10), in: Capsule())
                    Text(group.total.size).monospacedDigit().frame(minWidth: 75, alignment: .trailing)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if let folder = group.first.url?.deletingLastPathComponent() { Reveal(url: folder) }
        }.padding(.vertical, 11)
    }
}
