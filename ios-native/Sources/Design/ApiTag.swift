import SwiftUI

/// Модель идёт по ключу API: за ответ платят отдельно от подписок (`ApiTag.tsx` сайта).
struct ApiTag: View {
    var body: some View {
        Text("API")
            .font(.system(size: TextSize.micro, weight: .medium))
            .foregroundStyle(Theme.amber)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Theme.amber.opacity(0.13), in: RoundedRectangle(cornerRadius: Radius.tiny, style: .continuous))
            .fixedSize()
    }
}
