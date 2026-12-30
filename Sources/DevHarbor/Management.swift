import HarborCore
import SwiftUI

struct ApplicationsView: View {
    @Bindable var model: Model

    var body: some View {
        let apps = model.filteredApps
        let filtering = !model.query.isEmpty || model.age != .all
        HStack(spacing: 16) {
            VStack(spacing: 12) {
                HStack(spacing: 4) {
                    TextField("Поиск по имени или ID", text: $model.query)
                        .textFieldStyle(.roundedBorder).controlSize(.large)
                    if !model.query.isEmpty {
                        Button { model.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.borderless).accessibilityLabel("Очистить поиск")
                    }
                }
                AgePicker(selection: $model.age)
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(apps) { app in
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
                Text("Найдено: \(apps.count)").foregroundStyle(.secondary)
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
                        Button { model.changeRule(.app(app, components: model.findings.items)) } label: {
                            Image(systemName: "shield")
                        }.buttonStyle(.borderless).accessibilityLabel("Исключить приложение и данные")
                            .help("Исключить приложение и найденные данные").disabled(model.busy || model.findings.items.isEmpty)
                        Reveal(url: app.url)
                    }
                    FindingsView(model: model)
                }
            } else if apps.isEmpty && !model.busy && model.problem == nil {
                VStack {
                    Spacer()
                    Placeholder(icon: filtering ? "magnifyingglass" : "square.stack.3d.up",
                                title: filtering ? "Нет совпадений" : "Сторонних приложений не найдено",
                                detail: filtering ? "Проверьте название, идентификатор и давность." :
                                    "Проверены папки /Applications и ~/Applications.")
                        .fixedSize(horizontal: false, vertical: true)
                    if filtering {
                        Button("Сбросить фильтры") { model.query = ""; model.age = .all }
                    }
                    Spacer()
                }.frame(maxWidth: .infinity)
            } else {
                Placeholder(icon: "square.stack.3d.up", title: model.busy ? "Поиск…" : "Выберите приложение",
                            detail: model.problem ?? "Или перетащите приложение из папки «Программы», чтобы найти связанные файлы.")
            }
        }
    }
}

struct FindingsView: View {
    @Bindable var model: Model
    @State private var preview: Candidate?
    @State private var preparation: UninstallRequest?
    @State private var expanded = Set<JunkKind>()
    @State private var cacheGroups = Set<String>()
    @State private var foldedTools: Set<String> = ["VS Code · индексы C++"]
    private var permanent: Bool { [Page.docker, .simulators, .android].contains(model.page) }

