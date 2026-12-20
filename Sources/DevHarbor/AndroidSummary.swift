import HarborCore
import SwiftUI

struct AndroidSummary: View {
    let items: [Candidate]
    @State private var showHelp = false

    var body: some View {
        let devices = items.filter { if case .android = $0.operation { true } else { false } }
        HStack(spacing: 16) {
            Label("Устройства \(devices.total.size)", systemImage: "smartphone")
            Label("Из них снимки " + devices.reduce(Int64(0)) { $0 + ($1.snapshotBytes ?? 0) }.size, systemImage: "camera")
            Label("Пакеты SDK \((items.total - devices.total).size)", systemImage: "shippingbox")
            Spacer()
            Button("Снимки и сброс…") { showHelp = true }
                .popover(isPresented: $showHelp) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Как освободить место в AVD").font(.headline)
                        Text("Чтобы удалить отдельные снимки, откройте Snapshots в эмуляторе и выберите нужный снимок.")
                        Text("Для сброса выключите эмулятор. В Android Studio откройте Device Manager и выберите Wipe Data в меню устройства. Данные устройства будут удалены безвозвратно.")
                        Text("После изменений нажмите «Обновить».").foregroundStyle(.secondary)
                        Button("Открыть Android Studio") {
                            NSWorkspace.shared.open(URL(filePath: "/Applications/Android Studio.app"))
                            showHelp = false
                        }
                    }.frame(width: 350).padding(18)
                }
        }.font(.callout)
    }
}

enum AndroidPane: String, CaseIterable {
    case all = "Все"
    case devices = "AVD"
    case images = "Образы"
    case unused = "Без привязки к AVD"
    case sdk = "Другие пакеты SDK"

    func includes(_ item: Candidate) -> Bool {
        let image = item.id.hasPrefix("sdk:system-images;")
        switch self {
        case .all: return true
        case .devices: return item.id.hasPrefix("avd:")
        case .images: return image
        case .unused: return image && item.sdkUsers.isEmpty && item.blockedReason == nil
        case .sdk: return item.id.hasPrefix("sdk:") && !image
        }
    }
}
