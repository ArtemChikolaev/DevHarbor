import HarborCore
import SwiftUI

@main
struct DevHarbor: App {
    @State private var model = Model()

    var body: some Scene {
        Window("DevHarbor", id: "main") {
            MainView(model: model)
                .frame(minWidth: 990, minHeight: 665)
                .onAppear {
                    NSApp.setActivationPolicy(.regular)
                    NSApp.activate(ignoringOtherApps: true)
                    model.analytics.start()
                    model.loadIfNeeded()
                }
        }
        .defaultSize(width: 1120, height: 740)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Настройки…") { model.navigate(.settings) }.keyboardShortcut(",")
                    .disabled(model.changing || model.confirmation)
            }
            CommandGroup(replacing: .newItem) {
                Button("Сканировать папку…") { model.chooseFolder() }
                    .keyboardShortcut("o")
                    .disabled(model.changing || model.confirmation)
            }
        }
        MenuBarExtra("DevHarbor", systemImage: "sailboat.fill",
                     isInserted: Binding(get: { model.analytics.options.menuBar },
                                         set: { model.analytics.setMenuBar($0) })) {
            HarborMenu(model: model)
        }.menuBarExtraStyle(.window)
    }
}

struct MainView: View {
    @Bindable var model: Model
    @AppStorage("showScanDate") private var showScanDate = true
    @AppStorage("appearance") private var appearance = "system"

