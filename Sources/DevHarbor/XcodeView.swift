import SwiftUI
import HarborCore

enum XcodePane: String, CaseIterable {
    case runtimes = "Среды выполнения"
    case archives = "Архивы"
    case support = "DeviceSupport"
    case caches = "Сборки и кэши"

    func includes(_ item: Candidate) -> Bool {
        switch self {
        case .runtimes:
            if case .runtime = item.operation { true } else { false }
        case .archives: item.xcodeKind == .archive
        case .support: item.xcodeKind == .support
        case .caches: item.xcodeKind == nil && (item.id.contains("/Developer/Xcode/") ||
            item.id.hasSuffix("/com.apple.dt.Xcode") || item.id.hasSuffix("/Logs/CoreSimulator"))
        }
    }
}

struct XcodeView: View {
    @Bindable var model: Model

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Picker("Раздел Xcode", selection: $model.xcodePane) {
                    ForEach(XcodePane.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden()
                Button("Симуляторы") { model.selectedRuntime = nil; model.navigate(.simulators) }
            }
            if model.cancelled {
                Placeholder(icon: "stop.circle", title: "Поиск отменён", detail: "Нажмите «Обновить», чтобы начать заново.")
            } else if model.xcodePane == .runtimes {
                if model.busy { ProgressView("Проверяем среды и устройства…") }
                else if let report = model.runtimeReport { RuntimeView(model: model, report: report) }
                else { Placeholder(icon: "hammer", title: model.problem ?? "Среды недоступны") }
            } else {
                if model.xcodePane == .archives {
                    Label("Архивы могут содержать dSYM для диагностики сбоев. Щит защищает сборку от очистки.",
                          systemImage: "shield").foregroundStyle(.secondary).font(.callout)
                }
                FindingsView(model: model)
            }
        }
    }
}

private struct RuntimeView: View {
    @Bindable var model: Model
    let report: RuntimeReport
    @State private var expanded = Set<String>()
    @State private var manage = false

