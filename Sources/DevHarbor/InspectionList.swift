import SwiftUI
import HarborCore

struct InspectionList: View {
    @Bindable var model: Model
    @State private var preview: Candidate?
    @State private var pending: Candidate?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField("Поиск по названию или пути", text: $model.query).textFieldStyle(.roundedBorder)
                if model.page == .startup {
                    Button("Объекты входа в macOS") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
            if !model.findings.notes.isEmpty {
                Text(model.findings.notes.joined(separator: "\n")).foregroundStyle(.secondary).textSelection(.enabled)
            }
            let items = model.findings.items.filter {
                model.query.isEmpty || $0.id.localizedCaseInsensitiveContains(model.query) || $0.title.localizedCaseInsensitiveContains(model.query) || $0.subtitle.localizedCaseInsensitiveContains(model.query)
            }
            if model.busy { ProgressView() }
            else if items.isEmpty {
                Placeholder(icon: model.page.symbol, title: model.problem ?? "Совпадений нет")
            } else {
                List(items) { item in
                    HStack {
                        Button { preview = item } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.title).fontWeight(.medium)
                                Text(item.subtitle).lineLimit(1).truncationMode(.middle).help(item.subtitle)
                                Text(item.id).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                                Text(item.activity.activityLabel).font(.caption)
                            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        if let agent = item.agent {
                            Toggle(agent.enabled ? "Включён" : "Выключен", isOn: Binding(
                                get: { agent.enabled }, set: { _ in pending = item }
                            )).toggleStyle(.switch).fixedSize()
                                .accessibilityLabel("Автозапуск • " + agent.label)
                        } else {
                            Text(item.id.hasPrefix("/Library/") ? "Общая служба" : "Только просмотр")
                                .font(.callout).foregroundStyle(.secondary)
                                .help("Переключение доступно для проверенных агентов текущего пользователя.")
                        }
                        if let url = item.url { Reveal(url: url) }
                    }.padding(.vertical, 6)
                }.listStyle(.plain).panel()
            }
        }
        .alert(item: $pending) { item in
            let action = item.agent?.enabled == true ? "Выключить" : "Включить"
            return Alert(title: Text(action + " автозапуск?"),
                         message: Text("\(item.title)\n\(item.subtitle)\n\nИзменится разрешение на загрузку агента при следующем входе. Текущий процесс продолжит работу. Файлы останутся на месте."),
                         primaryButton: .default(Text(action)) { model.toggleStartup(item) },
                         secondaryButton: .cancel(Text("Отмена")))
        }
        .sheet(item: $preview) { ComponentPreview(item: $0) }
    }
}
