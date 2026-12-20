import HarborCore
import SwiftUI

struct ApplicationsView: View {
    @Bindable var model: Model

    var body: some View {
        HStack(spacing: 16) {
            VStack(spacing: 12) {
                TextField("Поиск по имени или ID", text: $model.query)
                    .textFieldStyle(.roundedBorder).controlSize(.large)
                AgePicker(selection: $model.age)
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(model.filteredApps) { app in
                            Button { model.inspect(app) } label: {
                                HStack(spacing: 8) {
                                    Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path))
                                        .resizable().frame(width: 31, height: 31)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(app.name).lineLimit(1)
                                        Text(app.activity.activityLabel).font(.caption).foregroundStyle(.secondary)
                                            .help(app.activity.activityDetail)
                                    }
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
    @State private var cacheGroups = Set<String>()
    private var permanent: Bool { model.page == .docker || model.page == .simulators }

    var body: some View {
        let items = model.visibleResources
        let picked = items.filter { $0.blockedReason == nil && model.selected.contains($0.id) }
        let total = picked.total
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
                if model.page != .applications && !model.findings.items.isEmpty {
                    HStack {
                        TextField("Поиск по названию, пути или ID", text: $model.query)
                            .textFieldStyle(.roundedBorder).controlSize(.large)
                        if model.page == .simulators {
                            Toggle("Без рантайма", isOn: $model.missingOnly)
                        }
                        AgePicker(selection: $model.age)
                        if !model.query.isEmpty {
                            Button { model.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                                .buttonStyle(.borderless).help("Сбросить поиск")
                        }
                    }
                }
                if items.isEmpty {
                    Placeholder(icon: "tray", title: "Нет подходящих объектов", detail: model.findings.items.isEmpty ? "Обновите список для новой проверки." : "Измените фильтры или запрос.")
                } else {
                    if model.page == .applications, let app = model.current, items.count > 1 {
                        HStack {
                            Button("Только приложение") { model.selected = [app.id] }
                            Button("С данными по ID") { model.selectVisible { $0.risk == .data || $0.risk == .cache } }
                                .help("Включая документы и настройки. Совпадения по имени и автозапуск выбираются вручную.")
                            Spacer()
                        }
                    } else if model.page != .applications {
                        HStack {
                            Text("Найдено: \(items.count)").fontWeight(.medium)
                            if items.total > 0 { Text("•  \(items.total.size)").foregroundStyle(.secondary) }
                            Spacer()
                            if model.page == .junk {
                                Button("Выбрать временные и логи") {
                                    model.selectVisible { $0.risk == .disposable }
                                }.help("Только старые временные файлы, журналы и отчёты о сбоях")
                            }
                            if model.page == .caches {
                                Button("Кэши от 30 дней") {
                                    model.selectVisible { $0.risk == .cache && ($0.activity?.days(at: Date()) ?? 0) >= 30 }
                                }.help("Только видимые кэши без открытых файлов и изменений за последние 30 дней")
                                Button("Все кэши") { model.selectVisible { $0.risk == .cache } }
                                    .help("Все доступные кэши из этого списка, включая недавние")
                            }
                            if model.page == .simulators {
                                Button("Выбрать устаревшие") { model.selectVisible { $0.isStaleDevice() } }
                                    .disabled(!items.contains { $0.isStaleDevice() })
                                    .help("Только при известной дате запуска. Без рантайма от 30 дней, остальные свыше 90 дней.")
                            }
                            if model.page == .docker && (model.age == .month || model.age == .old) {
                                Button("Выбрать видимые") { model.selectVisible { _ in true } }
                                    .help("Все видимые образы. Дата создания не отражает последнее использование.")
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
                            } else if model.page == .caches {
                                ForEach(CacheSection.sections(visible)) { group in
                                    if group.first.cacheGroup != nil {
                                        CacheHeader(model: model, group: group, expanded: $cacheGroups)
                                        if cacheGroups.contains(group.id) {
                                            ForEach(group.items) { item in
                                                Divider()
                                                row(item).padding(.leading, 24)
                                            }
                                        }
                                    } else {
                                        row(group.first)
                                    }
                                    Divider()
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
                        if total > 0 { Text(total.size).font(.headline) }
                        Button { model.confirmation = true } label: {
                            Label(model.actionTitle, systemImage: "trash")
                        }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                        .disabled(picked.isEmpty)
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
            if group == .projects || group == .downloads {
                Text("Вручную").foregroundStyle(.orange).frame(width: 108)
            } else {
                Button(count == members.count ? "Снять выбор" : "Выбрать все") {
                    if count == members.count { model.selected.subtract(ids) }
                    else { model.selected.formUnion(ids) }
                }.frame(width: 108)
            }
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
        case .data: model.page == .caches ? .orange : .indigo
        case .possible, .review, .service: .orange
        case .permanent: .orange
        }
        let disabled = item.blockedReason != nil ||
            (item.risk == .service && model.current.map { !model.selected.contains($0.id) } == true)
        let badge = item.blockedReason ?? (model.page == .caches
            ? (item.risk == .cache ? "Низкий риск" : "Вручную") : item.risk.rawValue)
        return HStack(spacing: 9) {
            Toggle(item.title, isOn: Binding(get: { model.selected.contains(item.id) },
                                             set: { _ in model.toggle(item.id) }))
                .labelsHidden().toggleStyle(.checkbox).disabled(disabled)
            Button { model.toggle(item.id) } label: {
                HStack(spacing: 10) {
                    Glyph(name: item.icon, color: color)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.title).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                        if item.cacheGroup == nil {
                            Text(item.subtitle).font(.callout).lineLimit(model.page == .caches || model.page == .applications ? 2 : 1)
                                .truncationMode(.middle).foregroundStyle(.secondary)
                        }
                        if model.page != .applications {
                            Text(item.activity.activityLabel).font(.caption)
                                .foregroundStyle(AgeFilter.old.matches(item.activity) ? Color.orange : .secondary)
                        }
                    }
                    Spacer(minLength: 2)
                    Text(badge).font(.caption.bold()).foregroundStyle(item.blockedReason == nil ? color : .orange)
                        .padding(.horizontal, 7).padding(.vertical, 4)
                        .background(color.opacity(0.10), in: Capsule())
                    if let bytes = item.bytes { Text(bytes.size).monospacedDigit().frame(minWidth: 75, alignment: .trailing) }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(disabled)
                .help([item.activity.activityDetail, item.subtitle, item.url?.shortPath ?? item.id].joined(separator: "\n"))
            if let url = item.url { Reveal(url: url) }
        }.padding(.vertical, model.page == .applications ? 14 : 11)
    }
}

struct Review: View {
    @Bindable var model: Model
    @Environment(\.dismiss) var dismiss

    var body: some View {
        let picked = model.chosen
        let permanent = picked.first?.risk == .permanent
        VStack(alignment: .leading, spacing: 18) {
            Text(permanent ? "Удалить безвозвратно?" : "Переместить в Корзину?")
                .font(.title.bold())
            Text(permanent
                 ? "Штатная команда удалит выбранные ресурсы вместе с их данными. Отменить это действие нельзя."
                 : "Проверьте пути. Данные могут содержать документы, настройки и архивы. Место освободится после очистки Корзины.")
                .fixedSize(horizontal: false, vertical: true)
            if let app = model.current, model.selected.contains(app.id) {
                Text("macOS может запросить подтверждение администратора. Если пакет останется на месте, связанные файлы будут сохранены.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if model.findings.items.contains(where: { $0.risk == .service }) {
                    Text("Обнаружена служба. Неотмеченные файлы автозапуска останутся. Запущенную службу может потребоваться остановить через деинсталлятор разработчика или перезагрузить Mac.")
                        .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(picked) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.title).fontWeight(.semibold)
                            if item.junk == nil { Text(item.subtitle).font(.callout) }
                            Text(item.activity.activityDetail).font(.caption).foregroundStyle(.secondary)
                            Text(item.url?.shortPath ?? item.id).foregroundStyle(.secondary).textSelection(.enabled)
                            if item.risk == .possible { Text("Совпадение только по имени").foregroundStyle(.orange) }
                        }
                        Divider()
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
            }.frame(height: 205).panel()
            HStack {
                Text("Выбрано: \(picked.count)").foregroundStyle(.secondary)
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
            let records = model.history.filter { model.age.matches(Activity($0.date, source: .created)) }
            VStack {
                HStack {
                    Text("По дате операции")
                    AgePicker(selection: $model.age)
                    Text("• \(records.count)").foregroundStyle(.secondary)
                    Spacer()
                    Button("Очистить всю историю…") { model.clearHistory = true }
                }.padding(.bottom, 6)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(records) { record in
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
                                else if let file = record.trashed, record.requiresFinder {
                                    Button("В Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                                        .help("Восстановите файл через Finder. Могут потребоваться права администратора")
                                } else if record.trashed != nil {
                                    Button("Восстановить") { model.restore(record) }
                                }
                            }.frame(height: 65)
                            Divider()
                        }
                    }.padding(.horizontal, 16)
                }.panel()
            }
            .alert("Очистить всю историю?", isPresented: $model.clearHistory) {
                Button("Отмена", role: .cancel) {}
                Button("Очистить", role: .destructive) { model.eraseHistory() }
            } message: { Text("Файлы останутся в Корзине. Вернуть их можно будет через Finder.") }
        }
    }
}
