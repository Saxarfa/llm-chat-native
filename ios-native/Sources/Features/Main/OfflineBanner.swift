import SwiftUI

/// Плашка «Нет связи с ПК»: работают модели телефона и их чаты; кнопка — проверить связь сейчас.
struct OfflineBanner: View {
    @Environment(AppModel.self) private var model
    /// В шторке места мало: только «Нет связи с ПК».
    var compact = false
    @State private var checking = false

    private var text: String {
        if compact { return "Нет связи с ПК" }
        return PhoneModelID.isPhone(model.activeModelID)
            ? "Нет связи с ПК — отвечает модель телефона" : "Нет связи с ПК — выберите модель на телефоне"
    }

    var body: some View {
        HStack(spacing: 10) {
            LineIcon("wifi.slash", size: IconSize.inline)
                .foregroundStyle(Theme.muted)
            Text(text)
                .font(.system(size: TextSize.caption))
                .foregroundStyle(Theme.muted)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                Haptics.tap()
                checking = true
                Task {
                    await model.tryReconnect()
                    checking = false
                }
            } label: {
                Group {
                    if checking {
                        ProgressView().controlSize(.small).tint(Theme.muted)
                    } else {
                        Text("Проверить")
                            .font(.system(size: TextSize.caption, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                    }
                }
                .padding(.horizontal, 12)
                .frame(minWidth: 76, minHeight: 32)
                .background(Theme.fill, in: Capsule())
                .hitPadding(.vertical, 6)
            }
            .buttonStyle(PressScaleStyle())
            .disabled(checking)
            .accessibilityLabel("Проверить связь с ПК")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("offline.banner")
    }
}
