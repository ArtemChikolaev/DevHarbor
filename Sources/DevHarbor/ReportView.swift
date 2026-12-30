import SwiftUI
import HarborCore

extension CleanupReport.State {
    var label: String {
        switch self {
        case .trash: "Перенесено в Корзину"
        case .removed: "Удалено без возврата"
        case .failed: "Ошибка"
        case .skipped: "Пропущено"
        case .unknown: "Требует проверки"
        }
    }
}

extension CleanupReport {
    // Validation or a confirmed refusal left every file in place. Keep the
    // reason beside the selection. Partial or uncertain moves still need review.
    var inlineFailure: String? {
        guard finished, !stopped, runtimeUUID == nil, !rows.isEmpty,
              rows.allSatisfy({ !$0.permanent && ($0.state == .failed || $0.state == .skipped) }),
              !issues.isEmpty else { return nil }
        return issues.joined(separator: " ")
    }

    var requiresReview: Bool { runtimeUUID != nil || (!success && inlineFailure == nil) }

    var summary: String {
        if pendingRuntime { return "Ожидаем подтверждения Xcode" }
        if success && runtimeUUID != nil { return "\(rows[0].title) • Среда удалена из Xcode" }
        if finished && !stopped && completed == 0 && !rows.contains(where: { $0.state == .unknown }) {
            return "Операция не выполнена • 0 из \(rows.count)"
        }
        let result = !finished ? "Прервано" : stopped ? "Остановлено" : !success ? "Требует проверки" :
            rows.first?.permanent == true ? "Удалено без возврата" : "Перемещено в Корзину"
        return "\(result) • \(completed) из \(rows.count)"
    }

    var runtimeDetails: [String] {
        guard runtimeUUID != nil else { return [] }
        var lines: [String] = []
        if pendingRuntime { lines.append("Позже обновите раздел Xcode или историю. Команда удаления не повторится.") }
        if let date = runtimeCheckedAt { lines.append("Проверено • " + date.formatted()) }
        if let bytes = retainedAssetBytes { lines.append("Системный DMG сохранён macOS • " + bytes.size) }
        if let count = remainingDevices, count > 0 {
            lines.append("Остались симуляторы • \(count)" + (remainingDeviceBytes.map { " • " + $0.size } ?? ""))
        }
        return lines
    }

    var estimate: String {
        if runtimeUUID != nil { return "Размер среды • " + (rows[0].bytes?.size ?? "—") }
        guard rows.first?.permanent == true else { return "В Корзину ≈ " + trashedBytes.size }
        let removed = rows.filter { $0.state == .removed }
        guard !removed.isEmpty, removed.allSatisfy({ $0.bytes != nil }) else { return "Без Корзины" }
        return "Удалено ≈ " + removed.reduce(Int64(0)) { $0 + ($1.bytes ?? 0) }.size
    }

    var details: String {
        var lines = [title, date.formatted(), summary, estimate]
        if let freeDelta {
            lines.append("Изменение свободного места • " + (freeDelta < 0 ? "−" : "+") + Int64(clamping: freeDelta.magnitude).size)
        }
        lines += runtimeDetails
        lines += issues
        for row in rows {
            lines.append([row.state.label, row.category, row.title, row.bytes?.size, row.id, row.reason].compactMap { $0 }.joined(separator: " • "))
        }
        return lines.joined(separator: "\n")
    }
}

struct ReportView: View {
    @Bindable var model: Model
    let report: CleanupReport
    @Environment(\.dismiss) var dismiss
    @State private var copied = false

    var body: some View {
        let issues = Set(report.issues)
        VStack(alignment: .leading, spacing: 12) {
            Text(report.title).font(.title2.bold())
            Text(report.summary).foregroundStyle(report.success ? Color.teal : .orange).font(.headline)
            Text(report.date.formatted() + " • " + report.estimate)
            if let delta = report.freeDelta {
                Text("Изменение свободного места за время операции • " + (delta < 0 ? "−" : "+") + Int64(clamping: delta.magnitude).size)
                Text("Оценка зависит от других процессов, снимков APFS и общих блоков.")
                    .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            List {
                ForEach(report.runtimeDetails, id: \.self) { detail in
                    Text(detail).textSelection(.enabled)
                }
                ForEach(Array(report.issues.enumerated()), id: \.offset) { _, issue in
                    Text(issue).foregroundStyle(.orange).textSelection(.enabled)
                }
                ForEach(report.rows) { row in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(row.title).fontWeight(.semibold)
                            Spacer()
                            Text(report.pendingRuntime ? "Ожидает подтверждения" : row.state.label).foregroundStyle(row.state == .trash || row.state == .removed ? Color.teal : .orange)
                            if let bytes = row.bytes { Text(bytes.size).monospacedDigit() }
                        }
                        if let category = row.category { Text(category).font(.caption).foregroundStyle(.secondary) }
                        Text(row.id).foregroundStyle(.secondary).textSelection(.enabled)
                        if let reason = row.reason, !report.pendingRuntime,
                           !issues.contains(reason), !issues.contains(row.title + " • " + reason) {
                            Text(reason).textSelection(.enabled)
                        }
                    }.padding(.vertical, 6)
                }
            }.listStyle(.plain).panel()
            HStack {
                Button(copied ? "Скопировано" : "Скопировать отчёт") {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(report.details, forType: .string)
                }
                Spacer()
                if report.runtimeUUID != nil {
                    Button("К средам Xcode") {
                        dismiss()
                        model.xcodePane = .runtimes
                        model.navigate(.xcode)
                        model.query = ""
                        model.reload()
                    }
                }
                if model.page != .history && report.completed > 0 {
                    Button("В историю") { dismiss(); model.openHistory(report) }
                }
                Button("Закрыть") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.padding(24).frame(width: 620, height: 510)
    }
}
