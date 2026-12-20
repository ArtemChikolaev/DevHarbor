import HarborCore
import SwiftUI

struct ApplicationsView: View {
    @Bindable var model: Model

    var body: some View {
        HStack(spacing: 16) {
            VStack(spacing: 12) {
                TextField("Поиск по имени или ID", text: $model.query)
                    .textFieldStyle(.roundedBorder).controlSize(.large)
                        .onChange(of: model.query) {
                            if let current = model.current, !model.filteredApps.contains(current) {
                                model.stop()
                                model.current = nil
                                model.selected = []
                            }
                        }
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(model.filteredApps) { app in
                            Button { model.inspect(app) } label: {
                                HStack(spacing: 8) {
                                    Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path))
                                        .resizable().frame(width: 31, height: 31)
                                    Text(app.name).lineLimit(1)
                                    Spacer(minLength: 0)
                                }.padding(6).contentShape(Rectangle())
                                    .background(model.current == app ? Color.accentColor.opacity(0.14) : .clear,
                                                in: RoundedRectangle(cornerRadius: 9))
                            }.buttonStyle(.plain).help(app.url.path)
                        }
                    }
                }
                Divider()
                Text("Найдено: \(model.filteredApps.count)").foregroundStyle(.secondary)
            }.frame(width: 210).panel(12)
            if let app = model.current {
                VStack(spacing: 16) {
                    HStack {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path))
                            .resizable().frame(width: 48, height: 48)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(app.name).font(.title2.bold()).lineLimit(1)
                            Text([app.version, app.bundleID].filter { !$0.isEmpty }.joined(separator: " • "))
                                .foregroundStyle(.secondary).lineLimit(1).textSelection(.enabled)
                        }
                        Spacer()
                        Reveal(url: app.url)
                    }
                    FindingsView(model: model)
                }
            } else {
                Placeholder(icon: "square.stack.3d.up", title: model.busy ? "Поиск…" : "Выберите приложение",
                            detail: model.problem ?? "Или перетащите приложение из папки «Программы», чтобы найти связанные файлы.")
            }
        }
    }
}

struct FindingsView: View {
    @Bindable var model: Model
    @State private var expanded = Set<JunkKind>()
    private var items: [Candidate] { permanent ? model.visibleResources : model.findings.items }
    private var permanent: Bool { model.page == .docker || model.page == .simulators }

    var body: some View {
        VStack(spacing: 14) {
            if model.page == .junk {
                HStack {
                    Toggle("Включить Загрузки", isOn: $model.includeDownloads)
                        .onChange(of: model.includeDownloads) { model.reload() }
                    Spacer()
                    if let project = model.projectFolder {
                        Text(project.lastPathComponent).lineLimit(1).help(project.path)
                        Button { model.projectFolder = nil; model.reload() } label: {
                            Image(systemName: "xmark.circle.fill")
                        }.buttonStyle(.borderless).help("Исключить проекты")
                    }
                    Button(model.projectFolder == nil ? "Добавить проекты…" : "Сменить папку…") {
                        model.chooseProjects()
                    }
                }
            }
            if let issue = model.problem {
                Placeholder(icon: "exclamationmark.triangle", title: "Список недоступен", detail: issue)
            } else if model.busy {
                Placeholder(icon: model.page.symbol, title: "Собираем данные…")
            } else {
                if !model.findings.notes.isEmpty {
                    DisclosureGroup("Замечания при проверке • \(model.findings.notes.count)") {
                        ScrollView {
                            Text(model.findings.notes.joined(separator: "\n")).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }.frame(maxHeight: 80)
                    }.foregroundStyle(.secondary)
                }
                if permanent && !model.findings.items.isEmpty {
                    HStack {
                        TextField("Поиск по названию, версии или ID", text: $model.query)
                            .textFieldStyle(.roundedBorder).controlSize(.large)
                        if !model.query.isEmpty {
                            Button("Сбросить поиск") { model.query = "" }
                        }
                    }
                }
                if items.isEmpty {
                    Placeholder(icon: "tray", title: "Нет подходящих объектов", detail: "Обновите список для новой проверки.")
                } else {
                    if model.page != .applications {
                        HStack {
                            Text("Найдено: \(items.count)").fontWeight(.medium)
                            if items.total > 0 { Text("•  \(items.total.size)").foregroundStyle(.secondary) }
                            Spacer()
                            if model.page == .junk {
                                Button("Выбрать временные и логи") {
                                    model.selected = Set(items.filter { $0.risk == .disposable }.map(\.id))
                                }.help("Только старые временные файлы, журналы и отчёты о сбоях")
                            }
                            if model.page == .caches {
                                Button("Выбрать только кэши") {
                                    model.selected = Set(items.filter { $0.risk == .cache }.map(\.id))
                                }
                            }
                            Button("Снять выбор") { model.selected = [] }.disabled(model.selected.isEmpty)
                        }
                    }
                    let visible = items
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            if model.page == .junk {
                                ForEach(JunkKind.allCases, id: \.self) { group in
                                    let members = visible.filter { $0.junk == group }
                                    if !members.isEmpty { category(group, members) }
                                }
                            } else {
                                ForEach(visible) { item in
                                    row(item)
                                    if item.id != visible.last?.id { Divider() }
                                }
                            }
                        }.padding(.horizontal, 14)
                    }.panel().id(model.current?.id)
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Выбрано: \(model.selected.count)").font(.headline)

                            Text(permanent ? "Без возможности восстановления" : "С возможностью возврата из Корзины")
                                .font(.caption).foregroundStyle(permanent ? Color.orange : .secondary)
                        }
                        Spacer()
                        if model.chosen.total > 0 { Text(model.chosen.total.size).font(.headline) }
                        Button { model.confirmation = true } label: {
                            Label(model.actionTitle, systemImage: "trash")
                        }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                        .disabled(model.chosen.isEmpty)
                    }
                }
            }
        }
    }

    @ViewBuilder private func category(_ group: JunkKind, _ members: [Candidate]) -> some View {
        let ids = Set(members.map(\.id))
        let count = model.selected.intersection(ids).count
        HStack {
            Button {
                if !expanded.insert(group).inserted { expanded.remove(group) }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: expanded.contains(group) ? "chevron.down" : "chevron.right")
                        .frame(width: 14).foregroundStyle(.secondary)
                    Glyph(name: members[0].icon, color: members[0].risk == .disposable ? .teal : .orange)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(group.rawValue).fontWeight(.semibold)
                        Text("Старше \(group.days) дн. • выбрано \(count) из \(members.count)")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(members.total.size).monospacedDigit()
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            Button(count == members.count ? "Снять выбор" : "Выбрать все") {
                if count == members.count { model.selected.subtract(ids) }
                else { model.selected.formUnion(ids) }
            }.frame(width: 108)
        }.frame(height: 64)
        if expanded.contains(group) {
            ForEach(members) { item in
                Divider()
                row(item).padding(.leading, 14)
            }
        }
        Divider()
    }

    private func row(_ item: Candidate) -> some View {
        let color: Color = switch item.risk {
        case .cache, .disposable: .teal
        case .data: .indigo
        case .possible, .review: .orange
        case .permanent: .orange
        }
        return HStack(spacing: 9) {
            Toggle(item.title, isOn: Binding(get: { model.selected.contains(item.id) },
                                             set: { _ in model.toggle(item.id) }))
                .labelsHidden().toggleStyle(.checkbox)
            Button { model.toggle(item.id) } label: {
                HStack(spacing: 10) {
                    Glyph(name: item.icon, color: color)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.title).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                        Text(item.subtitle).font(.callout).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 2)
                    Text(item.risk.rawValue).font(.caption.bold()).foregroundStyle(color)
                        .padding(.horizontal, 7).padding(.vertical, 4)
                        .background(color.opacity(0.10), in: Capsule())
                    if let bytes = item.bytes { Text(bytes.size).monospacedDigit().frame(minWidth: 75, alignment: .trailing) }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help(item.url?.shortPath ?? item.id)
            if let url = item.url { Reveal(url: url) }
        }.frame(height: 64)
    }
}

