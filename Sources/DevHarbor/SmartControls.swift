import SwiftUI
import HarborCore

enum SmartFilter: String, CaseIterable {
    case all = "Все"
    case safe = "Низкий риск"
    case manual = "Проверить"
    case blocked = "Заблокировано"

    func includes(_ item: Candidate) -> Bool {
        switch self {
        case .all: true
        case .safe: item.safeForJunkSelection
        case .manual: item.blockedReason == nil && !item.safeForJunkSelection
        case .blocked: item.blockedReason != nil
        }
    }
}

struct ProjectControls: View {
    @Bindable var model: Model

    var body: some View {
        HStack {
            if model.page == .junk {
                Toggle("Загрузки", isOn: $model.includeDownloads)
                    .onChange(of: model.includeDownloads) { model.selected = [] }
                Toggle("Скрыть за 7 дней", isOn: $model.hideRecent)
            } else {
                Text("Папки проектов").font(.headline)
            }
            Spacer()
            if !model.projectFolders.isEmpty {
                Menu("Папки • \(model.projectFolders.count)") {
                    ForEach(model.projectFolders, id: \.path) { root in
                        Menu(root.shortPath) {
                            Button("Показать в Finder") { NSWorkspace.shared.activateFileViewerSelecting([root]) }
                            Button("Исключить из очистки") { model.changeRule(.file(root)) }
                            Button("Убрать из поиска") { model.updateProjects(model.projectFolders.filter { $0 != root }) }
                        }
                    }
                }.fixedSize()
            }
            Button("Добавить проекты…") { model.chooseProjects() }
        }
        if model.page == .junk && !model.busy && !model.scopeChanged {
            HStack {
                Menu {
                    Button("Без профиля") { model.applyProfile(nil) }
                    ForEach(model.analytics.options.profiles) { profile in
                        Button(profile.name) { model.applyProfile(profile) }
                    }
                    Divider()
                    Button("Профили очистки…") { model.navigate(.profiles) }
                } label: {
                    Text(model.activeProfile?.name ?? "Без профиля").lineLimit(1)
                }.frame(maxWidth: 180).help(model.activeProfile?.description ?? "Профили очистки")
                if model.activeProfile != nil {
                    Button { model.applyProfile(nil) } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless).accessibilityLabel("Сбросить профиль")
                }
                Spacer()
                Picker("Уровень риска", selection: $model.smartFilter) {
                    ForEach(SmartFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden()
            }
        }
    }
}

struct SmartHeader: View {
    let title: String
    let items: [Candidate]
    @Binding var expanded: Set<String>
    let selected: Set<String>

    var body: some View {
        let open = expanded.contains(title)
        let blocked = items.filter { $0.blockedReason != nil }.count
        let separate = items.first?.url == nil
        Button {
            if !expanded.insert(title).inserted { expanded.remove(title) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: open ? "chevron.down" : "chevron.right").frame(width: 14)
                Glyph(name: items.first?.icon ?? "folder", color: separate ? .indigo : .blue)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline).lineLimit(1).truncationMode(.middle)
                    HStack {
                        Text(separate ? "Отдельное подтверждение" : "Выбрано \(items.filter { selected.contains($0.id) }.count)")
                        Text("Объектов • \(items.count)")
                        if blocked > 0 { Label("\(blocked)", systemImage: "lock.fill").foregroundStyle(.orange) }
                    }.font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Text(items.contains { $0.bytes != nil } ? items.total.size : "—").fontWeight(.semibold)
            }.padding(.vertical, 11).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

struct ManagedLink: View {
    let model: Model
    let item: Candidate
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title).fontWeight(.medium).lineLimit(1)
                Text(item.subtitle).lineLimit(1).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if let reason = item.blockedReason { Text(reason).foregroundStyle(.orange).font(.callout) }
            if let size = item.bytes { Text(size.size).monospacedDigit() }
            Button("Открыть") {
                Task { @MainActor in
                    guard model.page == .junk && !model.changing else { return }
                    model.openResource(item)
                }
            }
                .accessibilityLabel("Открыть • " + item.title)
        }.padding(.vertical, 9)
    }
}

extension Candidate {
    var projectHint: String {
        switch url?.lastPathComponent {
        case "node_modules": "Повторно установите зависимости менеджером пакетов проекта"
        case ".build": "Восстановится при следующей сборке Swift"
        case "target": "Пересоберите проект через Cargo или Maven"
        default: "Потребуется повторная сборка проекта"
        }
    }
}