    var body: some View {
        let devices = report.groups.flatMap(\.devices)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                metric("Среды • \(report.groups.filter { $0.build != "—" }.count)", report.groups.contains { $0.bytes != nil } ? report.bytes : nil)
                Spacer()
                metric("Данные устройств • \(devices.count)", devices.contains { $0.bytes != nil } ? devices.total : nil)
                Spacer()
                Button("Управление в Xcode…") { manage = true }
                    .popover(isPresented: $manage) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Xcode → Settings → Components").font(.headline)
                            Text("Выберите установленную среду в Xcode. После её удаления связанные симуляторы не запустятся до повторной установки.")
                            if let path = report.developer, path.hasSuffix(".app/Contents/Developer") {
                                Button("Открыть Xcode") {
                                    NSWorkspace.shared.open(URL(filePath: path).deletingLastPathComponent().deletingLastPathComponent())
                                    manage = false
                                }
                            }
                            Link("Инструкция Apple", destination: URL(string: "https://developer.apple.com/documentation/xcode/downloading-and-installing-additional-xcode-components")!)
                        }.frame(width: 320).padding(18)
                    }
            }.panel(16)
            if let path = report.developer {
                Text("Активная установка • " + path).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if !report.assets.isEmpty {
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(report.assets) { asset in
                            HStack {
                                Text("iOS \(asset.version) • \(asset.build)").fontWeight(.medium)
                                Text(asset.url.lastPathComponent).foregroundStyle(.secondary)
                                Spacer()
                                Text(asset.bytes.size).monospacedDigit()
                                Reveal(url: asset.url)
                            }.help(asset.url.path)
                        }
                        Text("Эти DMG хранятся в MobileAsset. Xcode не показывает их как установленные среды. macOS управляет файлами, в очистку они не включены.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }.padding(.top, 6)
                } label: {
                    Label("Системные DMG без установленной среды • \(report.assetBytes.size)", systemImage: "lock.fill")
                        .font(.headline)
                }.panel(12)
            }
            if !report.notes.isEmpty {
                DisclosureGroup("Замечания • \(report.notes.count)") {
                    ScrollView { Text(report.notes.joined(separator: "\n")).textSelection(.enabled) }.frame(maxHeight: 75)
                }
            }
            if !model.query.isEmpty {
                Button("Все среды") { model.query = "" }
            }
            if report.groups.isEmpty || (!model.query.isEmpty && !report.groups.contains { $0.removal?.id == model.query }) {
                Placeholder(icon: "iphone", title: "Нет сведений о средах", detail: "Проверьте установку Xcode и выбор Command Line Tools.")
            } else {
                ScrollView {
                    // There are few groups. Lazy height estimates can loop when several expand during scrolling.
                    VStack(spacing: 0) {
                        ForEach(report.groups.filter { model.query.isEmpty || $0.removal?.id == model.query }) { group in
                            row(group)
                            Divider()
                        }
                    }.padding(.horizontal, 14)
                }.panel()
            }
            Text("При удалении среды данные устройств не учитываются в оценке. Устройствами можно управлять отдельно.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func metric(_ label: String, _ bytes: Int64?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).foregroundStyle(.secondary)
            Text(bytes?.size ?? "—").font(.title2.bold()).monospacedDigit()
        }
    }

    private func row(_ group: RuntimeReport.Group) -> some View {
        let open = expanded.contains(group.id)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Button {
                    if open { expanded.remove(group.id) } else { expanded.insert(group.id) }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: open ? "chevron.down" : "chevron.right").frame(width: 12)
                        Glyph(name: "shippingbox.fill", color: .indigo)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(group.name).font(.headline)
                            Text(group.build == "—" ? group.status : group.build + " • " + group.status).font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 4) {
                            Text("Среда • " + (group.bytes?.size ?? "—")).fontWeight(.medium)
                            Text("Устройства • \(group.devices.count) • " + (group.devices.allSatisfy { $0.bytes != nil } ? group.devices.total.size : "—")).foregroundStyle(.secondary)
                        }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                if let id = group.removal?.id, let item = model.visibleResources.first(where: { $0.id == id }) {
                    if let reason = item.blockedReason {
                        Text(reason).foregroundStyle(.secondary).font(.callout)
                    } else {
                        Button(role: .destructive) { model.reviewRuntime(id) } label: {
                            Label("Удалить…", systemImage: "trash")
                        }
                        .accessibilityLabel("Удалить среду " + group.name)
                        .help("Удалить только среду " + group.name)
                    }
                } else if group.build == "—", group.devices.contains(where: { $0.missingRuntime }) {
                    Button("Удалить устройства…") { model.showDevices(group.identifier, missing: true) }
                        .accessibilityLabel("Удалить устройства • " + group.name)
                        .help("Откроется список для отдельного выбора и подтверждения")
                } else if group.build != "—" {
                    Text("Только в Xcode").font(.callout).foregroundStyle(.secondary)
                        .help("Не удалось подтвердить возможность безопасного удаления через simctl.")
                }
            }
            if open {
                if group.devices.isEmpty { Text("Нет привязанных устройств").foregroundStyle(.secondary) }
                else {
                    Button("Перейти к устройствам") { model.showDevices(group.identifier) }.buttonStyle(.link)
                    ForEach(group.devices) { device in
                        HStack {
                            Text(device.title).lineLimit(1)
                            Text(String(device.id.prefix(8))).font(.caption.monospaced()).foregroundStyle(.secondary)
                            Spacer()
                            Text(device.blockedReason ?? device.activity.activityLabel).font(.callout).foregroundStyle(.secondary)
                            Text(device.bytes?.size ?? "—").monospacedDigit()
                        }.padding(.leading, 22)
                    }
                }
            }
        }.padding(.vertical, 12)
    }
}
