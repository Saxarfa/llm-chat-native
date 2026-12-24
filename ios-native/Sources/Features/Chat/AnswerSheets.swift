import SwiftUI

/// «Статистика» из «⋯» под ответом.
struct AnswerStatsSheet: View {
    let rows: [AnswerStat]

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: "Статистика")
            ScrollView {
                if rows.isEmpty {
                    Text("Для этого ответа статистики нет")
                        .font(.system(size: TextSize.note))
                        .foregroundStyle(Theme.muted)
                        .padding(.top, 40)
                } else {
                    SettingsCard {
                        ForEach(rows) { row in
                            if row.id != rows.first?.id { CardDivider() }
                            ValueRow(title: row.title, value: row.value)
                        }
                    }
                    .padding(.horizontal, RowMetrics.cardInset)
                    .padding(.vertical, 8)
                }
            }
        }
        .background(Theme.sheet.ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.sheet)
        .presentationCornerRadius(Radius.panel)
        .accessibilityIdentifier("answer.stats")
    }
}

/// Фрагмент базы знаний, на который ссылается ответ (`KnowledgeSourcePreview` сайта).
struct KnowledgeSourceSheet: View {
    @Environment(AppModel.self) private var model
    let source: FeedSource
    @State private var text: String?
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: source.title,
                        subtitle: [source.host, source.note ?? ""].filter { !$0.isEmpty }.joined(separator: " · "),
                        busy: text == nil && problem == nil)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let problem {
                        SettingsNote(text: problem, symbol: "exclamationmark.triangle")
                    }
                    if let text {
                        Text(text)
                            .font(.system(size: TextSize.reading))
                            .foregroundStyle(Theme.ink)
                            .lineSpacing(4)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.horizontal, RowMetrics.cardInset)
                .padding(.vertical, 12)
            }
        }
        .background(Theme.sheet.ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.sheet)
        .presentationCornerRadius(Radius.panel)
        .task {
            do {
                text = try await model.knowledgeChunk(source.chunk ?? "")
            } catch {
                problem = (error as? APIError)?.message ?? "Не удалось загрузить источник."
            }
        }
        .accessibilityIdentifier("source.knowledge")
    }
}

/// Перевод выделенного фрагмента; стороны можно поменять.
struct FragmentTranslationSheet: View {
    @Environment(AppModel.self) private var model
    let text: String
    @State private var toEnglish: Bool
    @State private var result: String?
    @State private var problem: String?
    @State private var attempt = 0

    init(text: String) {
        self.text = text
        _toEnglish = State(initialValue: SelectedText.isRussian(text))
    }

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: "Перевод фрагмента", subtitle: toEnglish ? "RU → EN" : "EN → RU", busy: result == nil && problem == nil)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(text)
                        .font(.system(size: TextSize.note))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(6)
                    if let problem {
                        SettingsNote(text: problem, symbol: "exclamationmark.triangle")
                        Button("Повторить") { attempt += 1 }
                            .buttonStyle(PillButtonStyle())
                    }
                    if let result {
                        Text(result)
                            .font(.system(size: TextSize.body))
                            .foregroundStyle(Theme.ink)
                            .lineSpacing(4)
                            .textSelection(.enabled)
                        HStack(spacing: 8) {
                            CopyButton(text: result, label: "Скопировать перевод")
                            Button { toEnglish.toggle() } label: {
                                Image(systemName: "arrow.left.arrow.right")
                                    .font(.system(size: IconSize.inline, weight: .medium))
                                    .foregroundStyle(Theme.muted)
                                    .frame(width: 44, height: 40)
                                    .contentShape(Rectangle())
                            }
                            .accessibilityLabel("Поменять языки")
                        }
                    }
                }
                .animation(Theme.appear, value: result)
                .animation(Theme.appear, value: problem)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, RowMetrics.cardInset)
                .padding(.vertical, 12)
            }
        }
        .background(Theme.sheet.ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.sheet)
        .presentationCornerRadius(Radius.panel)
        .task(id: "\(toEnglish) \(attempt)") {
            result = nil
            problem = nil
            do {
                let value = try await model.translateFragment(text, toEnglish: toEnglish)
                if !Task.isCancelled { result = value }
            } catch {
                if !Task.isCancelled { problem = (error as? APIError)?.message ?? "Не удалось перевести." }
            }
        }
    }
}

