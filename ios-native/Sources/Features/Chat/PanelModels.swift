import SwiftUI

/// И в редакторе, и в окне выбора — одни и те же карточки. Без onPick это просто превью.
struct PanelModels: View {
    @Environment(AppModel.self) private var model
    let layout: ModelPanel
    let catalog: PanelCatalog
    let entries: [PanelEntry]
    let style: PanelBlock.Style
    var onPick: ((PanelEntry) -> Void)?
    var onFavorite: ((String) -> Void)?

    var body: some View {
        switch style {
        case .list:
            LazyVStack(spacing: 0) {
                ForEach(entries) { entry in
                    VStack(spacing: 0) {
                        if entry != entries.first { CardDivider() }
                        cell(entry)
                    }
                }
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: RowMetrics.cardRadius, style: .continuous))
        case .grid:
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 8), count: layout.columns), spacing: 8) {
                ForEach(entries) { entry in cell(entry) }
            }
        case .chips, .portraits:
            ScrollView(.horizontal) {
                LazyHStack(spacing: 10) {
                    ForEach(entries) { entry in cell(entry) }
                }
                .padding(.vertical, 2)
            }
            .scrollIndicators(.hidden)
            .noScrollToTop()
        }
    }

    @ViewBuilder private func cell(_ entry: PanelEntry) -> some View {
        if let item = catalog.byID[entry.modelID] {
            let favorite = catalog.preferences.favorite(item.id)
            let selected = item.id == model.activeModelID && entry.level == model.panelChoice?.level
            let label = PanelModelLabel(item: item, level: model.panelLevelName(entry), layout: layout,
                                        style: style, selected: selected, favorite: favorite)
            if let onPick {
                Button { onPick(entry) } label: { label }
                    .buttonStyle(RowPressStyle())
                    .contextMenu {
                        if item.group != .phone, let onFavorite {
                            Button(favorite ? "Убрать из избранного" : "В избранное",
                                   systemImage: favorite ? "star.slash" : "star") { onFavorite(item.id) }
                        }
                    }
                    .accessibilityAddTraits(selected ? .isSelected : [])
            } else {
                label
            }
        }
    }
}

private struct PanelModelLabel: View {
    @Environment(AppModel.self) private var model
    let item: ModelOption
    let level: String?
    let layout: ModelPanel
    let style: PanelBlock.Style
    let selected: Bool
    let favorite: Bool

    private var detail: String {
        var parts: [String] = []
        if layout.showService {
            if let tagline = ChatConfig.text(ChatConfig.dict(model.settings.modelProfiles[item.id])["tagline"]),
               !tagline.trimmingCharacters(in: .whitespaces).isEmpty {
                parts.append(tagline)
            } else {
                switch item.group {
                case .local: parts.append("На компьютере")
                case .phone: parts.append("На телефоне")
                case .studio: parts.append(ChatParameters.isOmni(item.id) ? "AI Studio · создаёт видео"
                                                    : PanelCatalog.image(item) ? "AI Studio · создаёт изображения" : "AI Studio")
                case .hosted:
                    let service = HostedService.of(item.id)
                    if service == .gemini { parts.append("Google · API") }
                    else if service == .chatgpt { parts.append("ChatGPT") }
                    else { parts.append(service?.title ?? "API") }
                case .claude: parts.append("Claude API")
                }
            }
        }
        if layout.showSpecs {
            let file = item.group == .phone ? PhoneModelID.file(of: item.id) : item.id
            let specs = model.catalogSpecs[item.id]
            if let quant = specs?.quant ?? PhoneModelNames.quant(file), !item.name.localizedCaseInsensitiveContains(quant) {
                parts.append(quant)
            }
            var size = specs?.capacity
            if item.group == .phone { size = model.phone.plan(file).context }
            if item.id == model.activeModelID, let current = model.activeContext?.capacity { size = current }
            if let size, size > 0 { parts.append(size % 1024 == 0 ? "\(size / 1024)K" : "\(size)") }
        }
        return parts.joined(separator: " · ")
    }

    private var portrait: some View {
        ModelPortrait(modelID: item.id, size: CGFloat(layout.avatar))
            .overlay(alignment: .bottomTrailing) {
                if layout.showLoaded && item.loaded {
                    Circle().fill(Theme.ready).frame(width: 9, height: 9)
                        .overlay(Circle().stroke(Theme.card, lineWidth: 1.5))
                }
            }
    }

    private var mark: some View {
        SelectedMark()
    }

    @ViewBuilder private var caption: some View {
        if let level {
            Text(level).font(.system(size: TextSize.caption, weight: .medium)).foregroundStyle(Theme.accent).lineLimit(1)
        } else if style == .list || style == .grid {
            let text = detail
            if !text.isEmpty {
                Text(text).font(.system(size: style == .grid ? TextSize.micro : TextSize.caption)).foregroundStyle(Theme.muted).lineLimit(1)
            }
        }
    }

    var body: some View {
        switch style {
        case .list:
            HStack(spacing: 12) {
                portrait
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name).font(.system(size: TextSize.body)).foregroundStyle(Theme.ink).lineLimit(1)
                    caption
                }
                Spacer(minLength: 4)
                if favorite { Image(systemName: "star.fill").font(.system(size: IconSize.inline)).foregroundStyle(Theme.muted) }
                if selected { mark }
            }
            .padding(.horizontal, RowMetrics.plainLeading)
            .frame(minHeight: CGFloat(layout.rowHeight))
            .contentShape(Rectangle())
        case .grid:
            let shape = RoundedRectangle(cornerRadius: Radius.large, style: .continuous)
            VStack(spacing: 5) {
                portrait
                Text(item.name).font(.system(size: TextSize.caption, weight: .medium)).foregroundStyle(Theme.ink)
                    .multilineTextAlignment(.center).lineLimit(2, reservesSpace: true)
                caption
            }
            .padding(.horizontal, 5).padding(.vertical, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.card, in: shape)
            .overlay(shape.strokeBorder(selected ? Theme.accent : .clear, lineWidth: 1.5))
        case .portraits:
            VStack(spacing: 4) {
                portrait.padding(6).background(Theme.card, in: Circle())
                    .overlay(Circle().strokeBorder(selected ? Theme.accent : .clear, lineWidth: 2))
                caption
            }
        case .chips:
            HStack(spacing: 7) {
                portrait
                Text(item.name).font(.system(size: TextSize.caption, weight: .medium)).foregroundStyle(Theme.ink).lineLimit(1)
                caption
            }
            .padding(.leading, 7).padding(.trailing, 14).padding(.vertical, 6)
            .frame(minHeight: 44)
            .background(Theme.card, in: Capsule())
            .overlay(Capsule().strokeBorder(selected ? Theme.accent : .clear, lineWidth: 1.5))
        }
    }
}