    var body: some View {
        HStack(spacing: 0) {
            GeometryReader { geo in sidebar(height: geo.size.height) }.frame(width: 216)
            Divider()
            VStack(spacing: 18) {
                header
                if let issue = model.analytics.issue {
                    Text(issue).font(.callout).foregroundStyle(.orange).lineLimit(2).help(issue)
                }
                if model.rulesError != nil && model.page != .exclusions {
                    Button("Очистка приостановлена • Проверьте исключения") { model.navigate(.exclusions) }
                        .foregroundStyle(.orange)
                }
                if let status = model.status {
                    HStack {
                        let recent = model.latest.flatMap { $0.summary == status ? $0 : nil }
                        let warning = recent?.success == false
                        Image(systemName: warning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(warning ? Color.orange : .teal)
                        if let bundle = model.restoredBundle {
                            SpotlightStatus(model: model, receipt: bundle, title: status).id(bundle.id)
                        } else {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(status)
                                if let reason = recent?.inlineFailure {
                                    Text(reason).font(.callout).lineLimit(3).help(reason).textSelection(.enabled)
                                }
                            }
                            Spacer()
                        }
                        if let recent { Button("Отчёт") { model.report = recent }.buttonStyle(.link) }
                        Button("Скрыть") { model.status = nil }.buttonStyle(.link)
                    }
                }
                Group {
                    if model.page == .xcode {
                        XcodeView(model: model)
                    } else if model.cancelled && model.page != .overview {
                        Placeholder(icon: "stop.circle", title: "Поиск отменён", detail: "Нажмите «Обновить», чтобы начать заново.")
                    } else if model.page == .history && model.problem != nil {
                        Placeholder(icon: "exclamationmark.triangle", title: "История недоступна", detail: model.problem ?? "")
                    } else if model.page == .history && model.busy && !model.changing {
                        ProgressView()
                    } else {
                        switch model.page {
                        case .overview: Overview(model: model)
                        case .changes: ChangesView(model: model)
                        case .profiles: ProfilesView(model: model)
                        case .disk: DiskView(model: model)
                        case .applications: ApplicationsView(model: model)
                        case .exclusions: ExclusionsView(model: model)
                        case .settings: PreferencesView(model: model)
                        case .startup: InspectionList(model: model)
                        case .history: HistoryView(model: model)
                        default: FindingsView(model: model)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .padding(.horizontal, 28).padding(.bottom, 24).padding(.top, 36)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .ignoresSafeArea(.container, edges: .top)
        .disabled(model.changing)
        .onChange(of: model.analytics.measuredVolume?.free) { _, _ in
            if let measured = model.analytics.measuredVolume { model.volume = measured }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.volume = Volume.startup()
        }
        .task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(30)) } catch { break }
                if NSApp.isActive { model.volume = Volume.startup() }
            }
        }
        .overlay {
            if model.changing {
                VStack(spacing: 16) {
                    if model.batchCount > 1 {
                        ProgressView("Обработано \(model.completed) из \(model.batchCount)",
                                     value: Double(model.completed), total: Double(model.batchCount)).frame(width: 240)
                        Button(model.stopRequested ? "Останавливаем…" : "Остановить после текущего") {
                            model.stopRequested = true
                        }.disabled(model.stopRequested)
                    } else if model.waitingForExit {
                        ProgressView("Ждём завершения процессов и записи настроек…")
                    } else {
                        ProgressView(model.page == .xcode && model.xcodePane == .runtimes ?
                                     "Удаляем среду и ждём подтверждения Xcode…" : "Выполняем операцию…")
                    }
                }.padding(30)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .onReceive(NSWorkspace.shared.publisher(for: \.runningApplications)) { apps in
            model.refreshRunningApps(apps)
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first, urls.count == 1 else { return false }
            return model.dropped(url)
        }
        .preferredColorScheme(appearance == "dark" ? .dark : (appearance == "light" ? .light : nil))
        .sheet(item: $model.report) { ReportView(model: model, report: $0) }
        .sheet(isPresented: $model.confirmation) { Review(model: model) }
        .alert("Не удалось выполнить операцию", isPresented: Binding(
            get: { model.message != nil }, set: { if !$0 { model.message = nil } }
        )) {
            Button("Закрыть") { model.message = nil }
        } message: { Text(String((model.message ?? "").prefix(900))) }
    }

    private func sidebar(height: CGFloat) -> some View {
        let rowHeight = min(32, max(23, floor((height - 268) / CGFloat(Page.allCases.count))))
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 42, height: 42)
                VStack(alignment: .leading, spacing: 1) {
                    Text("DevHarbor").font(.system(size: 19, weight: .bold, design: .rounded))
                    Text("Версия \(BuildInfo.version)").font(.caption).foregroundStyle(.secondary)
                }
            }.padding(.top, 31).padding(.bottom, 4).padding(.leading, 6)
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        destinations(rowHeight, [.overview, .junk, .disk, .changes])
                        Text("ПРИЛОЖЕНИЯ").sectionLabel()
                        destinations(rowHeight, [.applications, .leftovers, .startup])
                        Text("РАЗРАБОТКА").sectionLabel()
                        destinations(rowHeight, [.projects, .xcode, .simulators, .android, .flutter, .docker, .tools, .caches])
                        Text("УПРАВЛЕНИЕ").sectionLabel()
                        destinations(rowHeight, [.history, .profiles, .exclusions, .settings])
                    }
                }.onChange(of: model.page) { _, page in reader.scrollTo(page) }
            }
            VStack(alignment: .leading, spacing: 7) {
                Label(model.volume.name, systemImage: "internaldrive.fill").fontWeight(.medium)
                GeometryReader { geo in
                    Capsule().fill(.quaternary)
                    Capsule().fill(accentGradient).frame(width: geo.size.width * model.volume.fraction)
                }.frame(height: 6)
                Text("Доступно \(model.volume.available.size)").font(.callout).foregroundStyle(.secondary)
            }
            .padding(10).padding(.bottom, 4)
        }
        .padding(.horizontal, 12).background(.regularMaterial)
    }

    private func destinations(_ height: CGFloat, _ pages: [Page]) -> some View {
        ForEach(pages) { page in
            let active = page == model.page
            Button { model.navigate(page) } label: {
                HStack(spacing: 7) {
                    Image(systemName: page.symbol).frame(width: 18)
                        .foregroundStyle(active ? Color.white : .accentColor)
                    Text(page.rawValue).lineLimit(1).minimumScaleFactor(0.82)
                    Spacer(minLength: 0)
                    if model.scanningInBackground(page) {
                        ProgressView().controlSize(.small).help("Анализ продолжается").accessibilityHidden(true)
                    }
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(active ? Color.white : .primary)
                .frame(height: height).padding(.horizontal, 8)
                .background(active ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).id(page).accessibilityLabel(page.rawValue)
        }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 5) {
                Text(model.page.rawValue).font(.system(size: 28, weight: .bold))
                Text(model.page.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if showScanDate, let date = model.updated, !model.busy {
                Text(date, style: .time).font(.caption).foregroundStyle(.secondary)
                    .help("Последняя проверка • " + date.formatted())
            }
            if model.stale && !model.busy {
                Image(systemName: "clock.arrow.circlepath").foregroundStyle(.orange)
                    .help("После изменений результаты могли устареть. Нажмите «Обновить».")
            }
            if model.busy && !model.changing {
                ProgressView().controlSize(.small)
                Button("Отменить") { model.stop() }
            } else if ![.profiles, .changes, .settings].contains(model.page) && (model.page != .disk || model.disk.root != nil) {
                Button { model.reload() } label: {
                    Label("Обновить", systemImage: "arrow.clockwise")
                }.keyboardShortcut("r").controlSize(.large)
            }
        }
    }
}

let accentGradient = LinearGradient(colors: [.indigo, .blue, .cyan], startPoint: .leading, endPoint: .trailing)

extension View {
    func panel(_ inset: CGFloat = 0) -> some View {
        padding(inset)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.secondary.opacity(0.13)))
    }

    func sectionLabel() -> some View {
        font(.system(size: 10, weight: .bold)).tracking(1).foregroundStyle(.secondary)
            .padding(.leading, 13).padding(.top, 10).padding(.bottom, 3)
    }
}

