import HarborCore
import SwiftUI

/// The preview has its own navigation stack. It cannot change the pending cleanup.
struct ComponentScanner: Measuring {
    let item: Candidate

    func measure(_ root: URL, details: Bool, progress: ProgressSink) throws -> Scan {
        let trash = Trash()
        guard case .trash(let url, let expected) = item.operation,
              root.path == url.path || root.path.hasPrefix(url.path + "/"),
              try trash.identity(url) == expected else {
            throw HarborError("Компонент изменился. Обновите список.")
        }
        let current = try trash.identity(root)
        let scan = try DiskScanner(inspecting: true).measure(root, details: details, progress: progress)
        guard try trash.identity(root) == current, try trash.identity(url) == expected else {
            throw HarborError("Содержимое изменилось. Обновите список.")
        }
        return scan
    }
}

struct ComponentPreview: View {
    let item: Candidate
    @Environment(\.dismiss) private var dismiss
    @State private var disk: DiskSession
    @State private var search = ""

    init(item: Candidate) {
        self.item = item
        _disk = State(initialValue: DiskSession(scanner: ComponentScanner(item: item)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Button { search = ""; disk.back() } label: {
                    Image(systemName: "chevron.left")
                }.disabled(!disk.canGoBack).accessibilityLabel("Назад")
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Text(disk.root?.lastPathComponent ?? item.title)
                        .font(.title2.bold()).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                if let scan = disk.scan { Text(scan.bytes.size).font(.title2.bold()).monospacedDigit() }
                Button { disk.refresh() } label: { Image(systemName: "arrow.clockwise") }
                    .disabled(disk.busy).accessibilityLabel("Обновить содержимое")
            }
            if let url = disk.root {
                HStack {
                    Text(url.path).textSelection(.enabled).lineLimit(2).truncationMode(.middle)
                        .foregroundStyle(.secondary).help(url.path)
                    Spacer()
                    Reveal(url: url)
                }
            }
            Group {
                if disk.busy {
                    ProgressView(disk.progress == 0 ? "Считаем размер…" : "Проверено объектов: \(disk.progress)")
                } else if let problem = disk.problem {
                    Placeholder(icon: "exclamationmark.triangle", title: "Не удалось открыть", detail: problem)
                } else if let scan = disk.scan {
                    if scan.isDirectory {
                        contents(scan)
                    } else {
                        Placeholder(icon: "doc", title: "Отдельный файл",
                                    detail: scan.activity.activityDetail)
                    }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack {
                if let reason = item.blockedReason {
                    Label(reason, systemImage: "lock.fill").foregroundStyle(.orange)
                } else if let scan = disk.scan, disk.root == item.url, scan.bytes != item.bytes {
                    Label("Размер изменился. Обновите список.", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                } else {
                    Text("Только просмотр • выбор для удаления не меняется").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Закрыть") { dismiss() }.keyboardShortcut(.cancelAction).controlSize(.large)
            }
        }
        .padding(22).frame(width: 650, height: 480)
        .onAppear { if let url = item.url { disk.analyze(url, newRoot: true) } }
        .onDisappear { disk.stop() }
    }

    private func contents(_ scan: Scan) -> some View {
        let entries = search.isEmpty ? scan.children : scan.children.filter {
            $0.url.lastPathComponent.localizedCaseInsensitiveContains(search)
        }
        return VStack(spacing: 10) {
            HStack {
                TextField("Поиск в текущей папке", text: $search).textFieldStyle(.roundedBorder)
                Text("Объектов: \(entries.count)").foregroundStyle(.secondary)
                if scan.skipped > 0 { Text("Пропущено: \(scan.skipped)").foregroundStyle(.orange) }
            }
            if entries.isEmpty {
                Placeholder(icon: "folder", title: search.isEmpty ? "Нет доступных файлов" : "Нет совпадений")
            } else {
                List(entries) { entry in
                    HStack(spacing: 10) {
                        Button {
                            search = ""
                            disk.analyze(entry.url)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: entry.folder ? "folder.fill" : "doc")
                                    .foregroundStyle(entry.folder ? Color.cyan : .secondary).frame(width: 20)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(entry.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                                    Text(entry.activity.activityLabel).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(entry.bytes.size).monospacedDigit()
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).help(entry.url.path)
                        Reveal(url: entry.url)
                    }.padding(.vertical, 4)
                }.listStyle(.inset).id(disk.root)
            }
        }
    }
}
