import SwiftUI
import HarborCore

struct ProfilesView: View {
    @Bindable var model: Model
    @State private var editing: CleanupProfile?
    @State private var removing: CleanupProfile?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Профиль фильтрует результаты общей проверки. Выбор и удаление остаются за вами.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Создать профиль…") {
                    editing = CleanupProfile(name: "", categories: [.junk])
                }.buttonStyle(.borderedProminent)
            }
            List {
                ForEach(model.analytics.options.profiles) { profile in
                    HStack(spacing: 12) {
                        Glyph(name: "slider.horizontal.3", color: .indigo)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(profile.name).font(.headline).lineLimit(1)
                            Text(profile.description).font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        Button("Применить") { model.applyProfile(profile) }
                            .accessibilityLabel("Применить • " + profile.name)
                        Button { editing = profile } label: { Image(systemName: "pencil") }
                            .accessibilityLabel("Изменить • " + profile.name)
                        Button { removing = profile } label: { Image(systemName: "trash") }
                            .accessibilityLabel("Удалить профиль • " + profile.name)
                    }.padding(.vertical, 9)
                }
            }.listStyle(.plain).buttonStyle(.borderless).panel()
            Button("Вернуть недостающие шаблоны") {
                let names = Set(model.analytics.options.profiles.map(\.name))
                for var template in CleanupProfile.presets where !names.contains(template.name) {
                    if model.analytics.options.profiles.contains(where: { $0.id == template.id }) {
                        template.id = UUID()
                    }
                    model.saveProfile(template)
                }
            }.buttonStyle(.link)
        }
        .sheet(item: $editing) { profile in ProfileEditor(model: model, draft: profile) }
        .alert("Удалить профиль?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
               presenting: removing) { profile in
            Button("Отмена", role: .cancel) {}
            Button("Удалить", role: .destructive) {
                if model.activeProfile?.id == profile.id { model.activeProfile = nil; model.selected = [] }
                model.analytics.options.profiles.removeAll { $0.id == profile.id }
            }
        } message: { _ in Text("Файлы на диске останутся без изменений.") }
    }
}

private struct ProfileEditor: View {
    let model: Model
    @State var draft: CleanupProfile
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let duplicate = model.analytics.options.profiles.contains {
            $0.id != draft.id && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame
        }
        VStack(alignment: .leading, spacing: 14) {
            Text("Профиль очистки").font(.title2.bold())
            TextField("Название", text: $draft.name).textFieldStyle(.roundedBorder)
            if duplicate { Text("Такое имя уже занято").foregroundStyle(.orange) }
            LazyVGrid(columns: [.init(alignment: .leading), .init(alignment: .leading)], spacing: 10) {
                ForEach(ProfileCategory.allCases, id: \.self) { category in
                    Toggle(category.rawValue, isOn: Binding(get: { draft.categories.contains(category) }, set: {
                        if $0 { draft.categories.insert(category) } else { draft.categories.remove(category) }
                    }))
                }
            }
            Divider()
            Toggle("Только объекты с низким риском", isOn: $draft.onlySafe)
            HStack {
                Picker("Давность", selection: $draft.minimumDays) {
                    Text("Любая").tag(0)
                    ForEach([1, 7, 14, 30, 60, 90, 180], id: \.self) { Text("От \($0) дн.").tag($0) }
                }
                Picker("Размер", selection: $draft.minimumMB) {
                    Text("Любой").tag(0)
                    ForEach([1, 10, 50, 100, 500, 1000, 5000], id: \.self) { Text("От \($0) МБ").tag($0) }
                }
            }
            Text("При заданном пороге объекты без соответствующих данных скрыты. Общие исключения действуют всегда.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button("Исключить из профиля…") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true
                panel.allowsMultipleSelection = true
                if panel.runModal() == .OK {
                    for url in panel.urls {
                        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
                        if !draft.excludedPaths.contains(path) { draft.excludedPaths.append(path) }
                    }
                }
            }
            if !draft.excludedPaths.isEmpty {
                ScrollView {
                    ForEach(draft.excludedPaths, id: \.self) { path in
                        HStack {
                            Text(path).lineLimit(1).truncationMode(.middle).help(path)
                            Spacer()
                            Button("Убрать") { draft.excludedPaths.removeAll { $0 == path } }
                        }
                    }
                }.frame(height: 65)
            }
            HStack {
                Spacer()
                Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Сохранить") {
                    draft.name = name
                    model.saveProfile(draft)
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(name.isEmpty || duplicate || draft.categories.isEmpty)
            }
        }.padding(24).frame(width: 530)
    }
}
