import HarborCore
import SwiftUI

struct HistoryView: View {
    @Bindable var model: Model
    @State private var expanded = Set<UUID>()

    var body: some View {
        if model.history.isEmpty {
            Placeholder(icon: "clock.arrow.circlepath", title: "История пуста",
                        detail: "Здесь появятся выполненные операции и кнопки восстановления.")
        } else {
            let operations = HistoryOperation.group(model.history).filter {
                model.age.matches(Activity($0.date, source: .created))
            }
            VStack {
                HStack {
                    Text("По дате операции")
                    AgePicker(selection: $model.age)
                    Text("Операций: \(operations.count)").foregroundStyle(.secondary)
                    Spacer()
                    Button("Очистить всю историю…") { model.clearHistory = true }
                }.padding(.bottom, 6)
                if operations.isEmpty {
                    Placeholder(icon: "calendar", title: "За этот период операций нет", detail: "Измените срок в фильтре.")
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(operations) { operation in
                                header(operation)
                                if expanded.contains(operation.id) {
                                    ForEach(operation.records) { record in
                                        fileRow(record)
                                    }
                                }
                            }
                        }.padding(.horizontal, 16)
                    }.panel()
                }
            }
            .alert("Очистить всю историю?", isPresented: $model.clearHistory) {
                Button("Отмена", role: .cancel) {}
                Button("Очистить", role: .destructive) { model.eraseHistory() }
            } message: { Text("Файлы останутся в Корзине. Вернуть их можно будет через Finder.") }
        }
    }

    private func header(_ operation: HistoryOperation) -> some View {
        let restored = operation.records.filter(\.restored).count
        let irreversible = operation.records.first?.trashed == nil
        let open = expanded.contains(operation.id)
        return Button {
            if !expanded.insert(operation.id).inserted { expanded.remove(operation.id) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: open ? "chevron.down" : "chevron.right").frame(width: 12).foregroundStyle(.secondary)
                Glyph(name: restored == operation.records.count ? "checkmark" : "trash",
                      color: irreversible ? .orange : (restored > 0 ? .teal : .blue))
                VStack(alignment: .leading, spacing: 4) {
                    Text(operation.title).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                    HStack(spacing: 8) {
                        Text("Объектов: \(operation.records.count)")
                        if restored > 0 { Text("Возвращено: \(restored)").foregroundStyle(.teal) }
                        if irreversible { Text("Без возврата").foregroundStyle(.orange) }
                        if operation.estimated && operation.records.count > 1 {
                            Text("• По времени").help("В старой истории границы операций определены приблизительно.")
                        }
                    }.font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if operation.bytes > 0 { Text(operation.bytes.size).monospacedDigit() }
                Text(operation.date.formatted(date: .numeric, time: .shortened)).foregroundStyle(.secondary)
            }.frame(height: 68).contentShape(Rectangle())
        }.buttonStyle(.plain).overlay(alignment: .bottom) { Divider() }
    }

    private func fileRow(_ record: Receipt) -> some View {
        HStack(spacing: 12) {
            Image(systemName: record.restored ? "checkmark.circle" : "doc").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text(record.original?.lastPathComponent ?? record.title).lineLimit(1).truncationMode(.middle)
                Text(record.original?.deletingLastPathComponent().shortPath ?? "Безвозвратное удаление")
                    .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
            }.help(record.original?.path ?? record.title)
            Spacer()
            if let bytes = record.bytes { Text(bytes.size).monospacedDigit().foregroundStyle(.secondary) }
            if record.restored { Text("Восстановлено").foregroundStyle(.teal) }
            else if model.restoreStates[record.id] == .missing {
                Text("Нет в Корзине").foregroundStyle(.secondary)
            } else if let file = record.trashed, model.restoreStates[record.id] == .finder {
                Button("В Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                    .help("Восстановите файл через Finder. Могут потребоваться права администратора")
            } else if record.trashed != nil {
                Button("Восстановить") { model.restore(record) }
            }
        }.frame(height: 56).overlay(alignment: .bottom) { Divider() }.padding(.leading, 32)
    }
}
