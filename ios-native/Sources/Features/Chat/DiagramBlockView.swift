import SwiftUI

/// Схема или рисунок ответа картинкой, как `Diagram.tsx` сайта. Код — по кнопке; если рисунка не вышло, остаётся код.
struct DiagramBlockView<Source: View>: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    let kind: DiagramKind
    let code: String
    /// Блок ещё дописывается: рисовать рано.
    let writing: Bool
    /// Обычный блок кода; действие — кнопка «Показать рисунок» в его шапке.
    @ViewBuilder let source: ((() -> Void)?) -> Source
    @State private var image: UIImage?
    @State private var failed = false
    @State private var showsCode = false
    @State private var probe = FrameProbe()

    private var key: String { DiagramRenderer.key(kind, code, dark: scheme != .light) }
    private var complete: Bool { kind.isComplete(code, writing: writing) }
    /// Нарисованное раньше видно с первого кадра.
    private var shown: UIImage? { image ?? (complete ? DiagramRenderer.ready(key) : nil) }

    var body: some View {
        Group {
            if failed {
                source(nil)
            } else if showsCode {
                source { showsCode = false }
            } else {
                panel
            }
        }
        .task(id: complete ? key : "") { await draw() }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text(kind.title)
                    .font(.system(size: TextSize.caption))
                    .foregroundStyle(Theme.subtle)
                Spacer(minLength: 8)
                CodeHeaderButton(symbol: "chevron.left.forwardslash.chevron.right", label: "Показать код") { showsCode = true }
                CopyButton(text: code, label: "Скопировать код")
            }
            .padding(.leading, 14)
            .padding(.trailing, 2)
            if let picture = shown {
                Button { open(picture) } label: { drawing(picture) }
                    .buttonStyle(PressScaleStyle())
                    .accessibilityLabel("Открыть на весь экран")
                    .accessibilityIdentifier("diagram.picture")
                    .transition(.opacity)
            } else {
                WaveText(text: "Рисую…", size: TextSize.note)
                    .frame(maxWidth: .infinity, minHeight: 200)
            }
        }
        .background(Theme.rail, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(Theme.line))
        .animation(Theme.appear, value: shown == nil)
    }

    /// Рисунок и график растут до ширины блока. Схема — в свой размер: ужатая по высоте, она мельчит буквы.
    private func drawing(_ picture: UIImage) -> some View {
        Image(uiImage: picture)
            .resizable()
            .scaledToFit()
            .frame(maxWidth: kind == .mermaid ? picture.size.width : .infinity, maxHeight: kind == .svg ? 520 : .infinity)
            .frameProbe(probe)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 6)
            .padding(.bottom, 10)
            .contentShape(Rectangle())
    }

    private func open(_ picture: UIImage) {
        guard !DrawerSwipe.blocksTaps else { return }
        Keyboard.hide()
        model.viewer = ViewerItem(source: .attachment(key), origin: ViewerOrigin(frame: probe.frame, cornerRadius: 0, image: picture,
                                                                                        place: { [probe] in probe.frame }))
    }

    private func draw() async {
        guard complete else {
            // Код снова пишется: прежняя неудача была от недописанного.
            failed = false
            return
        }
        let made = try? await DiagramRenderer.shared.draw(kind, code, dark: scheme != .light)
        guard !Task.isCancelled else { return }
        image = made
        failed = made == nil
    }
}

/// Кнопка-значок в шапке блока кода и рисунка.
struct CodeHeaderButton: View {
    let symbol: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button {
            guard !DrawerSwipe.blocksTaps else { return }
            Haptics.tap()
            action()
        } label: {
            LineIcon(symbol, size: IconSize.inline)
                .foregroundStyle(Theme.muted)
                .frame(width: 44, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel(label)
    }
}
