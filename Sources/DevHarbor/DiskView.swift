import HarborCore
import SwiftUI

struct DiskView: View {
    @Bindable var model: Model
    private let colors: [Color] = [.blue, .teal, .indigo, .orange, .purple, .pink, .mint, .cyan]
    private let dataVolume = URL(filePath: "/System/Volumes/Data")

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Button { model.analyze(dataVolume, newRoot: true) } label: {
                    Label("Диск Mac", systemImage: "internaldrive")
                }.help("Том данных macOS")
                Button { model.analyze(.homeDirectory, newRoot: true) } label: {
                    Label("Домашняя папка", systemImage: "house")
                }
                Spacer()
                Button { model.chooseFolder() } label: {
                    Label("Выбрать папку…", systemImage: "folder")
                }.buttonStyle(.borderedProminent)
            }.controlSize(.large)
            if let root = model.disk.root {
                HStack {
                    Button { model.disk.back() } label: { Image(systemName: "chevron.left") }
                        .disabled(!model.disk.canGoBack).help("Назад")
                    Text(root.shortPath).lineLimit(1).truncationMode(.middle).fontWeight(.medium)
                    Reveal(url: root)
                    Spacer()
                    if model.disk.stale {
                        Label("Данные устарели", systemImage: "clock.arrow.circlepath").foregroundStyle(.orange)
                            .help("После очистки или возврата файлов нажмите «Обновить».")
                    }
                    if root.path == dataVolume.path, model.volume.capacity > 0 {
                        Text("Занято \(model.volume.used.size) из \(model.volume.capacity.size)")
                            .font(.headline).help("Занято на диске Mac по данным macOS, включая системный том.")
                    } else if let scan = model.disk.scan {
                        Text(scan.bytes.size).font(.title2.bold())
                    }
                }
            }
            if model.busy {
                Placeholder(icon: "chart.pie", title: "Сканирование…", detail: "Обработано объектов: \(model.disk.progress)")
            } else if model.disk.cancelled {
                Placeholder(icon: "stop.circle", title: "Сканирование остановлено",
                            detail: "Нажмите «Обновить», чтобы запустить новый анализ.")
            } else if let problem = model.problem {
                Placeholder(icon: "exclamationmark.triangle", title: "Не удалось прочитать папку", detail: problem)
            } else if let scan = model.disk.scan {
                contents(scan)
            } else {
                Placeholder(icon: "folder.badge.plus", title: "Выберите, что просканировать",
                            detail: "Можно перетащить папку в это окно. Анализ не меняет файлы. Сканирование всего тома данных может занять несколько минут.")
            }
        }
    }

    private func contents(_ scan: Scan) -> some View {
        @Bindable var disk = model.disk
        let entries = (model.disk.largest ? scan.largest : scan.children).filter { model.age.matches($0.activity) }
        return VStack(spacing: 14) {
            if disk.root?.path == dataVolume.path || scan.duplicateClones > 0 {
                HStack {
                    Text("По доступным файлам ≈ \(scan.bytes.size)").fontWeight(.medium)
                    Spacer()
                    if scan.duplicateClones > 0 {
                        Label("Повторных копий APFS: \(scan.duplicateClones)", systemImage: "doc.on.doc")
                    }
                }.font(.callout).foregroundStyle(.secondary)
                    .help("Доли рассчитаны по доступным файлам. Полные клоны учтены один раз в пределах сканирования. Частично общие блоки, снимки и системные данные влияют на точность.")
            }
            if !model.disk.largest && scan.bytes > 0 {
                GeometryReader { geo in
                    HStack(spacing: 0) {
                        ForEach(Array(entries.prefix(colors.count).enumerated()), id: \.element.id) { index, item in
                            let width = geo.size.width * Double(item.bytes) / Double(scan.bytes)
                            Rectangle().fill(colors[index]).frame(width: width)
                                .help("\(item.url.lastPathComponent) • \(item.bytes.size)")
                                .onTapGesture { open(item) }
                        }
                        Rectangle().fill(.quaternary)
                    }
                }.frame(height: 27).clipShape(RoundedRectangle(cornerRadius: 8))
            }
            HStack {
                Picker("Режим", selection: $disk.largest) {
                    Text("Содержимое").tag(false)
                    Text("Топ-50 файлов").tag(true)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                AgePicker(selection: $model.age)
                Spacer()
                Text("Объектов: \(max(0, scan.count - 1))").foregroundStyle(.secondary)
                if scan.skipped > 0 {
                    Label("Пропущено: \(scan.skipped)", systemImage: "lock.fill").foregroundStyle(.orange)
                        .help("Нет доступа к части файлов. Размер указан по доступным данным.")
                }
            }
            if model.age != .all && !entries.isEmpty {
                Text("Под фильтром • \(entries.count) из \(model.disk.largest ? scan.largest.count : scan.children.count). Доли рассчитаны от всего каталога.")
                    .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
            if entries.isEmpty {
                Placeholder(icon: "folder", title: model.age == .all ? "Нет доступных файлов" :
                    (model.disk.largest ? "В топ-50 нет файлов с таким сроком" : "Нет объектов с таким сроком"))
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(entries.indices, id: \.self) { i in
                            let entry = entries[i]
                            let ratio = Double(entry.bytes) / Double(max(1, scan.bytes))
                            HStack(spacing: 12) {
                                Circle().fill(!model.disk.largest && i < colors.count ? colors[i] : Color.secondary.opacity(0.35))
                                    .frame(width: 9, height: 9)
                                Button { open(entry) } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: entry.folder ? "folder.fill" : "doc.fill")
                                            .font(.title2).foregroundStyle(entry.folder ? Color.cyan : .secondary)
                                        VStack(alignment: .leading) {
                                            Text(entry.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                                            if model.disk.largest {
                                                Text(entry.url.deletingLastPathComponent().shortPath)
                                                    .lineLimit(1).truncationMode(.middle).font(.caption).foregroundStyle(.secondary)
                                            }
                                        }
                                        Spacer()
                                        Text(entry.activity.activityLabel).font(.callout).foregroundStyle(.secondary)
                                            .help(entry.activity.activityDetail)
                                        Text(ratio.formatted(.percent.precision(.fractionLength(1))))
                                            .foregroundStyle(.secondary)
                                        Text(entry.bytes.size).fontWeight(.medium).frame(width: 105, alignment: .trailing)
                                        Image(systemName: "chevron.right").opacity(entry.folder ? 0.45 : 0)
                                    }.contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                Button { model.findOnDisk(entry.url) } label: { Image(systemName: "sparkles") }
                                    .buttonStyle(.borderless).help("Найти в умной очистке")
                                    .accessibilityLabel("Найти в очистке • " + entry.url.lastPathComponent)
                                Reveal(url: entry.url)
                            }.monospacedDigit().frame(height: 51).help(entry.url.path)
                            Divider()
                        }
                    }.padding(.horizontal, 16)
                }.panel().id(model.disk.largest)
            }
        }
    }

    private func open(_ item: Entry) {
        if item.folder { model.analyze(item.url) }
        else { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
    }
}
