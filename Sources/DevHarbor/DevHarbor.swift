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
                    model.loadIfNeeded()
                }
        }
        .defaultSize(width: 1120, height: 740)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Сканировать папку…") { model.chooseFolder() }
                    .keyboardShortcut("o")
                    .disabled(model.changing || model.confirmation)
            }
        }
    }
}

struct MainView: View {
    @Bindable var model: Model

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 216)
            Divider()
            VStack(spacing: 18) {
                header
                if let status = model.status {
                    HStack {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.teal)
                        Text(status)
                        Spacer()
                        Button("Скрыть") { model.status = nil }.buttonStyle(.link)
                    }
                }
                Group {
                    if model.cancelled {
                        Placeholder(icon: "stop.circle", title: "Поиск отменён", detail: "Нажмите «Обновить», чтобы начать заново.")
                    } else if model.page == .history && model.problem != nil {
                        Placeholder(icon: "exclamationmark.triangle", title: "История недоступна", detail: model.problem ?? "")
                    } else if model.page == .history && model.busy && !model.changing {
                        ProgressView()
                    } else {
                        switch model.page {
                        case .overview: Overview(model: model)
                        case .disk: DiskView(model: model)
                        case .applications: ApplicationsView(model: model)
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
                    } else {
                        ProgressView("Выполняем операцию…")
                    }
                }.padding(30)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first, urls.count == 1 else { return false }
            return model.dropped(url)
        }
        .sheet(isPresented: $model.confirmation) { Review(model: model) }
        .alert("Не удалось выполнить операцию", isPresented: Binding(
            get: { model.message != nil }, set: { if !$0 { model.message = nil } }
        )) {
            Button("Закрыть") { model.message = nil }
        } message: { Text(String((model.message ?? "").prefix(900))) }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 42, height: 42)
                Text("DevHarbor").font(.system(size: 19, weight: .bold, design: .rounded))
            }.padding(.top, 37).padding(.bottom, 12).padding(.leading, 6)
            destinations([.overview, .disk, .junk, .applications])
            Text("РАЗРАБОТКА").sectionLabel()
            destinations([.tools, .caches, .simulators, .android, .docker])
            Divider().padding(.vertical, 12).padding(.horizontal, 12)
            destinations([.history])
            Spacer()
            VStack(alignment: .leading, spacing: 10) {
                Label(model.volume.name, systemImage: "internaldrive.fill").fontWeight(.medium)
                GeometryReader { geo in
                    Capsule().fill(.quaternary)
                    Capsule().fill(accentGradient).frame(width: geo.size.width * model.volume.fraction)
                }.frame(height: 6)
                Text("Доступно \(model.volume.available.size)").font(.callout).foregroundStyle(.secondary)
            }
            .padding(14).padding(.bottom, 12)
        }
        .padding(.horizontal, 12).background(.regularMaterial)
    }

    private func destinations(_ pages: [Page]) -> some View {
        ForEach(pages) { page in
            let active = page == model.page
            Button { model.navigate(page) } label: {
                HStack(spacing: 10) {
                    Image(systemName: page.symbol).frame(width: 23)
                        .foregroundStyle(active ? Color.white : .accentColor)
                    Text(page.rawValue)
                    Spacer()
                    if model.scanningInBackground(page) {
                        ProgressView().controlSize(.small).help("Анализ продолжается")
                    }
                }
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(active ? Color.white : .primary)
                .frame(height: 35).padding(.horizontal, 10)
                .background(active ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 5) {
                Text(model.page.rawValue).font(.system(size: 28, weight: .bold))
                Text(model.page.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if model.stale && !model.busy {
                Image(systemName: "clock.arrow.circlepath").foregroundStyle(.orange)
                    .help("После изменений результаты могли устареть. Нажмите «Обновить».")
            }
            if model.busy && !model.changing {
                ProgressView().controlSize(.small)
                Button("Отменить") { model.stop() }
            } else if model.page != .disk || model.disk.root != nil {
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
            .padding(.leading, 13).padding(.top, 22).padding(.bottom, 6)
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