    var body: some View {
        let items = model.visibleResources
        let picked = items.filter { $0.blockedReason == nil && model.selected.contains($0.id) }
        let total = picked.total
        VStack(spacing: 14) {
            if model.page == .projects || model.page == .junk {
                ProjectControls(model: model)
            }
            if model.page == .simulators, let runtime = model.selectedRuntime {
                HStack {
                    Text("Среда • " + (runtime.components(separatedBy: ".").last ?? runtime))
                    Spacer()
                    if model.missingOnly && !model.busy {
                        Button("Выбрать без среды") { model.selectVisible { $0.missingRuntime } }
                            .disabled(!items.contains { $0.missingRuntime && $0.blockedReason == nil })
                    }
                    Button("Все среды") { model.resetFilters() }
                }
            }
            if model.scopeChanged {
                Placeholder(icon: "arrow.clockwise", title: "Область поиска изменилась",
                            detail: "Нажмите «Обновить», чтобы применить новые параметры.")
            } else if let issue = model.problem {
                Placeholder(icon: "exclamationmark.triangle", title: "Список недоступен", detail: issue)
            } else if model.busy {
                if model.page == .junk {
                    ProgressView("\(model.scanStep + 1) из \(model.scanCount) • \(model.scanLabel)",
                                 value: Double(model.scanStep), total: Double(model.scanCount))
                        .frame(maxWidth: 350, maxHeight: .infinity)
                } else {
                    Placeholder(icon: model.page.symbol, title: model.waitingForExit ?
                                "Ждём завершения процессов и записи настроек…" : "Собираем данные…")
                }
            } else {
                if !model.findings.notes.isEmpty {
                    DisclosureGroup("Замечания при проверке • \(model.findings.notes.count)") {
                        ScrollView {
                            Text(model.findings.notes.joined(separator: "\n")).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }.frame(maxHeight: 80)
                    }.foregroundStyle(.secondary)
                }
                if model.page != .applications && (!model.findings.items.isEmpty || !model.query.isEmpty) {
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
                if model.page == .junk, model.activeProfile == nil, model.smartFilter == .all, let bytes = model.findings.dockerDiskBytes, model.query.isEmpty,
                   !model.hideRecent, model.age == .all {
                    HStack {
                        Image(systemName: "shippingbox")
                        Text("Диск Docker • \(bytes.size)").fontWeight(.medium)
                        Text("Содержит тома и образы. В сумму не входит.").foregroundStyle(.secondary)
                        Spacer()
                        Button("К образам Docker") { model.navigate(.docker) }.buttonStyle(.link)
                    }.font(.callout)
                }
                if model.page == .android && !model.findings.items.isEmpty {
                    Picker("Компоненты Android", selection: $model.androidPane) {
                        ForEach(AndroidPane.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented).labelsHidden()
                }
                if model.page == .docker {
                    HStack {
                        Label("Кэш сборок • " + (model.findings.buildCacheSize ?? "нет данных"), systemImage: "hammer")
                        Spacer()
                        Text("Общие слои могут остаться на диске").foregroundStyle(.secondary)
                    }.font(.callout)
                    if items.contains(where: { $0.dockerInfo?.tags ?? 0 > 1 }) {
                        Text("Образы с несколькими тегами защищены. Сначала проверьте теги в Docker.")
                            .foregroundStyle(.secondary).font(.callout)
                    }
                }
                if items.isEmpty {
                    let filtered = model.hasFilters && !model.findings.items.isEmpty
                    VStack(spacing: 0) {
                        Placeholder(icon: filtered ? "magnifyingglass" : "tray",
                                    title: filtered ? "Нет совпадений" : "Нет подходящих объектов", detail: emptyDetail)
                            .fixedSize(horizontal: false, vertical: true)
                        if filtered { Button("Сбросить фильтры") { model.resetFilters() } }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    if model.page == .android {
                        AndroidSummary(items: items)
                    }
                    if let app = model.current {
                        applicationControls(app, items)
                    } else if model.page != .applications {
                        HStack {
                            Text("Найдено: \(items.count)").fontWeight(.medium)
                            if items.total > 0 { Text("•  \(items.total.size)").foregroundStyle(.secondary) }
                            if model.page == .junk || model.page.isTool && items.contains(where: { $0.blockedReason != nil }) {
                                Text("В Корзину \(items.filter { $0.url != nil && $0.blockedReason == nil }.total.size)")
                                    .foregroundStyle(.secondary)
                                    .help("Закройте приложения и обновите список, чтобы проверить занятые файлы.")
                            }
                            Spacer()
                            if model.page == .junk || model.page.isTool {
                                safeToggle(items)
                            }
                            if model.page.isCache && (model.page != .xcode || model.xcodePane == .caches) {
                                Button("Кэши от 30 дней") {
                                    model.selectVisible { $0.risk == .cache && ($0.activity?.days(at: Date()) ?? 0) >= 30 }
                                }.help("Только видимые кэши без открытых файлов и изменений за последние 30 дней")
                                Button("Все кэши") { model.selectVisible { $0.risk == .cache } }
                                    .help("Все доступные кэши из этого списка, включая недавние")
                            }
                            if model.page == .simulators || (model.page == .android && items.contains(where: { $0.id.hasPrefix("avd:") })) {
                                Button(model.page == .android ? "AVD от 91 дня" : "Выбрать устаревшие") { model.selectVisible { $0.isStaleDevice() } }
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
                    let rows = FindingRow.rows(for: items, page: model.page, expanded: expanded,
                                               cacheGroups: cacheGroups, foldedTools: foldedTools)
                    Group {
                        if permanent || model.page == .xcode {
                            ScrollView {
                                LazyVStack(spacing: 0) {
                                    ForEach(rows) { entry in
                                        finding(entry)
                                        Divider()
                                    }
                                }.padding(.horizontal, 14)
                            }
                        } else {
                            List(rows) { entry in
                                VStack(spacing: 0) { finding(entry) }
                                    .listRowInsets(EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 14))
                            }.listStyle(.plain).scrollContentBackground(.hidden)
                        }
                    }
                    .onChange(of: model.page == .leftovers ? Set(items.compactMap(\.leftoverID)) : [], initial: true) { _, owners in
                        if owners.count == 1, case .smart(let title, _) = rows.first {
                            cacheGroups.insert(title)
                        }
                    }
                    .id(model.query)
                    .panel().id(model.current?.id ?? model.page.id)
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Выбрано: \(picked.count)").font(.headline)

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
        .sheet(item: $preview) { item in
            if item.url != nil { ComponentPreview(item: item) }
            else { ResourceDetails(model: model, item: item) }
        }
        .alert(preparation?.title ?? "", isPresented: Binding(get: { preparation != nil },
            set: { if !$0 { preparation = nil } }), presenting: preparation) { request in
            Button("Отмена", role: .cancel) {}
            Button(request.quitApp ? "Завершить" : "Остановить", role: .destructive) {
                model.prepareRemoval(request)
            }
        } message: { request in Text(request.detail) }
    }

    @ViewBuilder private func applicationControls(_ app: Application, _ items: [Candidate]) -> some View {
        let protected = model.rulesError != nil || items.first?.blockedReason == "Исключено"
        let busy = items.filter { $0.openComponentName != nil && $0.blockedReason == "Используется" }
        let helpers = UninstallHelper.available(in: items, app: app, exclusions: model.policy)
        if model.currentRunning {
            HStack {
                Label("Приложение запущено", systemImage: "lock.fill").foregroundStyle(.orange)
                Spacer()
                Button("Завершить приложение…") {
                    preparation = UninstallRequest(app: app, quitApp: true, helpers: helpers)
                }.disabled(protected)
            }
        } else if !busy.isEmpty {
            HStack {
                Text("Занято • \(busy.total.size)").foregroundStyle(.orange)
                Spacer()
                if let first = helpers.first {
                    Button(helpers.count == 1 ? "Остановить \(first.executable.lastPathComponent)…" : "Остановить все (\(helpers.count))…") {
                        preparation = UninstallRequest(app: app, quitApp: false, helpers: helpers)
                    }.disabled(protected).lineLimit(1).truncationMode(.middle)
                } else {
                    Text("Закройте программу, использующую файлы.").font(.callout).foregroundStyle(.secondary)
                }
                Button("Проверить снова") { model.inspect(app) }
                    .help("Заново проверить данные приложения и сбросить выбор компонентов")
            }
        }
        if items.count > 1 && !model.currentRunning {
            let available = model.selectableComponents.count
            HStack {
                Button("Только приложение") { model.selectBundle(app) }
                    .disabled(available == 0)
                Button("С настройками и кэшем") { model.selectVisible(where: \.includeWithApp) }
                    .disabled(available == 0)
                    .help("Добавить настройки, журналы и распознанные кэши без данных профиля. Проверьте совпадения по имени.")
                if model.canSelectAllComponents {
                    Button("Выбрать всё") { model.selectAllComponents() }
                        .help("Все найденные компоненты, включая личные данные и автозапуск.")
                } else if available > 1 {
                    Button("Выбрать доступные (\(available) из \(items.count))") {
                        model.selectAllComponents(availableOnly: true)
                    }.help("Включает доступные личные данные и автозапуск. Заблокированные компоненты останутся на диске.")
                } else {
                    Text("Доступно \(available) из \(items.count)").foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }.controlSize(.small)
        }
    }

    private var emptyDetail: String {
        if model.page == .projects && model.projectFolders.isEmpty { return "Добавьте одну или несколько папок с проектами." }
        if model.page == .junk && model.query.hasPrefix("/") { return "В этом пути нет распознанных объектов. Проверьте папки проектов и параметры поиска." }
        if !model.query.isEmpty || model.age != .all { return "Измените фильтры или запрос." }
        if model.missingOnly { return "Симуляторов без среды выполнения не найдено." }
        if model.page == .simulators && model.selectedRuntime != nil { return "Для выбранной среды нет симуляторов." }
        if model.page == .xcode {
            switch model.xcodePane {
            case .archives: return "В Xcode → Archives не найдены архивы приложений с доступным Info.plist."
            case .support: return "Не найдены папки DeviceSupport с распознанной версией ОС."
            default: return "Нет доступных сборок и кэшей Xcode."
            }
        }
        if model.page == .android && model.androidPane == .unused {
            return "Нет доступных образов без привязки. Проверьте раздел «Образы» и замечания."
        }
        return "Обновите список или измените фильтры."
    }

    @ViewBuilder private func finding(_ entry: FindingRow) -> some View {
        switch entry {
        case .smart(let title, let members):
            SmartHeader(title: title, items: members, expanded: $cacheGroups, selected: model.selected)
        case .junk(let kind, let members):
            category(kind, members)
                .contextMenu { Button("Исключить категорию") { model.changeRule(.category(kind.rawValue)) } }
        case .tool(let group):
            toolHeader(group)
                .contextMenu { Button("Исключить группу") { model.changeRule(.category(group.id)) } }
        case .cache(let group):
            CacheHeader(model: model, group: group, expanded: $cacheGroups)
                .contextMenu { Button("Исключить группу") { model.changeRule(.category(group.id)) } }
        case .item(let item, let nested):
            Group {
                if model.page == .junk && item.url == nil { ManagedLink(model: model, item: item) }
                else { row(item) }
            }.padding(.leading, nested ? 20 : 0)
                .contextMenu {
                    Button("Всегда исключать") { model.changeRule(.item(item)) }
                    if item.junk == .projects, let root = item.url?.deletingLastPathComponent() {
                        Button("Исключить проект «\(root.lastPathComponent)»") {
                            model.changeRule(.file(root))
                        }
                    }
                }
        }
    }

    private func safeToggle(_ items: [Candidate], group: JunkKind? = nil, tool: String? = nil) -> some View {
        let eligible = items.filter { model.page.isTool ? $0.risk == .cache && $0.blockedReason == nil : $0.safeForJunkSelection }
        let count = eligible.filter { model.selected.contains($0.id) }.count
        let title = (tool ?? group?.rawValue).map { "Выбрать с низким риском • " + $0 } ?? "Выбрать с низким риском"
        // Two aggregate bindings give macOS a native mixed checkbox without a write per file.
        let flags = [count > 0, count > 0 && count == eligible.count].map { flag in
            Binding(get: { flag }, set: {
                if model.page.isTool { model.setSafeTools($0, group: tool) }
                else { model.setSafeJunk($0, group: group) }
            })
        }
        let toggle = Toggle(sources: flags, isOn: \.self) { Text(title) }
            .toggleStyle(.checkbox)
            .disabled(eligible.isEmpty)
            .help(eligible.isEmpty ? "Нет доступных объектов с низким риском" :
                  "Низкий риск • \(eligible.count) • \(eligible.total.size). Ручной выбор остальных файлов сохранится.")
        return Group {
            if group == nil && tool == nil { toggle }
            else { toggle.labelsHidden() }
        }
    }

    private func toolHeader(_ group: CacheSection) -> some View {
        let folded = foldedTools.contains(group.id)
        return HStack(spacing: 10) {
            if model.page.isTool { safeToggle(group.items, tool: group.id) }
            Button {
                if !foldedTools.insert(group.id).inserted { foldedTools.remove(group.id) }
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: folded ? "chevron.right" : "chevron.down").frame(width: 14)
                    Text(group.title).font(.headline)
                    Text("\(model.selected.intersection(group.available).count) из \(group.items.count)")
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Text(group.total.size).fontWeight(.semibold).monospacedDigit()
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
        }.padding(.vertical, 12)
    }

    @ViewBuilder private func category(_ group: JunkKind, _ members: [Candidate]) -> some View {
        let available = members.filter { $0.blockedReason == nil }
        let ids = Set(available.map(\.id))
        let count = model.selected.intersection(ids).count
        let safe = available.filter(\.safeForJunkSelection)
        HStack {
            safeToggle(members, group: group)
            Button {
                if !expanded.insert(group).inserted { expanded.remove(group) }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: expanded.contains(group) ? "chevron.down" : "chevron.right")
                        .frame(width: 14).foregroundStyle(.secondary)
                    Glyph(name: members[0].icon, color: group.days == 0 ? .blue : .teal)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(group.rawValue).fontWeight(.semibold)
                        Text(group.detail).font(.callout).foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            Text("Выбрано \(count) из \(ids.count)")
                            if ids.count < members.count {
                                Label("Недоступно: \(members.count - ids.count)", systemImage: "lock.fill").foregroundStyle(.orange)
                            }
                        }.font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 3) {
                        Text(members.total.size).monospacedDigit()
                        if ids.count < members.count {
                            Text("Доступно \(available.total.size)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if available.isEmpty {
                Text("Недоступно").foregroundStyle(.secondary).frame(width: 116)
            } else if safe.isEmpty {
                Text("Вручную").foregroundStyle(.orange).frame(width: 116)
            } else {
                VStack(spacing: 3) {
                    Text("Низкий риск").foregroundStyle(.teal)
                    Text(safe.total.size).font(.caption).foregroundStyle(.secondary)
                }.frame(width: 116)
            }
        }.frame(minHeight: 76)
        if group == .caches && expanded.contains(group) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    let busy = members.filter { $0.blockedReason == "Используется" }.total
                    if busy > 0 {
                        Text("Занято \(busy.size) • закройте приложения и нажмите «Обновить».")
                    }
                    Text("Кнопка справа включает и кэши с пометкой «Вручную».").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Все доступные кэши") { model.selectAvailableCaches() }
                    .buttonStyle(.bordered)
                    .disabled(ids.isEmpty || ids.isSubset(of: model.selected))
            }.font(.callout).padding(.bottom, 10)
        }
    }

    private func row(_ item: Candidate) -> some View {
        let color: Color = switch item.risk {
        case .cache, .disposable: .teal
        case .data: model.page.isCache ? .orange : .indigo
        case .possible, .review, .service: .orange
        case .permanent: .orange
        }
        let included = item.profileRoot.map { model.selected.contains($0.path) } == true
        let needsBundle = item.requiresBundle && model.current.map { !model.selected.contains($0.id) } == true
        let disabled = item.blockedReason != nil || needsBundle || included
        let canInspect = item.url != nil || permanent
        let cachePage = model.page.isCache || model.page.isTool
        let riskLabel = cachePage ? (item.risk == .cache ? "Низкий риск" : "Вручную") : item.risk.rawValue
        let manual = item.leftoverID != nil || (model.page == .junk && !item.safeForJunkSelection)
        let badge = item.blockedReason ?? (included ? "В составе профиля" : needsBundle ? "Только вместе с приложением" :
            manual ? "Вручную" : item.safeForJunkSelection ? "Низкий риск" : riskLabel)
        return HStack(spacing: 9) {
            Toggle(item.title, isOn: Binding(get: { included || model.selected.contains(item.id) },
                                             set: { _ in model.toggle(item.id) }))
                .labelsHidden().toggleStyle(.checkbox).disabled(disabled)
            Button {
                if canInspect { preview = item }
                else { model.toggle(item.id) }
            } label: {
                HStack(spacing: 10) {
                    Glyph(name: item.icon, color: color)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.title).fontWeight(.medium).lineLimit(model.page == .applications ? 2 : 1).truncationMode(.middle)
                        if item.junk == .projects {
                            Text(item.projectHint).font(.callout).foregroundStyle(.secondary)
                        } else if item.leftoverID != nil || model.page == .junk && item.junk == nil {
                            Text(item.url?.shortPath ?? item.id).font(.callout).lineLimit(1)
                                .truncationMode(.middle).foregroundStyle(.secondary)
                        } else if model.page == .android {
                            Text(item.subtitle).font(.callout).foregroundStyle(.secondary)
                                .lineLimit(2).truncationMode(.middle)
                            if let data = item.dataBytes {
                                Text("Данные \(data.size) • Снимки \((item.snapshotBytes ?? 0).size)")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            if let version = item.sdkVersion {
                                Text("Версия " + version).font(.caption).foregroundStyle(.secondary)
                            }
                        } else if model.page == .docker {
                            Text(item.subtitle).font(.callout).foregroundStyle(.secondary)
                            if let info = item.dockerInfo {
                                Text("Уникально \(info.unique) • Общие слои \(info.shared) • Контейнеров \(info.containers)")
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                        } else if item.xcodeKind != nil {
                            Text(item.subtitle).font(.callout).foregroundStyle(.secondary)
                            Text(item.url?.shortPath ?? item.id).font(.caption).lineLimit(1).truncationMode(.middle)
                                .foregroundStyle(.secondary)
                        } else if model.page.isTool {
                            Text(item.subtitle).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            Text(item.url?.shortPath ?? item.id).font(.caption).lineLimit(1)
                                .truncationMode(.middle).foregroundStyle(.secondary)
                        } else if item.cacheGroup == nil {
                            Text(item.subtitle).font(.callout).lineLimit(model.page.isCache || model.page == .applications ? 2 : 1)
                                .truncationMode(.middle).foregroundStyle(.secondary)
                        }
                        if item.leftoverID != nil, let hint = item.leftoverHint {
                            Text(hint).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                        } else if model.page == .applications {
                            Text(item.applicationStatus ?? badge)
                                .font(.caption.bold()).foregroundStyle(item.blockedReason == nil ? color : .orange)
                                .lineLimit(2).truncationMode(.middle)
                        } else {
                            Text(item.activity.activityLabel).font(.caption)
                                .foregroundStyle(AgeFilter.old.matches(item.activity) ? Color.orange : .secondary)
                        }
                    }
                    Spacer(minLength: 2)
                    if model.page != .applications {
                        Text(badge).font(.caption.bold()).foregroundStyle(item.blockedReason == nil ? color : .orange)
                            .padding(.horizontal, 7).padding(.vertical, 4)
                            .background(color.opacity(0.10), in: Capsule())
                    }
                    if let bytes = item.bytes { Text(bytes.size).monospacedDigit().frame(minWidth: 75, alignment: .trailing) }
                    if canInspect {
                        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(Color.accentColor)
                    }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(disabled && !canInspect)
                .accessibilityLabel((item.url == nil ? "Сведения • " : "Содержимое • ") + item.title)
                .accessibilityValue(model.page == .applications ? item.applicationStatus ?? badge : badge)
                .help([canInspect ? "Посмотреть содержимое" : item.activity.activityDetail, item.subtitle, item.url?.shortPath ?? item.id].joined(separator: "\n"))
            if let url = item.url { Reveal(url: url) }
            Button {
                if item.blockedReason == "Исключено" { model.navigate(.exclusions) }
                else { model.changeRule(.item(item)) }
            } label: {
                Image(systemName: item.blockedReason == "Исключено" ? "shield.fill" : "shield")
            }.buttonStyle(.borderless)
                .accessibilityLabel("Исключения • " + item.title)
                .help(item.blockedReason == "Исключено" ? "Открыть исключения" : "Всегда исключать этот объект")
        }.padding(.vertical, model.page == .applications ? 9 : 11)
    }
}

struct Review: View {
    @Bindable var model: Model
    @Environment(\.dismiss) var dismiss
    @State private var preview: Candidate?

    var body: some View {
        let picked = model.chosen
        if let item = picked.first, case .runtime(let target) = item.operation {
            VStack(alignment: .leading, spacing: 16) {
                Text("Удалить среду \(item.title)?").font(.title.bold())
                Text("Сборка \(target.build)  •  Образ \(item.bytes?.size ?? "—")").font(.headline)
                Text("Связанных устройств  •  \(target.deviceIDs.count)")
                Text("Без этой среды симуляторы этой версии не запустятся. DevHarbor не удаляет их данные. Для повторной установки понадобится доступная версия в Xcode.")
                Text("Среда удаляется без Корзины. macOS может сохранить системный DMG, поэтому освободится не весь указанный объём.").foregroundStyle(.orange)
                HStack {
                    Spacer()
                    Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Удалить среду", role: .destructive) {
                        dismiss()
                        model.perform()
                    }.buttonStyle(.borderedProminent).tint(.red).disabled(picked.count != 1)
                }.controlSize(.large)
            }.fixedSize(horizontal: false, vertical: true).padding(26).frame(width: 490)
            .onDisappear { model.selected = [] }
        } else {
            standardReview(picked)
        }
    }

    private func standardReview(_ picked: [Candidate]) -> some View {
        let permanent = picked.first?.risk == .permanent
        return VStack(alignment: .leading, spacing: 18) {
            Text(permanent ? "Удалить безвозвратно?" : "Переместить в Корзину?")
                .font(.title.bold())
            let estimate = picked.allSatisfy { $0.bytes != nil } ? picked.total.size : "нет полной оценки"
            Text("Объектов • \(picked.count)    Объём • \(estimate)").font(.headline)
            if picked.contains(where: { $0.junk == .packages || $0.junk == .projects }) {
                Text("Для сборки может понадобиться повторная загрузка зависимостей.").foregroundStyle(.orange)
            }
            Text(permanent
                 ? "Штатная команда удалит выбранные ресурсы вместе с их данными. Отменить это действие нельзя."
                 : "Проверьте пути. Данные могут содержать документы, настройки и архивы. Место освободится после очистки Корзины.")
                .fixedSize(horizontal: false, vertical: true)
            if picked.contains(where: { $0.leftoverID != nil }) {
                Text("Остатки могут содержать документы и настройки. Проверьте содержимое перед переносом.")
                    .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if picked.contains(where: { $0.xcodeKind == .archive }) {
                Text("Убедитесь, что сохранили архивы и dSYM для диагностики сбоев выпущенных версий.")
                    .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if model.page == .simulators {
                Text("Исчезнут приложения и тестовые данные выбранных симуляторов. Среды выполнения и системные DMG останутся на диске.")
                    .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if model.page == .android {
                Text("При удалении AVD исчезнут его данные и снимки. Удалённые пакеты SDK могут понадобиться для сборки проектов.")
                    .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if picked.contains(where: { $0.junk == .caches && $0.risk == .review }) {
                Text("Выбраны кэши с неизвестным содержимым. Проверьте их в Finder перед переносом.")
                    .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if let app = model.current, model.selected.contains(app.id) {
                if picked.contains(where: \.includesProfile) {
                    Text("Вместе с кэшем в Корзину попадёт весь профиль. Могут исчезнуть сеансы входа и локальные данные сайтов.")
                        .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                Text("После переноса приложения ярлык исчезнет из Dock. Dock может перезапуститься. При восстановлении ярлык не вернётся. Для переноса могут потребоваться Finder и пароль администратора.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                let busy = model.findings.items.filter { $0.openComponentName != nil }
                if !busy.isEmpty {
                    Text("Занятые данные останутся на диске (\(busy.total.size)). Для полной очистки отмените перенос и остановите фоновые процессы.")
                        .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                if model.findings.items.contains(where: { $0.risk == .service }) {
                    Text("Обнаружена служба. Неотмеченные файлы автозапуска останутся. Запущенную службу может потребоваться остановить через деинсталлятор разработчика или перезагрузить Mac.")
                        .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }
            List(picked) { item in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(item.title).fontWeight(.semibold)
                        Spacer()
                        if let bytes = item.bytes { Text(bytes.size).monospacedDigit() }
                        if item.url != nil {
                            Button("Содержимое") { preview = item }.buttonStyle(.link)
                                .accessibilityLabel("Содержимое • " + item.title)
                        }
                    }
                    if item.junk == nil { Text(item.subtitle).font(.callout) }
                    if let info = item.dockerInfo {
                        Text("Уникальные данные • " + info.unique + "   Общие слои • " + info.shared).font(.callout)
                    }
                    Text(item.activity.activityDetail).font(.caption).foregroundStyle(.secondary)
                    Text(item.url?.shortPath ?? item.id).foregroundStyle(.secondary).textSelection(.enabled)
                    if item.risk == .possible { Text("Совпадение только по имени").foregroundStyle(.orange) }
                }.padding(.vertical, 6)
            }.listStyle(.plain).scrollContentBackground(.hidden).frame(width: 518, height: 205).panel()
            HStack {
                Text("Общие блоки могут учитываться несколько раз.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(permanent ? "Удалить навсегда" : "В Корзину", role: .destructive) {
                    dismiss()
                    model.perform()
                }.buttonStyle(.borderedProminent).tint(.red).disabled(picked.isEmpty)
            }.controlSize(.large)
        }.padding(26).frame(width: 570)
        .sheet(item: $preview) { ComponentPreview(item: $0) }
    }
}

private extension Candidate {
    var leftoverHint: String? {
        switch blockedReason {
        case "Используется": "Закройте программу, которая использует файлы, и нажмите «Обновить»."
        case "Обновление": "В папке могут быть файлы обновления. Проверьте содержимое в Finder."
        case "Профиль": "В папке могут быть сеансы и данные сайтов."
        case "Исключено": "Чтобы разрешить выбор, измените правило в разделе «Исключения»."
        default: nil
        }
    }

    var applicationStatus: String? {
        switch blockedReason {
        case "Используется":
            openComponentName.map { "Используется • " + $0 } ?? blockedReason
        case "Профиль":
            "Профиль защищён. Внутри могут быть сеансы и данные сайтов."
        default:
            nil
        }
    }
}
