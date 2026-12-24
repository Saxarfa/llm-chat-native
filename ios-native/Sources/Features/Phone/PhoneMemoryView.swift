import SwiftUI

/// «Память iPhone»: пределы телефона, сколько занимает загруженная модель и проверка скорости.
struct PhoneMemoryView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var now = PhoneMemorySample()

    private var phone: PhoneModels { model.phone }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                SectionCaption(text: "Пределы")
                SettingsCard {
                    ValueRow(title: "Приложению", value: size(now.limit))
                    CardDivider()
                    ValueRow(title: "Видеочипу", value: size(now.metalLimit))
                    CardDivider()
                    ValueRow(title: "Увеличенный предел", value: increased)
                }
                SectionCaption(text: "Сейчас")
                SettingsCard {
                    ValueRow(title: "Занято приложением", value: size(now.footprint))
                    CardDivider()
                    ValueRow(title: "Свободно приложению", value: size(now.available))
                    CardDivider()
                    ValueRow(title: "Занято на видеочипе", value: size(now.metal))
                    CardDivider()
                    ValueRow(title: "Нагрев", value: heat)
                }
                ForEach(measured) { item in
                    if let measure = phone.measures[item.file] {
                        SectionCaption(text: "\(model.phoneTitle(of: item)) · \(measure.context / 1024)K · \(measure.cache)")
                        SettingsCard {
                            measureRow("До загрузки", measure.before)
                            CardDivider()
                            measureRow("После загрузки", measure.loaded)
                            if let answered = measure.answered {
                                CardDivider()
                                measureRow("После первого ответа", answered)
                            }
                        }
                    }
                }
                SectionCaption(text: "Проверить на этом iPhone")
                SettingsCard {
                    ForEach(Array(phone.installed.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { CardDivider() }
                        benchRow(item)
                    }
                }
            }
            .padding(.horizontal, RowMetrics.cardInset)
            .padding(.bottom, 32)
        }
        .background(Theme.sheet)
        .safeAreaInset(edge: .top, spacing: 0) {
            SheetBar(title: "Память iPhone", symbol: "chevron.left", label: "Назад", action: { dismiss() })
        }
        .toolbar(.hidden, for: .navigationBar)
        .accessibilityIdentifier("phone.memory")
        .task {
            // Раз в секунду: видно, как память занимается при загрузке и ответе.
            while !Task.isCancelled {
                now = model.preview == nil ? PhoneMemoryProbe.sample() : PreviewScene.phoneMeasure.answered ?? PhoneMemorySample()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var measured: [PhoneModel] { phone.installed.filter { phone.measures[$0.file] != nil } }

    private var increased: String {
        switch model.preview == nil ? PhoneMemoryProbe.increasedLimit : true {
        case true?: return "Есть"
        case false?: return "Нет"
        case nil: return "Неизвестно"
        }
    }

    private var heat: String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "Нет"
        case .fair: return "Слабый"
        case .serious: return "Сильный"
        case .critical: return "Предельный"
        @unknown default: return "—"
        }
    }

    private func size(_ bytes: Int64) -> String { bytes > 0 ? PhoneMemory.gigabytes(bytes) : "—" }

    private func measureRow(_ title: String, _ sample: PhoneMemorySample) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.system(size: RowMetrics.text))
                .foregroundStyle(Theme.ink)
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text("приложение \(size(sample.footprint))")
                Text("видеочип \(size(sample.metal))")
            }
            .font(.system(size: TextSize.caption).monospacedDigit())
            .foregroundStyle(Theme.muted)
        }
        .padding(.horizontal, RowMetrics.plainLeading)
        .frame(minHeight: 56)
    }

    private func benchRow(_ item: PhoneModel) -> some View {
        let bench = phone.benches[item.file]
        let checking = phone.checking == item.file
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(model.phoneTitle(of: item))
                    .font(.system(size: TextSize.body))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                if let bench {
                    Text("чтение \(Int(bench.readPerSecond.rounded())) · ответ \(Self.rate(bench.answerPerSecond)) ток/с")
                    Text("загрузка \(Self.rate(bench.loadSeconds)) с · осталось \(size(bench.left))")
                } else if let quant = item.quant {
                    Text(quant)
                }
            }
            .font(.system(size: TextSize.caption).monospacedDigit())
            .foregroundStyle(Theme.subtle)
            Spacer(minLength: 8)
            if checking {
                ProgressView().controlSize(.small).tint(Theme.muted)
                    .frame(width: 44, height: 44)
            } else {
                Button(bench == nil ? "Проверить" : "Ещё раз") {
                    Haptics.tap()
                    Task { await phone.check(item.file) }
                }
                .buttonStyle(PillButtonStyle(fill: Theme.fillActive))
                .disabled(phone.checking != nil || phone.generating)
            }
        }
        .padding(.leading, RowMetrics.plainLeading)
        .padding(.trailing, 14)
        .padding(.vertical, 10)
        .frame(minHeight: 60)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("phone.bench")
    }

    static func rate(_ value: Double) -> String {
        value >= 100 ? String(Int(value.rounded())) : String(format: "%.1f", value).replacingOccurrences(of: ".", with: ",")
    }
}
