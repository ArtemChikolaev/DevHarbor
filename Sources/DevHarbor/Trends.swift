import SwiftUI
import HarborCore
import Charts

struct Trends: View {
    let model: Model
    @State private var metric: Metric = .free
    @State private var days = 7

    private enum Metric: String, CaseIterable {
        case free = "Свободно", used = "Занято", cache = "Кэши", builds = "DerivedData"
        func value(_ sample: SpaceSample) -> Int64? {
            switch self {
            case .free: sample.free
            case .used: sample.used
            case .cache: sample.caches
            case .builds: sample.builds
            }
        }
    }

    var body: some View {
        let start = Date().addingTimeInterval(-Double(days) * 86400)
        let points = model.analytics.history.samples.filter { $0.date >= start && metric.value($0) != nil }
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Динамика места").font(.title3.bold())
                Spacer()
                Picker("Показатель", selection: $metric) {
                    ForEach(Metric.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Picker("Период", selection: $days) {
                    ForEach([1, 7, 30, 90], id: \.self) { Text("\($0) дн.").tag($0) }
                }.labelsHidden().fixedSize()
            }
            if let last = points.last, let first = points.first, let value = metric.value(last) {
                HStack {
                    Text(value.size).font(.title2.bold())
                    if let initial = metric.value(first), points.count > 1 {
                        Text((value - initial).signedSize + " с " + first.date.formatted())
                    }
                    Spacer()
                    Text(last.date.formatted() + " • замеров \(points.count)").foregroundStyle(.secondary)
                }.monospacedDigit()
                if points.count > 1 {
                    let values = points.compactMap(metric.value)
                    let unit = (values.max() ?? 0) < 1_000_000_000 ? "МБ" : "ГБ"
                    let divisor: Double = unit == "МБ" ? 1e6 : 1e9
                    let low = Double(values.min() ?? 0) / divisor
                    let high = Double(values.max() ?? 0) / divisor
                    let pad = max(0.001, low == high ? high * 0.05 : (high - low) * 0.1)
                    Chart(points) { point in
                        LineMark(x: .value("Дата", point.date),
                                 y: .value(unit, Double(metric.value(point) ?? 0) / divisor))
                            .foregroundStyle(Color.indigo)
                            .symbol(.circle).symbolSize(points.count < 50 ? 22 : 0)
                    }
                    .chartYScale(domain: max(0, low - pad)...(high + pad))
                    .chartYAxisLabel(unit).frame(height: 110)
                } else {
                    Text("График появится после второго замера.").foregroundStyle(.secondary)
                }
            } else {
                Text("За этот период замеров нет. Проверьте кэши и DerivedData в настройках мониторинга.")
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button("Что заняло место?") { model.navigate(.changes) }
                Button("Настроить мониторинг") { model.navigate(.settings) }
            }.buttonStyle(.link)
        }.panel(18)
    }
}

struct HarborMenu: View {
    let model: Model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let volume = model.volume
        let since = Date().addingTimeInterval(-7 * 86400)
        let baseline = model.analytics.history.samples.first { $0.date >= since }
        VStack(alignment: .leading, spacing: 12) {
            Label("DevHarbor", systemImage: "sailboat.fill").font(.headline)
            Text(volume.name).foregroundStyle(.secondary)
            ProgressView(value: volume.fraction)
            LabeledContent("Свободно", value: volume.free.size)
            LabeledContent("Занято", value: volume.used.size)
            if let baseline {
                LabeledContent("Занято с " + baseline.date.formatted(date: .numeric, time: .omitted),
                               value: (volume.used - baseline.used).signedSize)
            }
            if let summary = model.cacheSummary {
                LabeledContent("Доступно в кэшах ≈", value: summary.flatMap(\.items).total.size)
            }
            Divider()
            Button("Быстрая проверка") { show(.junk, quick: true) }
            Button("Что заняло место?") { show(.changes) }
            Button("Умная очистка") { show(.junk) }
            Divider()
            Button("Открыть DevHarbor") { show(.overview) }
            Button("Настройки…") { show(.settings) }
            Button("Выйти из DevHarbor") { NSApp.terminate(nil) }
        }.buttonStyle(.plain).padding(18).frame(width: 300)
            .disabled(model.changing || model.confirmation || model.report != nil)
            .onAppear { model.volume = Volume.startup() }
    }

    private func show(_ page: Page, quick: Bool = false) {
        dismiss()
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
        if quick {
            model.applyProfile(model.analytics.options.profiles.first(where: { $0.id == CleanupProfile.quickID }) ?? CleanupProfile.presets.first)
            if !model.busy { model.reload() }
        } else if page == .junk { model.applyProfile(nil) }
        else { model.navigate(page) }
    }
}
