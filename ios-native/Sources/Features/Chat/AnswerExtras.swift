import SwiftUI

/// Источники под ответом — как «Источники ответа» на сайте (`AnswerSources.tsx`): капсула со значками
/// до трёх сайтов и числом; нажатие открывает лист со списком, строка открывает страницу в Safari.
struct SourcesButton: View {
    let sources: [FeedSource]
    var steps: [WebStep] = []
    @State private var open = false

    /// До трёх разных сайтов для стопки значков.
    private var sites: [FeedSource] {
        var seen = Set<String>()
        return sources.filter { source in
            let key = source.knowledge ? "knowledge" : (source.host.isEmpty ? "?" : source.host)
            return seen.insert(key).inserted
        }.prefix(3).map { $0 }
    }

    var body: some View {
        Button {
            guard !DrawerSwipe.blocksTaps else { return }
            Haptics.tap()
            open = true
        } label: {
            HStack(spacing: 7) {
                HStack(spacing: -5) {
                    ForEach(sites) { source in
                        SourceIcon(source: source, size: 18)
                            .overlay(Circle().strokeBorder(Theme.canvas, lineWidth: 1.5))
                    }
                }
                Text(sources.isEmpty ? WebStep.heading(steps) : SourcesButton.count(sources.count))
                    .font(.system(size: TextSize.caption, weight: .medium))
                    .foregroundStyle(Theme.muted)
            }
            .padding(.leading, 6)
            .padding(.trailing, 12)
            .frame(height: 32)
            .background(Theme.fill, in: Capsule())
            .hitPadding(.vertical, 6)
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel("Источники ответа: \(sources.count)")
        .accessibilityIdentifier("answer.sources")
        .sheet(isPresented: $open) {
            SourcesSheet(sources: sources, steps: steps)
        }
    }

    static func count(_ value: Int) -> String {
        let tens = value % 100, ones = value % 10
        if (11...14).contains(tens) { return "\(value) источников" }
        if ones == 1 { return "\(value) источник" }
        if (2...4).contains(ones) { return "\(value) источника" }
        return "\(value) источников"
    }
}

/// Значок источника: favicon сайта, без него — первая буква; у базы знаний — книга.
private struct SourceIcon: View {
    let source: FeedSource
    var size: CGFloat = 20

    var body: some View {
        Group {
            if source.knowledge {
                LineIcon("book.closed", size: size * 0.5)
                    .foregroundStyle(Theme.ink)
                    .frame(width: size, height: size)
                    .background(Theme.fillActive)
            } else if let favicon = source.favicon {
                SiteIcon(url: favicon, size: size) { letter }
            } else {
                letter
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }

    private var letter: some View {
        Text(String(source.host.prefix(1)).uppercased().isEmpty ? "•" : String(source.host.prefix(1)).uppercased())
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(Theme.ink)
            .frame(width: size, height: size)
            .background(Theme.fillActive)
    }
}

/// Значок сайта; скачанный раньше стоит с первого кадра — `AsyncImage` каждый раз сперва показывал букву.
private struct SiteIcon<Letter: View>: View {
    let url: URL
    let size: CGFloat
    @ViewBuilder let letter: Letter
    @State private var image: UIImage?

    private var key: String { "icon:" + url.absoluteString }

    var body: some View {
        Group {
            if let picture = image ?? ImageStore.image(key) {
                Image(uiImage: picture).resizable().scaledToFit().padding(size * 0.12).background(Color.white)
            } else {
                letter
            }
        }
        .task(id: url) {
            image = ImageStore.image(key)
            guard image == nil, let (data, _) = try? await URLSession.shared.data(from: url), !Task.isCancelled,
                  let loaded = UIImage(data: data) else { return }
            ImageStore.put(loaded, key: key)
            image = loaded
        }
    }
}

/// Лист «Источники»: номер, значок, заголовок, сайт; нажатие открывает страницу.
struct SourcesSheet: View {
    @State private var showSteps = false
    @State private var opened: FeedSource?
    let sources: [FeedSource]
    let steps: [WebStep]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 0) {
            SheetBar(title: sources.isEmpty ? WebStep.heading(steps) : "Источники",
                     subtitle: sources.isEmpty ? nil : SourcesButton.count(sources.count),
                     symbol: "xmark", label: "Закрыть", action: { dismiss() })
            if !steps.isEmpty && !sources.isEmpty {
                Picker("Раздел", selection: $showSteps) {
                    Text("Источники").tag(false)
                    Text(steps.allSatisfy(\.web) ? "Ход поиска" : "Ход ответа").tag(true)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, RowMetrics.cardInset)
                .padding(.bottom, 10)
            }
            ScrollView {
                LazyVStack(spacing: 12) {
                    if !steps.isEmpty && (showSteps || sources.isEmpty) {
                        ForEach(steps) { WebStepCard(step: $0) }
                    } else {
                        SettingsCard {
                            ForEach(Array(sources.enumerated()), id: \.element.id) { index, source in
                                if index > 0 { CardDivider(inset: 72) }
                                row(source, number: source.id + 1)
                            }
                        }
                    }
                }
                .padding(.horizontal, RowMetrics.cardInset)
                .padding(.top, 4)
                .padding(.bottom, 24)
            }
        }
        .background(Theme.sheet.ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.sheet)
        .presentationCornerRadius(Radius.panel)
        .accessibilityIdentifier("sources.sheet")
        .sheet(item: $opened) { KnowledgeSourceSheet(source: $0) }
    }