struct Glyph: View {
    let name: String
    var color: Color = .blue
    var body: some View {
        Image(systemName: name).font(.system(size: 17, weight: .medium))
            .foregroundStyle(color).frame(width: 36, height: 36)
            .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct Placeholder: View {
    let icon: String
    let title: String
    var detail = ""
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 38)).foregroundStyle(.secondary)
            Text(title).font(.title3.bold())
            if !detail.isEmpty {
                Text(detail).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .frame(maxWidth: 430).textSelection(.enabled)
            }
        }.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct Reveal: View {
    let url: URL
    var body: some View {
        Button {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } label: {
            Image(systemName: "magnifyingglass").frame(width: 24, height: 24)
        }.buttonStyle(.borderless).help("Показать в Finder").accessibilityLabel("Показать в Finder")
    }
}

private struct SpotlightStatus: View {
    let model: Model
    let receipt: Receipt
    let title: String
    @State private var state: Receipt.SearchStatus?
    @State private var retryFailed = false

    private var detail: String {
        switch state {
        case nil: "Проверяем Spotlight…"
        case .indexed: "Есть в индексе Spotlight"
        case .pending where retryFailed: "Не удалось запросить индексацию в Spotlight."
        case .pending: "В Spotlight пока нет. Индексация может занять несколько минут."
        case .unavailable: "Не удалось проверить индекс Spotlight."
        case .missing: "Пакет перемещён или изменился. Обновите список."
        }
    }

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).lineLimit(1).truncationMode(.middle)
                Text(detail).foregroundStyle(.secondary).font(.callout)
            }
            Spacer()
            if state != .missing {
                Button("Открыть") { open(reveal: false) }
                    .disabled(model.busy || model.changing)
                Button("Показать в Finder") { open(reveal: true) }.buttonStyle(.link)
            }
        }
        .task {
            let start = ContinuousClock.now
            var retried = false
            while !Task.isCancelled {
                let result = await Task.detached(priority: .utility, operation: { [receipt] in
                    receipt.spotlightStatus()
                }).value
                guard !Task.isCancelled else { return }
                state = result
                if result == .indexed || result == .missing { return }
                let elapsed = start.duration(to: .now)
                // An immediate import can race the move out of the Trash.
                // Retry only once, for this same verified bundle, without launching it.
                if !retried, result == .pending, elapsed >= .seconds(15) {
                    retried = true
                    retryFailed = await Task.detached(priority: .utility, operation: { [receipt] in
                        !receipt.requestSpotlightImport()
                    }).value
                }
                let seconds = elapsed < .seconds(60) ? 2 : (elapsed < .seconds(300) ? 5 : 60)
                try? await Task.sleep(for: .seconds(seconds))
            }
        }
    }

    private func open(reveal: Bool) {
        Task {
            let url = await Task.detached(priority: .userInitiated, operation: { [receipt] in
                receipt.restoredApplicationURL
            }).value
            guard model.restoredBundle?.id == receipt.id, !model.changing else { return }
            guard let url else { state = .missing; return }
            if reveal {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } else {
                do { _ = try await NSWorkspace.shared.openApplication(at: url, configuration: .init()) }
                catch { model.message = error.localizedDescription }
            }
        }
    }
}
