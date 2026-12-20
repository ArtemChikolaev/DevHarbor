import HarborCore
import SwiftUI

struct AndroidSummary: View {
    let items: [Candidate]
    @State private var showHelp = false

    var body: some View {
        let devices = items.filter { if case .android = $0.operation { true } else { false } }
        HStack(spacing: 16) {
            Label("Устройства \(devices.total.size)", systemImage: "smartphone")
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
