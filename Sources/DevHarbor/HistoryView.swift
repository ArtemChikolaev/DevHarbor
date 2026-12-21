import HarborCore
import SwiftUI

struct HistoryView: View {
    @Bindable var model: Model
    @State private var expanded = Set<UUID>()
    @State private var restoring: ApplicationRestore?

    @State private var files: FileRestore?
    @State private var showReports = false
    @State private var limit = 50

    private func matches(_ text: String) -> Bool {
        model.query.isEmpty || text.localizedCaseInsensitiveContains(model.query)
    }

    var body: some View {
        let operations = model.operations.filter { operation in
            model.age.matches(Activity(operation.date, source: .created)) &&
            (matches(operation.title) || operation.records.contains { matches($0.title) || matches($0.original?.path ?? "") })
        }
        let reports = model.reports.filter { report in
            model.age.matches(Activity(report.date, source: .created)) &&
            (matches(report.title) || report.rows.contains { matches($0.title) || matches($0.id) })
        }
        VStack(spacing: 12) {
            HStack {
                Picker("Раздел", selection: $showReports) {
                    Text("Операции • \(operations.count)").tag(false)
                    Text("Отчёты • \(reports.count)").tag(true)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                Spacer()
                Button("Очистить всю историю…") { model.clearHistory = true }
                    .disabled(model.history.isEmpty && model.reports.isEmpty && model.reportsError == nil)
            }
            HStack {
                TextField("Поиск по названию или пути", text: $model.query).textFieldStyle(.roundedBorder)
                AgePicker(selection: $model.age)
            }
            if let error = model.reportsError {
                Text("Не удалось прочитать отчёты • " + error).foregroundStyle(.orange)
            }
            if showReports {
                if reports.isEmpty { Placeholder(icon: "doc.text", title: "Отчётов нет") }
                else {
                    List(reports) { report in
                        Button { model.report = report } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(report.title).fontWeight(.semibold)
                                    Text(report.summary).foregroundStyle(report.success ? Color.teal : .orange)
                                }
                                Spacer()
                                Text(report.date.formatted()).foregroundStyle(.secondary)
                                Image(systemName: "chevron.right")
                            }.padding(.vertical, 8).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }.listStyle(.plain).panel()
                }
            } else if operations.isEmpty {
                Placeholder(icon: "clock.arrow.circlepath", title: model.history.isEmpty ? "История пуста" : "Нет совпадений",
                            detail: "Для просмотра пропущенных объектов и ошибок откройте отчёты.")
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(operations.prefix(limit)) { operation in
                            VStack(spacing: 0) {
                                header(operation)
                                if expanded.contains(operation.id) {
                                    HStack {
                                        if let report = model.reports.first(where: { $0.id == operation.id }) {
                                            Button("Отчёт") { model.report = report }
                                        }
                                        Spacer()
                                        if let plan = ApplicationRestore(operation), !plan.pending.isEmpty {
                                            let missing = plan.pending.filter { model.restoreStates[$0.id] == .missing }.count
                                            Text(missing == 0 ? "Осталось вернуть: \(plan.pending.count)" : "Нет в Корзине: \(missing)")
                                                .foregroundStyle(.secondary)
                                            Button(plan.records[0].restored ? "Вернуть оставшиеся…" : "Восстановить приложение…") { restoring = plan }
                                                .buttonStyle(.borderedProminent).disabled(missing > 0)
                                        } else if let plan = FileRestore(operation), plan.records.count > 1 {
                                            Button("Выбрать для возврата…") { files = plan }
                                        }
                                    }.padding(.vertical, 8)
                                    ForEach(operation.records) { record in fileRow(record) }
                                }
                            }
                        }
                        if operations.count > limit { Button("Показать ещё") { limit += 50 }.padding() }
                    }.padding(.horizontal, 16)
                }.panel()
            }
        }
        .onAppear {
            if let id = model.focusBatch { expanded.insert(id); model.focusBatch = nil }
        }
        .sheet(item: $files) { plan in FileRestoreView(model: model, plan: plan) }
        .sheet(item: $restoring) { plan in
            VStack(alignment: .leading, spacing: 16) {
                Text(plan.records[0].restored ? "Вернуть оставшиеся компоненты?" : "Восстановить \(plan.bundle.deletingPathExtension().lastPathComponent)?")
                    .font(.title2.bold())
                Text("DevHarbor проверит исходные пути и вернёт объекты без замены существующих файлов. Для защищённых объектов Finder может запросить пароль администратора.")
                    .fixedSize(horizontal: false, vertical: true)
                if plan.pending.contains(where: { $0.isLaunchItem }) {
                    Label("Вместе с приложением вернётся автозапуск службы. Для запуска может потребоваться перезагрузка Mac.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(plan.pending) { record in
                            Text(record.original?.shortPath ?? record.title).textSelection(.enabled)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 180).panel(12)
                HStack {
                    Text("Объектов: \(plan.pending.count)").foregroundStyle(.secondary)
                    Spacer()
                    Button("Отмена") { restoring = nil }.keyboardShortcut(.cancelAction)
                    Button("Восстановить всё") {
                        restoring = nil
                        model.restoreApplication(plan)
                    }.buttonStyle(.borderedProminent)
                }
            }.padding(24).frame(width: 540)
        }
        .alert("Очистить всю историю?", isPresented: $model.clearHistory) {
            Button("Отмена", role: .cancel) {}
            Button("Очистить", role: .destructive) { model.eraseHistory() }
        } message: { Text("Отчёты также будут удалены. Файлы останутся в Корзине. Вернуть их можно будет через Finder.") }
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
            } else if record.isLaunchItem && record.trashed != nil {
                Text("Вместе с приложением").foregroundStyle(.secondary)
                    .help("Восстановление приложения проверяет связь службы с пакетом и возвращает её последней.")
            } else if let file = record.trashed, model.restoreStates[record.id] == .finder {
                Button("В Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                    .help("Восстановите файл через Finder. Могут потребоваться права администратора")
            } else if record.trashed != nil {
                Button("Восстановить") { model.restore(record) }
            }
        }.frame(height: 56).overlay(alignment: .bottom) { Divider() }.padding(.leading, 32)
    }
}

private struct FileRestoreView: View {
    @Bindable var model: Model
    let plan: FileRestore
    @State private var selection = Set<UUID>()
    @Environment(\.dismiss) var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Возврат из Корзины").font(.title2.bold())
            Text("Если хотя бы один путь занят, возврат не начнётся. Существующие файлы сохранятся.")
            List(plan.records) { record in
                Toggle(record.original?.shortPath ?? record.title, isOn: Binding(get: {
                    selection.contains(record.id)
                }, set: { value in
                    if value { selection.insert(record.id) } else { selection.remove(record.id) }
                })).disabled(model.restoreStates[record.id] != .available).padding(.vertical, 5)
            }.listStyle(.plain).panel()
            HStack {
                Button("Выбрать доступные") {
                    selection = Set(plan.records.filter { model.restoreStates[$0.id] == .available }.map(\.id))
                }
                Spacer()
                Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Вернуть • \(selection.count)") {
                    dismiss()
                    model.restoreFiles(plan, selection: selection)
                }.buttonStyle(.borderedProminent).disabled(selection.isEmpty)
            }
        }.padding(24).frame(width: 570, height: 390)
    }
}