struct Review: View {
    @Bindable var model: Model
    @Environment(\.dismiss) var dismiss
    var permanent: Bool { model.chosen.first?.risk == .permanent }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(permanent ? "Удалить безвозвратно?" : "Переместить в Корзину?")
                .font(.title.bold())
            Text(permanent
                 ? "Штатная команда удалит выбранные ресурсы вместе с их данными. Отменить это действие нельзя."
                 : "Проверьте пути. Данные могут содержать документы, настройки и архивы. Место освободится после очистки Корзины.")
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(model.chosen) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.title).fontWeight(.semibold)
                            if item.risk == .permanent { Text(item.subtitle).font(.callout) }
                            Text(item.url?.shortPath ?? item.id).foregroundStyle(.secondary).textSelection(.enabled)
                            if item.risk == .possible { Text("Совпадение только по имени").foregroundStyle(.orange) }
                        }
                        Divider()
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
            }.frame(height: 205).panel()
            HStack {
                Text("Выбрано: \(model.chosen.count)").foregroundStyle(.secondary)
                Spacer()
                Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(permanent ? "Удалить навсегда" : "В Корзину", role: .destructive) {
                    dismiss()
                    model.perform()
                }.buttonStyle(.borderedProminent).tint(.red)
            }.controlSize(.large)
        }.padding(26).frame(width: 570)
    }
}

struct HistoryView: View {
    @Bindable var model: Model

    var body: some View {
        if model.history.isEmpty {
            Placeholder(icon: "clock.arrow.circlepath", title: "История пуста",
                        detail: "Здесь появятся выполненные операции и кнопки восстановления.")
        } else {
            VStack {
                HStack {
                    Text("Операций: \(model.history.count)").foregroundStyle(.secondary)
                    Spacer()
                    Button("Очистить историю…") { model.clearHistory = true }
                }.padding(.bottom, 6)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(model.history) { record in
                            HStack {
                                Glyph(name: record.restored ? "checkmark" : "trash", color: record.restored ? .teal : .blue)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(record.title).fontWeight(.medium).lineLimit(1)
                                    Text(record.original?.shortPath ?? "Безвозвратное удаление")
                                        .lineLimit(1).truncationMode(.middle)
                                        .foregroundStyle(.secondary).help(record.original?.path ?? "")
                                }
                                Spacer()
                                Text(record.date.formatted(date: .numeric, time: .shortened)).foregroundStyle(.secondary)
                                if record.restored { Text("Восстановлено").foregroundStyle(.teal) }
                                else if record.trashed != nil {
                                    Button("Восстановить") { model.restore(record) }
                                }
                            }.frame(height: 65)
                            Divider()
                        }
                    }.padding(.horizontal, 16)
                }.panel()
            }
            .alert("Очистить историю?", isPresented: $model.clearHistory) {
                Button("Отмена", role: .cancel) {}
                Button("Очистить", role: .destructive) { model.history = []; model.saveHistory() }
            } message: { Text("Файлы останутся в Корзине. Вернуть их можно будет через Finder.") }
        }
    }
}