/// Картинка из веб-поиска в ответе: копия с сервера, подпись и «Источник» (`WebImage.tsx`).
struct WebPictureView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.webPictures) private var pictures
    let caption: String
    let path: String
    @State private var image: UIImage?
    @State private var key: String?
    @State private var failed = false
    @State private var probe = FrameProbe()

    private var info: WebPicture? { pictures.first { $0.path == path } }

    private var ratio: CGFloat {
        if let info, info.width > 0, info.height > 0 { return CGFloat(info.width) / CGFloat(info.height) }
        if let image, image.size.height > 0 { return image.size.width / image.size.height }
        return 1.5
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: open) { frame }
                .buttonStyle(PressScaleStyle())
                .disabled(image == nil && !failed)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if !caption.isEmpty { Text(caption).foregroundStyle(Theme.muted) }
                if let source = info?.source { Link("Источник", destination: source).foregroundStyle(Theme.accent) }
            }
            .font(.system(size: TextSize.caption))
        }
        .task(id: path) { await load() }
    }

    private var frame: some View {
        ZStack {
            Theme.surface
            if let image {
                Image(uiImage: image).resizable().scaledToFit().transition(.opacity)
            } else {
                Image(systemName: failed ? "arrow.clockwise" : "photo")
                    .font(.system(size: IconSize.large))
                    .foregroundStyle(Theme.subtle)
            }
        }
        .animation(Theme.appear, value: image == nil)
        .aspectRatio(min(max(ratio, 0.5), 3), contentMode: .fit)
        .frame(maxHeight: 420)
        .clipShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        .frameProbe(probe)
    }

    private func open() {
        guard !DrawerSwipe.blocksTaps else { return }
        guard let key, let image else {
            failed = false
            Task { await load() }
            return
        }
        Keyboard.hide()
        model.viewer = ViewerItem(source: .attachment(key), origin: ViewerOrigin(frame: probe.frame, cornerRadius: Radius.control, image: image))
    }

    private func load() async {
        guard image == nil else { return }
        guard let loaded = await model.webPicture(path) else {
            if !Task.isCancelled { failed = true }
            return
        }
        let picture = await Task.detached(priority: .userInitiated) { ImageStore.attachmentImage(loaded, thumb: false) }.value
        guard !Task.isCancelled else { return }
        key = loaded
        image = picture
        failed = picture == nil
    }
}

private struct WebPicturesKey: EnvironmentKey {
    static let defaultValue: [WebPicture] = []
}

extension EnvironmentValues {
    var webPictures: [WebPicture] {
        get { self[WebPicturesKey.self] }
        set { self[WebPicturesKey.self] = newValue }
    }
}

/// Вставленный большой текст — карточкой над полем ввода (`PastedTextCard` сайта).
struct PasteCard: View {
    let text: String
    let onChange: (String) -> Void
    let onRemove: () -> Void
    @State private var editing = false

    var body: some View {
        Button { editing = true } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120)))
                    .font(.system(size: TextSize.micro))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(8)
            .frame(width: 128, height: 64, alignment: .topLeading)
            .background(Theme.fill)
            .clipShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        }
        .buttonStyle(PressScaleStyle())
        .overlay(alignment: .topTrailing) {
            Button {
                Haptics.tap()
                onRemove()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: IconSize.badge, weight: .bold))
                    .foregroundStyle(Theme.ink)
                    .frame(width: 22, height: 22)
                    .background(Color.black.opacity(0.72), in: Circle())
                    .frame(width: 44, height: 44, alignment: .topTrailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .offset(x: 6, y: -6)
            .accessibilityLabel("Убрать вставленный текст")
        }
        .sheet(isPresented: $editing) { PasteEditor(text: text, onSave: onChange) }
        .accessibilityIdentifier("composer.paste")
    }
}

private struct PasteEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: String
    let onSave: (String) -> Void

    init(text: String, onSave: @escaping (String) -> Void) {
        _draft = State(initialValue: text)
        self.onSave = onSave
    }

    private var empty: Bool { draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            SheetBar(title: "Вставленный текст", subtitle: AnswerStats.count(draft.count) + " символов", symbol: "xmark",
                     label: "Закрыть", action: { dismiss() }) {
                CircleIconButton(symbol: "checkmark", label: "Сохранить") {
                    onSave(draft)
                    dismiss()
                }
                .disabled(empty)
            }
            TextEditor(text: $draft)
                .font(.system(size: TextSize.note))
                .foregroundStyle(Theme.ink)
                .scrollContentBackground(.hidden)
                .autocorrectionDisabled()
                .padding(.horizontal, 16)
        }
        .background(Theme.sheet.ignoresSafeArea())
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.sheet)
        .presentationCornerRadius(Radius.panel)
    }
}
