import SwiftUI
import HarborCore

extension Int64 {
    var signedSize: String { self == 0 ? size : (self > 0 ? "+" : "−") + Int64(clamping: magnitude).size }
}

struct ChangesView: View {
    @Bindable var model: Model
    @State private var older: UUID?
    @State private var newer: UUID?
    @State private var removing: StorageSnapshot?
    @State private var files = false
    @State private var kind: StorageSnapshot.Change.Kind?
    @State private var query = ""

    var body: some View {
        let snapshots = model.analytics.history.snapshots
        let paths = Set(snapshots.map(\.root)).sorted()
        let root = model.comparisonRoot.flatMap { paths.contains($0) ? $0 : nil } ?? snapshots.first?.root
        VStack(alignment: .leading, spacing: 12) {
            if let root {
                let group = snapshots.filter { $0.root == root }
                HStack {
                    Picker("Папка", selection: Binding(get: { root }, set: { model.comparisonRoot = $0 })) {
                        ForEach(paths, id: \.self) { path in
                            Text(URL(filePath: path).shortPath).lineLimit(1).truncationMode(.middle).tag(path)
                        }
                    }.help(root)
                    Button("Новый снимок") { model.analytics.rescan(root) }
                        .disabled(model.analytics.saving)
                    Menu {
                        ForEach(group) { item in
                            Button("Удалить • " + label(item)) { removing = item }
                        }
                    } label: { Image(systemName: "ellipsis.circle") }
                        .fixedSize().accessibilityLabel("Управление снимками")
                }.onChange(of: root) { reset() }
                if let task = model.analytics.rescanTask {
                    HStack {
                        ProgressView("Измеряем папку…").controlSize(.small)
                        Button("Отменить") { task.cancel() }
                    }
                }
                if let end = group.dropLast().first(where: { $0.id == newer }) ?? group.first,
                   let start = group.first(where: { $0.id == older && $0.date < end.date }) ??
                    group.first(where: { $0.date < end.date }) {
                    HStack {
                        Picker("Было", selection: Binding(get: { start.id }, set: { older = $0 })) {
                            ForEach(group.filter { $0.date < end.date }) { Text(label($0)).tag($0.id) }
                        }
                        Picker("Стало", selection: Binding(get: { end.id }, set: { newer = $0 })) {
                            ForEach(Array(group.dropLast())) { Text(label($0)).tag($0.id) }
                        }
                    }
                    comparison(start, end)
                } else if let single = group.first {
                    Placeholder(icon: "clock.arrow.circlepath", title: "Сохранён первый снимок • \(single.bytes.size)",
                                detail: "После изменений нажмите «Новый снимок», чтобы сравнить эту папку с замером от \(label(single)).")
                }
                HStack {
                    Text("Снимков • \(group.count)  ·  Срок хранения • \(model.analytics.options.retention) дн.")
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("Настройки") { model.navigate(.settings) }.buttonStyle(.link)
                }
                .onChange(of: group.first?.id) { reset() }
            } else {
                Placeholder(icon: "chart.line.uptrend.xyaxis", title: "Сохраните первый снимок",
                            detail: "В «Анализе диска» выберите папку и нажмите «Сохранить снимок». Позже здесь можно сравнить её с новым замером.")
                HStack {
                    Spacer()
                    Button("Открыть анализ диска") { model.navigate(.disk) }.buttonStyle(.borderedProminent)
                    Spacer()
                }
            }
        }.alert("Удалить снимок?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                 presenting: removing) { snapshot in
            Button("Отмена", role: .cancel) {}
            Button("Удалить", role: .destructive) {
                Task { await model.analytics.update(.remove(snapshot.id)) }
            }
        } message: { _ in Text("Файлы на диске останутся без изменений.") }
    }

    private func reset() { older = nil; newer = nil; kind = nil; query = "" }

    private func label(_ snapshot: StorageSnapshot) -> String {
        snapshot.date.formatted(date: .numeric, time: .standard) + " • " + snapshot.bytes.size
    }

    @ViewBuilder private func comparison(_ old: StorageSnapshot, _ new: StorageSnapshot) -> some View {
        let delta = new.bytes - old.bytes
        HStack {
            VStack(alignment: .leading) {
                Text("Изменение размера папки").foregroundStyle(.secondary)
                Text(delta.signedSize).font(.title.bold()).foregroundStyle(delta > 0 ? Color.orange : .teal)
            }
            Spacer()
            Picker("Показать", selection: $files) {
                Text("Содержимое").tag(false)
                Text("Топ-50 файлов").tag(true)
            }.labelsHidden().pickerStyle(.segmented).fixedSize()
        }.panel(14)
        if old.skipped + new.skipped > 0 || old.truncated || new.truncated {
            Label("Данные неполные. Оценка по доступным файлам, сохранено до 2 048 строк на папку.",
                  systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
        }
        HStack {
            TextField("Поиск по пути", text: $query).textFieldStyle(.roundedBorder)
            Picker("Изменение", selection: $kind) {
                Text("Все изменения").tag(StorageSnapshot.Change.Kind?.none)
                ForEach(StorageSnapshot.Change.Kind.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
            }.labelsHidden().fixedSize()
        }
        let rows = new.changes(since: old, files: files).filter {
            (kind == nil || kind == $0.kind) && (query.isEmpty || $0.id.localizedCaseInsensitiveContains(query))
        }
        if rows.isEmpty {
            Placeholder(icon: "equal.circle", title: "Нет изменений по выбранным условиям")
        } else {
            List(rows) { row in
                let url = URL(filePath: row.id)
                HStack(spacing: 10) {
                    Image(systemName: row.folder ? "folder.fill" : "doc.fill").foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(url.lastPathComponent).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                        let before = row.before?.size ?? "—"
                        let after = row.after?.size ?? "—"
                        Text("\(before) → \(after)  ·  \(url.shortPath)")
                            .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    Text(row.kind.rawValue).font(.callout).foregroundStyle(.secondary)
                    Text(row.delta?.signedSize ?? "—").monospacedDigit().fontWeight(.medium)
                        .foregroundStyle((row.delta ?? 0) > 0 ? Color.orange : .secondary)
                    if row.after != nil {
                        Button { model.findOnDisk(url) } label: { Image(systemName: "sparkles") }
                            .accessibilityLabel("Найти в очистке • " + url.lastPathComponent)
                            .buttonStyle(.borderless).help("Проверить в умной очистке")
                        Reveal(url: url)
                    }
                }.padding(.vertical, 5).help(row.id)
            }.listStyle(.plain).panel()
        }
        if files {
            Text("Отсутствие в топ-50 не означает удаление. Размеры файлов уже входят в размер папки.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

extension Analytics {
    func rescan(_ path: String) {
        guard !saving else { return }
        saving = true
        rescanTask = Task {
            defer { saving = false; rescanTask = nil }
            do {
                let snapshot = try await ScanQueue.shared.run {
                    let root = URL(filePath: path)
                    let scan = try DiskScanner().measure(root)
                    guard scan.isDirectory else { throw HarborError("Папка недоступна.") }
                    return StorageSnapshot(root: root, scan: scan)
                }
                try Task.checkCancellation()
                await update(.add(snapshot))
            } catch {
                if !Task.isCancelled { issue = "Снимок не сохранён. " + error.localizedDescription }
            }
        }
    }
}
