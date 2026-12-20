import SwiftUI
import HarborCore

struct ResourceDetails: View {
    @Bindable var model: Model
    let item: Candidate
    @Environment(\.dismiss) var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Glyph(name: item.icon)
                Text(item.title).font(.title2.bold()).lineLimit(2)
                Spacer()
                if let size = item.bytes { Text(size.size).font(.headline) }
            }
            if let reason = item.blockedReason {
                Label(reason, systemImage: "lock.fill").foregroundStyle(.orange)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(item.subtitle).font(.headline)
                    Text(item.id).font(.callout.monospaced()).textSelection(.enabled)
                    Text(item.activity.activityDetail).foregroundStyle(.secondary)
                    Divider()
                    switch item.operation {
                    case .image:
                        if let info = item.dockerInfo {
                            LabeledContent("Уникальные данные", value: info.unique)
                            LabeledContent("Общие слои", value: info.shared)
                            LabeledContent("Связанные контейнеры", value: String(info.containers))
                            LabeledContent("Теги", value: String(info.tags))
                            if info.tags > 1 { Text("Проверьте теги в Docker. Принудительное удаление отключено.") }
                            if info.containers > 0 { Text("Образ нужен контейнерам, в том числе остановленным.") }
                        } else { Text("Проверьте связи и размеры командой docker system df -v.") }
                    case .runtime(let target):
                        LabeledContent("Связанные устройства", value: String(target.deviceIDs.count))
                    case .simulator:
                        Text("Удаление устройства затрагивает его данные. Сама среда выполнения останется в Xcode.")
                    case .android(let name):
                        LabeledContent("Данные", value: item.dataBytes?.size ?? "—")
                        LabeledContent("Снимки", value: item.snapshotBytes?.size ?? "—")
                        ForEach(Array(Set(item.imagePaths)).sorted(), id: \.self) { Text($0).textSelection(.enabled) }
                        let related = model.findings.items.filter { $0.sdkUsers.contains(name) }
                        ForEach(related) { image in
                            Button("Показать образ • " + image.title) { navigate(image) }
                        }
                    case .sdk:
                        LabeledContent("Версия SDK", value: item.sdkVersion ?? "—")
                        if item.id.hasPrefix("sdk:system-images;") && item.sdkUsers.isEmpty {
                            Text(item.blockedReason == nil ? "В проверенных AVD связей нет." : "Связи могут быть неполными.")
                        }
                        ForEach(item.sdkUsers, id: \.self) { name in
                            if let device = model.findings.items.first(where: { $0.id == "avd:" + name }) {
                                Button("Показать AVD • " + device.title) { navigate(device) }
                            } else { Text("AVD • " + name) }
                        }
                        Text("Пакет может требоваться проектам. Проверьте конфигурацию сборки перед удалением.")
                    case .trash: EmptyView()
                    }
                    ForEach(item.managedPaths, id: \.self) { url in
                        HStack {
                            Text(url.shortPath).font(.callout).textSelection(.enabled)
                            Spacer()
                            Reveal(url: url)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
            }.panel()
            HStack {
                Text("Только просмотр").foregroundStyle(.secondary)
                Spacer()
                Button("Закрыть") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.frame(width: 520, height: 390).padding(24)
    }

    private func navigate(_ target: Candidate) {
        dismiss()
        model.androidPane = .all
        model.age = .all
        model.query = target.id
    }
}
