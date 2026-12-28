import SwiftUI

struct StudioIdeas: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: String?
    let onUse: (String?) -> Void

    private var studio: StudioModel { model.studio }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let short = size.height < 360
            let side = size.height < 260
            let width = side ? size.width / 2 : size.width
            let card = min(242, width * (side ? 0.64 : 0.52), size.height * (side ? 0.72 : short ? 0.51 : 0.47))
            let layout = side ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            let items = StudioIdea.all
            let index = items.firstIndex { $0.id == selection } ?? items.count / 2
            layout {
                if items.indices.contains(index) {
                    IdeaCarousel(index: index, card: card, width: width) { selection = items[$0].id }
                        .frame(width: width, height: card + min(76, size.height * 0.14))
                    detail(items[index], compact: short)
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(width: size.width, height: size.height, alignment: side ? .center : .top)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("studio.canvas")
    }

    private func detail(_ item: StudioIdea, compact: Bool) -> some View {
        let draft = studio.draft.prompt
        let next = item.adding(to: draft)
        let empty = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(spacing: compact ? 8 : 16) {
            VStack(spacing: 10) {
                Text(item.title)
                    .font(.system(size: compact ? TextSize.note : TextSize.body, weight: .bold))
                    .foregroundStyle(Theme.ink)
                if !compact {
                    Text(item.caption)
                        .font(.system(size: TextSize.note))
                        .foregroundStyle(Theme.muted)
                        .lineSpacing(3)
                        .frame(maxWidth: 330, minHeight: 44)
                }
            }
            .multilineTextAlignment(.center)
            .id(item.id)
            .transition(.opacity)
            .animation(.easeOut(duration: 0.18), value: item.id)
            Button {
                guard !DrawerSwipe.blocksTaps else { return }
                Haptics.tap()
                onUse(next)
            } label: {
                Text(next == nil ? "Править описание" : empty ? "Взять за основу" : "Добавить к описанию")
                    .font(.system(size: TextSize.note, weight: .semibold))
                    .foregroundStyle(Theme.buttonPrimaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .padding(.horizontal, compact ? 12 : 24)
                    .frame(height: compact ? 44 : 48)
                    .background(Theme.buttonPrimary, in: Capsule())
            }
            .buttonStyle(PressScaleStyle())
            .disabled(!studio.ready || studio.busy)
            .accessibilityIdentifier("studio.idea.use")
        }
        .padding(.horizontal, 16)
    }
}

/// При открытии ScrollView иногда оставался на первой картинке при уже выбранной второй.
/// Положение карточек, подпись и вставляемый текст теперь определяет один индекс.
private struct IdeaCarousel: View {
    let index: Int
    let card: CGFloat
    let width: CGFloat
    let onSelect: (Int) -> Void
    @GestureState(resetTransaction: Transaction(animation: Theme.spring)) private var drag: CGFloat = 0

    private var step: CGFloat { card + min(48, max(24, width * 0.09)) }
    private let edge: CGFloat = 32

    var body: some View {
        ZStack {
            ForEach(StudioIdea.all.indices, id: \.self) { position in
                poster(position)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .contentShape(Rectangle())
        .simultaneousGesture(swipe)
        .modifier(DrawerFreeZone(leadingGap: edge))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("studio.idea.track")
    }

    private func poster(_ position: Int) -> some View {
        let item = StudioIdea.all[position]
        let x = CGFloat(position - index) * step + drag
        let phase = min(1, max(-1, x / step))
        return Button { select(position) } label: {
            Image(item.id)
                .resizable()
                .frame(width: card, height: card)
                .clipShape(RoundedRectangle(cornerRadius: Radius.poster, style: .continuous))
                .shadow(color: .black.opacity(0.14), radius: 10, y: 7)
        }
        .buttonStyle(.plain)
        .rotationEffect(.degrees(13 * Double(phase)))
        .offset(x: x, y: abs(phase) * card * 0.08)
        .accessibilityLabel(item.title)
        .accessibilityIdentifier("studio.idea." + item.id)
    }

    private func select(_ position: Int) {
        guard !DrawerSwipe.blocksTaps, position != index else { return }
        withAnimation(Theme.spring) { onSelect(position) }
    }

    private var swipe: some Gesture {
        DragGesture(minimumDistance: 10)
            .updating($drag) { value, offset, _ in
                let x = value.translation.width
                // Начатое листание ведёт карточки до конца: на дуге вниз они замирали.
                guard value.startLocation.x >= edge, offset != 0 || abs(x) > abs(value.translation.height) else { return }
                let beyond = (index == 0 && x > 0) || (index == StudioIdea.all.count - 1 && x < 0)
                offset = max(-step, min(step, x)) * (beyond ? 0.18 : 1)
            }
            .onEnded { value in
                let x = value.translation.width
                guard value.startLocation.x >= edge, abs(x) > abs(value.translation.height) else { return }
                select(StudioIdea.page(after: index, translation: x,
                                       projected: value.predictedEndTranslation.width, step: step))
            }
    }
}