    private func row(_ source: FeedSource, number: Int) -> some View {
        Button {
            Haptics.tap()
            if let url = source.url { openURL(url) } else if source.chunk != nil { opened = source }
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Text("\(number)")
                    .font(.system(size: TextSize.caption, weight: .medium).monospacedDigit())
                    .foregroundStyle(Theme.subtle)
                    .frame(width: 18, alignment: .trailing)
                    .padding(.top, 3)
                SourceIcon(source: source, size: 24)
                VStack(alignment: .leading, spacing: 3) {
                    Text(source.title)
                        .font(.system(size: TextSize.body))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    let line = [source.host.isEmpty ? nil : source.host, source.note].compactMap { $0 }.joined(separator: " · ")
                    if !line.isEmpty {
                        Text(line)
                            .font(.system(size: TextSize.caption))
                            .foregroundStyle(Theme.muted)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if source.link != nil {
                    LineIcon(source.url == nil ? "chevron.right" : "arrow.up.right", size: IconSize.inline, weight: .semibold)
                        .foregroundStyle(Theme.subtle)
                        .padding(.top, 4)
                }
            }
            .padding(.leading, 12)
            .padding(.trailing, RowMetrics.trailing)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: RowMetrics.height, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
        .disabled(source.link == nil)
    }
}

/// «Продолжить разговор» под последним ответом — варианты от модели, как `ChatSuggestions.tsx` на телефоне
/// сайта: два варианта и «Ещё варианты»; нажатие отправляет текст обычным сообщением.
struct SuggestionsView: View {
    @Environment(AppModel.self) private var model
    let messageID: String
    let items: [String]
    @State private var expanded = false
    @State private var chosen: String?

    var body: some View {
        let shown = expanded ? items : Array(items.prefix(2))
        VStack(alignment: .leading, spacing: 8) {
            Label("Продолжить разговор", line: "bubble.left", size: IconSize.inline)
                .font(.system(size: TextSize.caption, weight: .medium))
                .foregroundStyle(Theme.subtle)
                .labelStyle(.titleAndIcon)
            ForEach(shown, id: \.self) { text in
                Button {
                    choose(text)
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(text)
                            .font(.system(size: TextSize.note))
                            .foregroundStyle(Theme.ink)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        LineIcon(chosen == text ? "checkmark" : "arrow.up.right", size: IconSize.badge, weight: .semibold)
                            .foregroundStyle(Theme.muted)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(Theme.line))
                    .contentShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                }
                .buttonStyle(PressScaleStyle())
                .disabled(chosen != nil)
                .opacity(chosen != nil && chosen != text ? 0.4 : 1)
                .transition(.opacity.combined(with: .move(edge: .top)))
                .accessibilityIdentifier("answer.suggestion")
            }
            if items.count > 2 {
                Button {
                    guard !DrawerSwipe.blocksTaps else { return }
                    Haptics.tap()
                    withAnimation(Theme.spring) { expanded.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        Text(expanded ? "Свернуть" : "Ещё варианты")
                        LineIcon("chevron.down", size: IconSize.badge, weight: .semibold)
                            .rotationEffect(.degrees(expanded ? 180 : 0))
                            .accessibilityHidden(true)
                    }
                    .font(.system(size: TextSize.caption, weight: .medium))
                    .foregroundStyle(Theme.muted)
                    .frame(minHeight: 32)
                    .hitPadding(.vertical, 6)
                }
                .buttonStyle(.plain)
                .disabled(chosen != nil)
            }
        }
        .animation(Theme.spring, value: expanded)
        .onChange(of: messageID) { _, _ in
            chosen = nil
            expanded = false
        }
    }

    private func choose(_ text: String) {
        // Свайп шторки, начатый на варианте, не должен отправлять его сообщением.
        guard chosen == nil, model.activeLive == nil, !DrawerSwipe.blocksTaps else { return }
        chosen = text
        Haptics.tap()
        Task {
            if !(await model.send(text)) { chosen = nil }
        }
    }
}

private struct WebStepCard: View {
    let step: WebStep

