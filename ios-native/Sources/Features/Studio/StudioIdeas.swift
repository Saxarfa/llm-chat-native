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
            layout {
                carousel(card: card, width: width)
                    .frame(width: width, height: card + min(76, size.height * 0.14))
                if let item = StudioIdea.all.first(where: { $0.id == selection }) ?? StudioIdea.initial {
                    detail(item, compact: short)
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(width: size.width, height: size.height, alignment: side ? .center : .top)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("studio.canvas")
    }

    private func carousel(card: CGFloat, width: CGFloat) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: min(48, max(24, width * 0.09))) {
                ForEach(StudioIdea.all) { item in
                    Image(item.id)
                        .resizable()
                        .frame(width: card, height: card)
                        .clipShape(RoundedRectangle(cornerRadius: Radius.poster, style: .continuous))
                        .shadow(color: .black.opacity(0.14), radius: 10, y: 7)
                        .scrollTransition(.interactive, axis: .horizontal) { content, phase in
                            content.rotationEffect(.degrees(13 * phase.value))
                                .offset(y: abs(phase.value) * card * 0.08)
                        }
                        .onTapGesture {
                            guard !DrawerSwipe.blocksTaps else { return }
                            withAnimation(Theme.spring) { selection = item.id }
                        }
                        .accessibilityLabel(item.title)
                        .id(item.id)
                }
            }
            .scrollTargetLayout()
        }
        .safeAreaPadding(.horizontal, max(0, (width - card) / 2))
        .scrollTargetBehavior(.viewAligned)
        .scrollPosition(id: $selection, anchor: .center)
        .modifier(DrawerFreeZone(leadingGap: 32))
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
