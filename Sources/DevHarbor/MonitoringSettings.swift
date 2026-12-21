import SwiftUI
import HarborCore

struct MonitoringSettings: View {
    @Bindable var analytics: Analytics
    @State private var clearing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Мониторинг").font(.title3.bold())
            Toggle("Показывать DevHarbor в строке меню", isOn: $analytics.options.menuBar)
            HStack {
                Toggle("Проверять по расписанию", isOn: $analytics.options.monitoring)
                Spacer()
                Picker("Интервал", selection: $analytics.options.hours) {
                    ForEach([1, 6, 12, 24, 168], id: \.self) { Text("\($0) ч").tag($0) }
                }.fixedSize().disabled(!analytics.options.monitoring)
            }
            .onChange(of: analytics.options.monitoring) { _, enabled in
                if enabled { Task { await analytics.tick() } }
                else { analytics.options.notifications = false }
            }
            Text("Пока DevHarbor запущен, проверяем свободное место, ~/Library/Caches и Xcode DerivedData. Автоматического удаления нет.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Папка для снимков…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    if panel.runModal() == .OK, let url = panel.url {
                        analytics.options.watchedPath = url.standardizedFileURL.resolvingSymlinksInPath().path
                    }
                }
                if let path = analytics.options.watchedPath {
                    Text(URL(filePath: path).shortPath).lineLimit(1).truncationMode(.middle).help(path)
                    Button("Убрать") { analytics.options.watchedPath = nil }
                } else {
                    Text("Дополнительно при каждой проверке").foregroundStyle(.secondary)
                }
            }
            HStack {
                if analytics.running {
                    ProgressView().controlSize(.small)
                    Button("Остановить проверку") { analytics.stopCheck() }
                } else {
                    Button("Проверить сейчас") { analytics.checkNow() }
                }
                if let date = analytics.options.lastCheck {
                    Text("Последняя проверка • " + date.formatted()).foregroundStyle(.secondary)
                }
            }
            if let sample = analytics.history.samples.last(where: { $0.caches != nil || $0.builds != nil }) {
                let caches = sample.caches?.size ?? "—"
                let builds = sample.builds?.size ?? "—"
                Text("Кэши • \(caches)    DerivedData • \(builds)")
            }
            ForEach(analytics.alerts, id: \.self) { alert in
                Label(alert, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            if analytics.options.monitoring {
                Divider()
                notificationControls
            }
        }.panel(20)
        VStack(alignment: .leading, spacing: 12) {
            Text("История замеров").font(.title3.bold())
            Text("Свободное и занятое место записывается раз в час при запущенном приложении. Снимки содержат пути и размеры. Локально хранится до 60 снимков и 2 200 замеров.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Picker("Хранить", selection: $analytics.options.retention) {
                    ForEach([7, 30, 90], id: \.self) { Text("\($0) дн.").tag($0) }
                }.fixedSize()
                Spacer()
                Button("Стереть замеры и снимки…") { clearing = true }
                    .disabled(analytics.running || analytics.saving)
            }
            Text("При уменьшении срока более старые замеры будут удалены сразу.")
                .font(.caption).foregroundStyle(.secondary)
        }.panel(20).alert("Стереть историю замеров?", isPresented: $clearing) {
            Button("Отмена", role: .cancel) {}
            Button("Стереть", role: .destructive) {
                Task {
                    if await analytics.update(.clear) { analytics.alerts = []; analytics.options.lastCheck = nil }
                }
            }
        } message: { Text("История очистки и файлы на диске останутся без изменений.") }
    }

    private var notificationControls: some View {
        Group {
            Toggle("Уведомления macOS", isOn: Binding(get: { analytics.options.notifications }, set: {
                if $0 { analytics.enableNotifications() } else { analytics.options.notifications = false }
            }))
            if let status = analytics.notificationStatus { Text(status).foregroundStyle(.orange) }
            Grid(alignment: .leading, horizontalSpacing: 25, verticalSpacing: 10) {
                GridRow {
                    threshold("Свободно меньше", $analytics.options.freeGB)
                    threshold("Кэши выросли на", $analytics.options.growthGB)
                }
                GridRow {
                    threshold("Сборка от", $analytics.options.buildGB)
                    Picker("Без очистки", selection: $analytics.options.reminderDays) {
                        Text("Выкл.").tag(0)
                        ForEach([7, 14, 30, 60, 90], id: \.self) { Text("\($0) дн.").tag($0) }
                    }
                }
            }
            Picker("Уведомлять не чаще раза в", selection: $analytics.options.quietHours) {
                ForEach([1, 6, 12, 24, 168], id: \.self) { Text("\($0) ч").tag($0) }
            }.fixedSize()
        }
    }

    private func threshold(_ title: String, _ amount: Binding<Int>) -> some View {
        Picker(title, selection: amount) {
            Text("Выкл.").tag(0)
            ForEach([1, 2, 5, 10, 20, 50, 100], id: \.self) { Text("\($0) ГБ").tag($0) }
        }
    }
}
