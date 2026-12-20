import HarborCore
import SwiftUI

struct AgePicker: View {
    @Binding var selection: AgeFilter

    var body: some View {
        Picker("Давность", selection: $selection) {
            ForEach(AgeFilter.allCases, id: \.self) { range in
                Text(range.rawValue).tag(range)
            }
        }
        .labelsHidden()
        .fixedSize()
        .help("По дате, указанной в строке. Изменение и создание не равны последнему запуску.")
    }
}

extension Optional where Wrapped == Activity {
    var activityLabel: String {
        guard let value = self else { return "Дата неизвестна" }
        let days = value.days(at: Date())
        return value.source.rawValue + " " + (days == 0 ? "сегодня" : "\(days) дн. назад")
    }
    var activityDetail: String {
        guard let value = self else { return "Дата неизвестна" }
        return value.source.rawValue + " • " + value.date.formatted(date: .numeric, time: .shortened)
    }
}