    var body: some View {
        SettingsCard {
            VStack(alignment: .leading, spacing: 10) {
                Text(step.title).font(.system(size: TextSize.body, weight: .semibold))
                if !step.detail.isEmpty { Text(step.detail).font(.footnote).foregroundStyle(Theme.muted) }
                if !step.note.isEmpty {
                    Text(step.note).font(.footnote).foregroundStyle(step.failed ? Theme.danger : Theme.muted)
                        .textSelection(.enabled)
                } else if step.web, step.hits.isEmpty {
                    Text("Поиск не вернул результатов").font(.footnote).foregroundStyle(Theme.muted)
                }
                ForEach(Array(step.hits.enumerated()), id: \.offset) { _, hit in
                    Divider()
                    WebHitView(hit: hit)
                }
                if !step.links.isEmpty {
                    DisclosureGroup("Ссылки на странице: \(step.links.count)") {
                        ForEach(Array(step.links.enumerated()), id: \.offset) { _, url in
                            Link(url.absoluteString, destination: url)
                                .font(.footnote).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 6)
                        }
                    }
                }
            }
            .foregroundStyle(Theme.ink)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
        }
    }
}

private struct WebHitView: View {
    let hit: WebStep.Hit
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let url = hit.url {
                Link(destination: url) { Text(hit.title).underline() }
            } else {
                Text(hit.title)
            }
            let meta = [hit.url?.host, hit.date].compactMap { $0 }.joined(separator: " · ")
            if !meta.isEmpty { Text(meta).font(.footnote).foregroundStyle(Theme.muted) }
            if !hit.text.isEmpty {
                let preview = hit.text.prefix(360)
                let long = preview.endIndex != hit.text.endIndex
                Text(long && !expanded ? String(preview) + "…" : hit.text)
                    .font(.system(size: TextSize.note)).textSelection(.enabled)
                if long {
                    Button(expanded ? "Свернуть" : "Показать полностью") { expanded.toggle() }
                        .font(.footnote).foregroundStyle(Theme.muted).padding(.vertical, 6)
                }
            }
        }
        .multilineTextAlignment(.leading)
    }
}
