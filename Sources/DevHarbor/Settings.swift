import SwiftUI
import HarborCore

enum BuildInfo {
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    static let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
}

struct PreferencesView: View {
    @Bindable var model: Model
    @AppStorage("showScanDate") private var showScanDate = true
    @AppStorage("showReport") private var showReport = false
    @AppStorage("appearance") private var appearance = "system"

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                general
                MonitoringSettings(analytics: model.analytics)
            }.padding(1)
        }
    }

    private var general: some View {
        Group {
            HStack(spacing: 16) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 68, height: 68)
                VStack(alignment: .leading, spacing: 6) {
                    Text("DevHarbor").font(.title.bold())
                    Text("Версия \(BuildInfo.version) • Сборка \(BuildInfo.build)").textSelection(.enabled)
                }
                Spacer()
                Button("Скопировать версию") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("DevHarbor \(BuildInfo.version) (\(BuildInfo.build))", forType: .string)
                }
            }.panel(20)
            VStack(alignment: .leading, spacing: 14) {
                Picker("Оформление", selection: $appearance) {
                    Text("Как в системе").tag("system")
                    Text("Светлое").tag("light")
                    Text("Тёмное").tag("dark")
                }.pickerStyle(.segmented)
                Divider()
                Toggle("Показывать время последней проверки", isOn: $showScanDate)
                Toggle("Всегда открывать отчёт после очистки", isOn: $showReport)
                Text("Если файлы остались на месте, причина появится над списком. При частичном переносе, неопределённом результате или остановке отчёт откроется автоматически.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Исключения") { model.navigate(.exclusions) }
                    Button("История и отчёты") { model.navigate(.history) }
                }
            }.panel(20)
        }
    }
}

struct ExclusionsView: View {
    @Bindable var model: Model
    @State private var removing: Exclusion?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Button("Добавить файл или папку…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = true
                    if panel.runModal() == .OK, let url = panel.url { model.changeRule(.file(url)) }
                }.buttonStyle(.borderedProminent)
                Menu("Добавить категорию") {
                    ForEach(JunkKind.allCases, id: \.self) { kind in
                        Button(kind.rawValue) { model.changeRule(.category(kind.rawValue)) }
                    }
                }.fixedSize()
                Spacer()
                Text("Правил: \(model.rules.count)").foregroundStyle(.secondary)
            }.disabled(model.rulesError != nil)
            Text("Защита пути распространяется на вложенные объекты и родительские папки. Исключения общих кэшей действуют во всех разделах.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let error = model.rulesError {
                Placeholder(icon: "exclamationmark.shield", title: "Очистка приостановлена", detail: error)
            } else if model.rules.isEmpty {
                Placeholder(icon: "shield", title: "Нет исключений", detail: "Нажмите на щит рядом с объектом в результатах поиска, чтобы защитить его от очистки.")
            } else {
                List(model.rules, id: \.self) { rule in
                    HStack {
                        Glyph(name: "shield.fill", color: .teal)
                        VStack(alignment: .leading, spacing: 4) {
                            switch rule {
                            case .application(_, let paths): Text("Приложение и данные • путей \(paths.count)")
                            case .resource: Text("Ресурс")
                            case .path: Text("Файл или папка")
                            case .category: Text("Категория")
                            }
                            Text(rule.label).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                        Spacer()
                        Button("Снять защиту…") { removing = rule }.buttonStyle(.borderless)
                    }.padding(.vertical, 7)
                }.listStyle(.plain).panel()
            }
        }.alert("Снять защиту?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                presenting: removing) { rule in
            Button("Отмена", role: .cancel) {}
            Button("Снять защиту", role: .destructive) { model.changeRule(rule, remove: true) }
        } message: { Text($0.label) }
    }
}
