import HarborCore
import SwiftUI

struct Overview: View {
    let model: Model
    private var volume: Volume { model.volume }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                HStack(spacing: 38) {
                    ZStack {
                        Circle().stroke(Color.secondary.opacity(0.12), lineWidth: 16)
                        Circle().trim(from: 0, to: volume.fraction)
                            .stroke(AngularGradient(colors: [.indigo, .blue, .cyan, .teal], center: .center),
                                    style: StrokeStyle(lineWidth: 16, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        VStack(spacing: 2) {
                            Text("\(Int((volume.fraction * 100).rounded()))%")
                                .font(.system(size: 34, weight: .bold, design: .rounded))
                            Text("занято").foregroundStyle(.secondary)
                        }
                    }.frame(width: 150, height: 150).padding(10)
                    VStack(alignment: .leading, spacing: 16) {
                        Label(volume.name, systemImage: "internaldrive.fill").font(.title2.bold())
                        HStack(spacing: 26) {
                            metric("Занято", volume.used, .blue)
                            metric("Доступно", volume.available, .teal)
                            metric("Всего", volume.capacity, .secondary)
                        }
                        Text("В доступное место входят \(volume.free.size) свободного места и \(volume.purgeable.size), которые macOS может освободить.")
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button { model.navigate(.disk) } label: {
                            Label("Анализ диска", systemImage: "chart.pie.fill")
                        }.buttonStyle(.borderedProminent).controlSize(.large)
                    }
                    Spacer(minLength: 0)
                }.padding(.horizontal, 10).panel(25)

                Trends(model: model)
                HStack(alignment: .top, spacing: 18) {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Text("Кэши и сборки").font(.title3.bold())
                            Spacer()
                            Button("Все") { model.navigate(.caches); model.query = ""; model.age = .all }.buttonStyle(.link)
                        }
                        if let summary = model.cacheSummary, !summary.isEmpty {
                            let items = summary.flatMap(\.items)
                            Text("Доступно ≈ " + items.total.size).font(.title2.bold())
                            Text("Низкий риск • " + items.filter { $0.risk == .cache }.total.size +
                                 "   Вручную • " + items.filter { $0.risk != .cache }.total.size)
                                .font(.callout).foregroundStyle(.secondary)
                            ForEach(Array(summary.prefix(3))) { item in
                                Button {
                                    model.navigate(.caches)
                                    model.age = .all
                                    model.query = item.title
                                } label: {
                                    HStack(spacing: 10) {
                                        Glyph(name: item.first.icon, color: item.first.risk == .cache ? .teal : .indigo)
                                        Text(item.title).lineLimit(1)
                                        Spacer(minLength: 5)
                                        Text(item.total.size).foregroundStyle(.secondary).monospacedDigit()
                                    }.contentShape(Rectangle())
                                }.buttonStyle(.plain)
                            }
                        } else if model.cancelled {
                            Placeholder(icon: "stop.circle", title: "Поиск кэшей отменён")
                            Button("Проверить кэши") { model.reload() }
                        } else {
                            Placeholder(icon: "hammer", title: model.busy ? "Считаем размер…" : "Нет результатов",
                                        detail: model.problem ?? (model.busy ? "Проверяем каталоги инструментов" : "Нет доступных для очистки объектов."))
                        }
                    }.frame(maxWidth: .infinity, minHeight: 268, alignment: .topLeading).panel(20)
                    VStack(alignment: .leading, spacing: 15) {
                        Text("Быстрый доступ").font(.title3.bold())
                        shortcut(.applications, .indigo, "Выбрать связанные файлы")
                        Divider()
                        shortcut(.simulators, .teal, "Устройства Xcode")
                        Divider()
                        shortcut(.android, .green, "Устройства и пакеты SDK")
                        Divider()
                        shortcut(.docker, .blue, "Локальные образы")
                    }.frame(maxWidth: .infinity, minHeight: 268, alignment: .topLeading).panel(20)
                }
                Label("Перетащите папку или приложение из Finder в окно DevHarbor", systemImage: "arrow.down.doc")
                    .foregroundStyle(.secondary).padding(.vertical, 3)
            }.padding(1)
        }
    }

    private func metric(_ title: String, _ amount: Int64, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(title).foregroundStyle(.secondary)
            }
            Text(amount.size).font(.system(size: 21, weight: .semibold, design: .rounded))
                .lineLimit(1).minimumScaleFactor(0.7)
        }
    }

    private func shortcut(_ page: Page, _ color: Color, _ detail: String) -> some View {
        Button { model.navigate(page) } label: {
            HStack(spacing: 12) {
                Glyph(name: page.symbol, color: color)
                VStack(alignment: .leading, spacing: 4) {
                    Text(page.rawValue).font(.system(size: 14, weight: .semibold))
                    Text(detail).foregroundStyle(.secondary).font(.callout)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }.frame(height: 47).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}
