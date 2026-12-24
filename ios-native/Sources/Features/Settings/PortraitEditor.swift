import SwiftUI

/// Рисуем в сетке 16×16. Каталог содержит только команды M, H/h, V/v и z; разбираем пути один раз.
private struct SpriteLayer {
    let paint: String
    let path: Path

    init(_ layer: PortraitCatalog.Layer) {
        paint = layer.paint
        var result = Path()
        var x = 0, y = 0
        let scanner = Scanner(string: layer.path)
        while let command = scanner.scanCharacter() {
            if command == "z" { result.closeSubpath(); continue }
            guard let n = scanner.scanInt() else { break }
            switch command {
            case "M":
                x = n
                y = scanner.scanInt() ?? 0
                result.move(to: CGPoint(x: x, y: y))
                continue
            case "h": x += n
            case "v": y += n
            case "H": x = n
            case "V": y = n
            default: break
            }
            result.addLine(to: CGPoint(x: x, y: y))
        }
        path = result
    }

    static let bodies = PortraitCatalog.bodies.mapValues { $0.map(SpriteLayer.init) }
    static let faces = PortraitCatalog.faces.mapValues { $0.map(SpriteLayer.init) }
    static let cheeks = SpriteLayer(.init("M3 10h2v1H3zM11 10h2v1h-2z", "cheeks"))
}

private struct PixelSprite: View {
    let portrait: Portrait
    let level: ContextLevel

    var body: some View {
        let rgb = Portrait.rgb(portrait.color) ?? 0x63d8ae
        let dark = (rgb >> 16) * 299 + ((rgb >> 8) & 255) * 587 + (rgb & 255) * 114 < 128000
        let face = portrait.face(level)
        Canvas { context, size in
            context.scaleBy(x: size.width / 16, y: size.height / 16)
            let layers = SpriteLayer.bodies[portrait.character] ?? []
            let features = SpriteLayer.faces[face] ?? []
            for layer in layers + [SpriteLayer.cheeks] + features {
                let color: Color
                switch layer.paint {
                case "body":
                    if dark { context.stroke(layer.path, with: .color(.white.opacity(0.65)), lineWidth: 1) }
                    color = Color(hex: rgb)
                case "light": color = .white.opacity(dark ? 0.28 : 0.65)
                case "shade": color = Color(hex: 0x12112a, alpha: 0.66)
                case "cheeks": color = Color(hex: 0xff7398, alpha: 0.75)
                case "ink": color = dark ? .white : Color(hex: 0x19182c)
                case "shine": color = dark ? Color(hex: 0x19182c) : .white
                default: color = Color(hex: Portrait.rgb(layer.paint) ?? 0)
                }
                context.fill(layer.path, with: .color(color), style: FillStyle(antialiased: false))
            }
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

struct ModelPortrait: View {
    @Environment(AppModel.self) private var model
    let modelID: String
    let size: CGFloat
    var level: ContextLevel?
    var preview: Portrait?

    var body: some View {
        let profile = ChatConfig.dict(model.settings.modelProfiles[modelID])
        let portrait = preview ?? Portrait(modelID, profile: profile)
        let expression = level ?? ContextLevel(fraction: modelID == model.activeModelID ? model.activeContext?.fraction : nil)
        if portrait.mode == .pixel {
            PixelSprite(portrait: portrait, level: expression)
                .frame(width: size, height: size)
                .phaseAnimator([false, true, false], trigger: expression) { view, bounce in
                    view.scaleEffect(x: 1, y: bounce ? (expression == .high ? 1.12 : 0.83) : 1)
                } animation: { _ in .easeInOut(duration: 0.11) }
        } else {
            AvatarView(image: portrait.mode == .photo ? ChatConfig.text(profile["avatar"]) : nil,
                       name: model.settings.modelName(modelID), size: size)
        }
    }
}

/// Черновик не уходит на сервер при каждом касании палитры.
struct PortraitEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let modelID: String
    let hasPhoto: Bool
    @State private var draft: Portrait
    @State private var level: ContextLevel
    @State private var saving = false

    init(modelID: String, profile: [String: Any], level: ContextLevel) {
        self.modelID = modelID
        hasPhoto = ChatConfig.text(profile["avatar"]) != nil
        _draft = State(initialValue: Portrait(modelID, profile: profile))
        _level = State(initialValue: level)
    }

    var body: some View {
        VStack(spacing: 14) {
            SheetHeader(title: "Аватар модели")
            ModelPortrait(modelID: modelID, size: 78, level: level, preview: draft)
            Picker("Вид", selection: $draft.mode) {
                Text("Пиксели").tag(Portrait.Mode.pixel)
                if hasPhoto { Text("Фото").tag(Portrait.Mode.photo) }
                Text("Буква").tag(Portrait.Mode.initial)
            }
            .pickerStyle(.segmented)
            ScrollView {
                if draft.mode == .pixel {
                    VStack(alignment: .leading, spacing: 10) {
                        SectionCaption(text: "Персонаж")
                        grid(PortraitCatalog.characters, faces: false)
                        SectionCaption(text: "Цвет")
                        colors
                        SectionCaption(text: "Заполнение контекста")
                        Picker("Заполнение контекста", selection: $level) {
                            ForEach(ContextLevel.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        grid(PortraitCatalog.expressions, faces: true)
                    }
                }
            }
            Button("Сохранить") {
                saving = true
                Task {
                    if await model.saveModelProfile(modelID, draft.patch) { dismiss() }
                    saving = false
                }
            }
            .buttonStyle(PillButtonStyle())
            .disabled(saving)
        }
        .padding(.horizontal, RowMetrics.cardInset)
        .padding(.bottom, 12)
        .background(Theme.page.ignoresSafeArea())
        .settingsNotice()
    }

    private func grid(_ choices: [Choice], faces: Bool) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 6)], spacing: 6) {
            ForEach(choices) { choice in
                let option = variant(choice.value, faces: faces)
                Button { draft = option } label: {
                    PixelSprite(portrait: option, level: level)
                        .frame(width: 36, height: 36)
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .background(option == draft ? Theme.fillActive : Theme.card, in: RoundedRectangle(cornerRadius: Radius.small))
                        .overlay(RoundedRectangle(cornerRadius: Radius.small).strokeBorder(option == draft ? Theme.ink : .clear))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func variant(_ value: String, faces: Bool) -> Portrait {
        var result = draft
        if faces { result.faces[level.rawValue] = value } else { result.character = value }
        return result
    }

    private var colors: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 4)], spacing: 0) {
            ForEach(PortraitCatalog.palette, id: \.self) { hex in
                Button { draft.color = hex } label: {
                    Circle().fill(Color(hex: Portrait.rgb(hex) ?? 0)).frame(width: 30, height: 30)
                        .frame(width: 38, height: 38)
                        .overlay(Circle().strokeBorder(draft.color.lowercased() == hex ? Theme.ink : .clear, lineWidth: 2))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
            }
            ColorPicker("Свой цвет", selection: customColor, supportsOpacity: false).labelsHidden()
        }
    }

    private var customColor: Binding<Color> {
        Binding(get: { Color(hex: Portrait.rgb(draft.color) ?? 0) }, set: { value in
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            guard UIColor(value).getRed(&r, green: &g, blue: &b, alpha: &a) else { return }
            let parts = [r, g, b].map { String(format: "%02x", Int((min(max($0, 0), 1) * 255).rounded())) }
            draft.color = "#" + parts.joined()
        })
    }
}
