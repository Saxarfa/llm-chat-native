import SwiftUI
/// Окна студии, открываемые снизу.
enum StudioPanel: String, Identifiable {
    case model, format, settings, history, details, loras, translation, references
    case recipeCreate, recipeUpdate, recipeRename
    var id: String { rawValue }
}

/// Окна на весь экран: в шторке движение пальца вниз по рамкам и артам тянуло бы саму шторку.
enum StudioWindow: Identifiable {
    case boxes, comparison
    case upscale(StudioJob)

    var id: String {
        switch self {
        case .boxes: "boxes"
        case .comparison: "comparison"
        case .upscale(let job): "upscale:" + job.id
        }
    }
}

private struct StudioWindowView: View {
    let kind: StudioWindow

    var body: some View {
        switch kind {
        case .boxes: StudioBoxesWindow()
        case .comparison: StudioComparisonWindow()
        case .upscale(let job): StudioUpscaleWindow(source: job)
        }
    }
}

/// Студия картинок — повторяет мобильную студию сайта (`MobileImageStudio.tsx`):
/// сверху арт, под ним лента последних, внизу одна капсула: промпт, быстрые настройки и «Создать».
struct StudioScreen: View {
    @Environment(AppModel.self) private var model
    let onMenu: DrawerAction
    @State private var panel: StudioPanel?
    @State private var viewer: ViewerItem?
    @State private var typing = false
    @State private var pendingViewer: String?
    @State private var window: StudioWindow?
    @State private var pendingWindow: StudioWindow?
    @State private var ideaID = StudioIdea.initial?.id
    @State private var showingIdeas = false

    private var canShowIdeas: Bool {
        studio.historyReady && studio.pendingJob == nil && studio.activeJobs.isEmpty
            && !studio.loop && !StudioIdea.all.isEmpty
    }

    /// Есть ли что показать на сцене. Не через `selected`: смена арта пересчитывала бы весь экран.
    private var blank: Bool { studio.sceneJobs.isEmpty }

    private var ideas: Bool { canShowIdeas && (blank || showingIdeas) }

    private var studio: StudioModel { model.studio }

    var body: some View {
        VStack(spacing: 0) {
            // Пока набирается промпт, сцена и лента убираются, а поле растягивается до клавиатуры —
            // как на сайте (`data-prompt-focus` в `MobileImageStudio.css`). Иначе арт сжимался в полоску.
            if !typing {
                VStack(spacing: 0) {
                    if ideas {
                        Text("Студия")
                            .font(.system(size: TextSize.screen, weight: .bold))
                            .foregroundStyle(Theme.ink)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 28)
                            .padding(.top, 16)
                            .accessibilityAddTraits(.isHeader)
                        StudioIdeas(selection: $ideaID) { next in
                            showingIdeas = false
                            if let next {
                                studio.edit { $0.prompt = next }
                            } else {
                                typing = true
                            }
                        }
                        .transition(.opacity)
                    } else {
                        StudioStage(onOpen: { openArt(from: $0) }, onDetails: { panel = .details })
                        if !studio.completed.isEmpty || !studio.activeJobs.isEmpty {
                            StudioFilmstrip { open(.comparison) }
                                .padding(.top, 10)
                        }
                    }
                    if let undo = studio.undo {
                        StudioUndoBar(undo: undo)
                            .padding(.top, 8)
                            .transition(.opacity)
                    }
                }
                .animation(.easeOut(duration: 0.2), value: studio.undo)
                // Идеи уходят и от выбора арта, и от генерации, и от «Истории» — всегда одинаково.
                .animation(.easeInOut(duration: 0.22), value: ideas)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)
            }
            StudioComposer(typing: $typing, onPanel: { open($0) }, onWindow: { open($0) }, onOpenArt: { openArt() })
                .frame(maxHeight: typing ? .infinity : nil, alignment: .top)
                .modifier(KeyboardClearance(active: typing))
            if !typing { SectionBar().transition(.opacity) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .top, spacing: 0) { if !typing { header.transition(.opacity) } }
        // Снаружи шапки: она уходит вместе со всем, а не раньше на кадр.
        .animation(.easeOut(duration: 0.2), value: typing)
        .backgroundPreferenceValue(StudioLight.self) { sample in
            ZStack {
                if let sample, !typing, !ideas {
                    Image(uiImage: sample)
                        .resizable()
                        .interpolation(.high)
                        .opacity(0.22)
                        .mask(LinearGradient(colors: [.white, .white.opacity(0.6), .clear], startPoint: .top, endPoint: .bottom))
                        .id(ObjectIdentifier(sample))
                        .transition(.opacity)
                }
            }
            // Свет перетекает от арта к арту, а не переключается.
            .animation(.easeOut(duration: 0.35), value: sample.map(ObjectIdentifier.init))
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .background(Theme.canvas.ignoresSafeArea())
        .task { await studio.run() }
        .task { await studio.pollRecipes() }
        .sheet(item: $panel, onDismiss: {
            // Пока окно было открыто, на сцену мог встать новый арт — открывается тот, который просили.
            if let id = pendingViewer { viewer = ViewerItem(source: .art(id)) }
            pendingViewer = nil
            // Второе окно открывается, когда первое ушло: вместе iOS их не показывает.
            if let next = pendingWindow { window = next }
            pendingWindow = nil
        }) { kind in
            StudioPanelSheet(kind: kind, onOpenArt: { id in
                pendingViewer = id
                panel = nil
            }, onOpenWindow: { next in
                pendingWindow = next
                panel = nil
            })
            .environment(model)
        }
        .fullScreenCover(item: $window) { kind in
            StudioWindowView(kind: kind)
                .environment(model)
        }
        .overlay {
            // Открыт арт студии, а генерация идёт: готовый новый арт сменяет показанный.
            if let item = viewer {
                ImageViewer(item: item, followsStudio: true) { viewer = nil }
                    .id(item.id)
            }
        }
        .background { StudioSelectionWatch { showingIdeas = false } }
        .onChange(of: canShowIdeas) { _, available in
            if !available { showingIdeas = false }
        }
        .onAppear(perform: openPreviewPanel)
        .onChange(of: studio.wish, initial: true) { _, wish in
            guard let wish else { return }
            studio.wish = nil
            showingIdeas = false
            switch wish {
            case .history: open(.history)
            case .prompt: typing = true
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            CircleIconButton(symbol: "line.3.horizontal", label: "Меню", action: { onMenu() })
            Spacer()
            HStack(spacing: 8) {
                if !typing, !blank, canShowIdeas {
                    Button {
                        Haptics.tap()
                        showingIdeas.toggle()
                    } label: {
                        IconSwap(showingIdeas ? "xmark" : "sparkles", size: Theme.headerGlyph)
                            .foregroundStyle(Theme.ink)
                            .frame(width: Theme.headerButton, height: Theme.headerButton)
                            .contentShape(Rectangle())
                    }
                    .glassPressStyle()
                    .accessibilityLabel(showingIdeas ? "Вернуться к арту" : "Идеи для арта")
                    .accessibilityIdentifier("studio.ideas")
                    .transition(.opacity)
                }
                Button {
                    showingIdeas = false
                    open(.history)
                } label: {
                    LineIcon("clock.arrow.circlepath", size: Theme.headerGlyph)
                        .foregroundStyle(Theme.ink.opacity(0.92))
                        .frame(width: Theme.headerButton, height: Theme.headerButton)
                        .contentShape(Rectangle())
                }
                .glassPressStyle()
                .accessibilityLabel("История артов")
                .accessibilityIdentifier("studio.history")
            }
            .glassChrome(Capsule())
            .animation(Theme.appear, value: canShowIdeas)
        }
        // Кнопки там же, где в чате (как у Claude): круги 44 pt, центр в 22 pt под безопасной зоной.
        .padding(.horizontal, Theme.headerInset)
        .frame(height: Theme.headerButton)
        .padding(.bottom, 4)
    }

    private func open(_ kind: StudioPanel) {
        typing = false
        Haptics.tap()
        panel = kind
    }

    private func open(_ kind: StudioWindow) {
        typing = false
        Haptics.tap()
        window = kind
    }

    /// Арт на весь экран; `origin` — откуда вылетает (арт на сцене), без него просто проявляется.
    private func openArt(from origin: ViewerOrigin? = nil) {
        typing = false
        guard let job = studio.selected else { return }
        viewer = ViewerItem(source: .art(job.id), origin: origin)
    }

    private func openPreviewPanel() {
        switch model.preview {
        case .studioSettings: panel = .settings
        case .studioHistory: panel = .history
        case .studioArt: openArt()
        case .studioRecipe: panel = .recipeCreate
        case .studioReferences: panel = .references
        case .studioLoras: panel = .loras
        case .studioTranslator: panel = .translation
        case .studioBoxes: window = .boxes
        case .studioComparison: window = .comparison
        case .studioUpscale: window = studio.selected.map(StudioWindow.upscale)
        default: break
        }
    }
}

/// Горизонтальная лента чипов от края до края экрана внутри поля с отступом 16 pt.
/// Раньше стояло `scrollClipDisabled`: прокрученные чипы рисовались за краем экрана и при открытой
/// шторке торчали из карточки студии поверх меню. Теперь лента сама шириной с экран и обрезает по его краю.
private struct EdgeToEdgeRow: ViewModifier {
    func body(content: Content) -> some View {
        content
            .contentMargins(.horizontal, 16, for: .scrollContent)
            .padding(.horizontal, -16)
    }
}

/// На сцене — выбранный или последний арт. Ход генерации показывает плитка в ленте, строки с подписью нет
/// (просьба пользователя 28.12.2026).
private struct StudioStage: View {
    @Environment(AppModel.self) private var model
    /// Открыть арт на весь экран — из его места на сцене.
    let onOpen: (ViewerOrigin?) -> Void
    let onDetails: () -> Void

    /// Арт едет: кнопки поверх него в это время скрыты.
    @State private var moving = false
    /// Картинка показанного арта: по её размеру стоят кнопки, по цвету светится фон.
    @State private var picture: UIImage?
    @State private var light: UIImage?

    private var studio: StudioModel { model.studio }

    var body: some View {
        ZStack {
            Color.clear
            if let selected = studio.selected {
                StudioPager(ids: studio.sceneJobs.map(\.id), selected: selected.id, app: model, onSettle: { id in
                    if let job = studio.sceneJobs.first(where: { $0.id == id }) { studio.selectNeighbor(job) }
                }, onMove: { moving = $0 }, onPicture: { _, image in
                    if picture !== image { picture = image }
                }, onOpen: { origin in
                    guard !DrawerSwipe.blocksTaps else { return }
                    onOpen(origin)
                })
                .overlay { artButtons(selected) }
            } else if studio.pendingJob != nil {
                GenerationAura()
                    .transition(.opacity)
            } else {
                empty
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.35), value: studio.pendingJob != nil)
        .clipShape(RoundedRectangle(cornerRadius: Radius.large, style: .continuous))
        .contentShape(Rectangle())
        .modifier(DrawerFreeZone(leadingGap: 36))
        // В долгом нажатии остаются дополнительные действия.
        .contextMenu { artMenu }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("studio.canvas")
        .accessibilityLabel(studio.selected == nil ? "Пустая сцена" : "Открыть арт на весь экран")
        .accessibilityAddTraits(studio.selected == nil ? [] : .isButton)
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .preference(key: StudioLight.self, value: studio.selected == nil ? nil : light)
        .task(id: picture.map(ObjectIdentifier.init)) {
            guard let picture else { return }
            let sample = await Task.detached(priority: .userInitiated) { StudioLight.sample(picture) }.value
            if !Task.isCancelled { light = sample }
        }
    }

    /// Кнопки следуют за видимой границей картинки, а не сцены.
    private func artButtons(_ job: StudioJob) -> some View {
        GeometryReader { page in
            let fit = ZoomScrollView.fitRect(picture?.size ?? page.size, in: page.size)
            let favorite = studio.jobs.first { $0.id == job.id }?.favorite ?? job.favorite
            HStack(spacing: 8) {
                tool(favorite ? "star.fill" : "star", favorite ? "Убрать из избранного" : "В избранное") {
                    Task { await studio.toggleFavorite(job) }
                }
                tool("square.and.arrow.down", "Сохранить в «Фото»") {
                    Task { await studio.saveToPhotos(job) }
                }
                tool("ellipsis", "Действия с артом", action: onDetails)
                    .accessibilityIdentifier("studio.details")
            }
            .padding(.trailing, fit.width >= 164 ? fit.minX + 10 : 10)
            .padding(.bottom, fit.height >= 88 ? fit.minY + 10 : 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        }
        // Анимируется одна прозрачность: место кнопок у следующего арта другое, и они к нему ехали.
        .animation(.easeOut(duration: 0.16)) { $0.opacity(moving ? 0 : 1) }
        .allowsHitTesting(!moving)
    }

    @ViewBuilder
    private var artMenu: some View {
        if let job = studio.selected {
            Button {
                Task { await studio.saveToPhotos(job) }
            } label: {
                Label("Сохранить в «Фото»", icon: "square.and.arrow.down")
            }
            Button {
                Task { await studio.share(job) }
            } label: {
                Label("Поделиться", icon: "square.and.arrow.up")
            }
            Button {
                UIPasteboard.general.string = job.prompt
                Haptics.success()
                studio.show("Промпт скопирован")
            } label: {
                Label("Скопировать промпт", icon: "doc.on.doc")
            }
            if !job.isCloud, job.seed != nil {
                Button {
                    studio.reuse(job, keepSeed: true)
                } label: {
                    Label("Взять настройки и seed", icon: "lock")
                }
                .disabled(!studio.canReuse)
            }
            let favorite = (studio.jobs.first { $0.id == job.id } ?? job).favorite
            Button {
                Task { await studio.toggleFavorite(job) }
            } label: {
                Label(favorite ? "Убрать из избранного" : "В избранное", icon: favorite ? "star.slash" : "star")
            }
            if studio.klein {
                Button {
                    studio.addReference(job)
                } label: {
                    Label("В референс", icon: "photo.badge.plus")
                }
                .disabled(!studio.canReuse)
            }
            Button(action: onDetails) {
                Label("Об этом арте", icon: "info.circle")
            }
            Divider()
            Button(role: .destructive) {
                Task { await studio.delete(job) }
            } label: {
                Label("Удалить", icon: "trash")
            }
        }
    }

    private func tool(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button {
            guard !DrawerSwipe.blocksTaps else { return }
            action()
        } label: {
            IconSwap(icon, size: IconSize.row)
                .foregroundStyle(Theme.ink)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .glassPressStyle()
        .glassChrome(Circle())
        .accessibilityLabel(label)
    }

    private var empty: some View {
        VStack(spacing: 10) {
            LineIcon("photo.badge.plus", size: IconSize.hero)
                .foregroundStyle(Theme.muted)
                .frame(height: 40)
        }
        .padding(24)
    }
}

/// Следит за сменой арта отдельно от экрана: сам экран от неё не пересчитывается.
private struct StudioSelectionWatch: View {
    @Environment(AppModel.self) private var model
    let changed: () -> Void

    var body: some View {
        Color.clear
            .accessibilityHidden(true)
            .onChange(of: model.studio.selected?.id) { _, _ in changed() }
    }
}

/// Шесть пикселей уже загруженной картинки дают рассеянный цвет по краям сцены.
private struct StudioLight: PreferenceKey {
    static let defaultValue: UIImage? = nil

    static func reduce(value: inout UIImage?, nextValue: () -> UIImage?) {
        if let next = nextValue() { value = next }
    }

    static func sample(_ image: UIImage) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let rect = CGRect(x: 0, y: 0, width: 2, height: 3)
        return UIGraphicsImageRenderer(size: rect.size, format: format).image { context in
            context.cgContext.interpolationQuality = .high
            image.draw(in: rect)
        }
    }
}

/// Лента: сначала очередь (идущий арт и ждущие, у каждого — крестик отмены), затем готовые арты.
/// Нажатие на готовый показывает его на сцене; лента сама докручивается до выбранного,
/// когда сцену листают свайпом.
private struct StudioFilmstrip: View {
    @Environment(AppModel.self) private var model
    let onCompare: () -> Void

    var body: some View {
        let studio = model.studio
        let currentID = studio.pendingJob?.id
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 8) {
                    // Список один: готовый арт остаётся той же плиткой, меняется только её вид. С двумя списками под одним
                    // номером SwiftUI оставлял на месте готового арта пустую плитку очереди с крестиком.
                    ForEach(studio.activeJobs + studio.completed.prefix(30)) { job in
                        StripTile(job: job, isCurrent: job.id == currentID && job.status != "queued",
                                  isSelected: job.id == studio.selected?.id)
                            .transition(.asymmetric(insertion: .scale(scale: 0.6).combined(with: .opacity), removal: .identity))
                    }
                    // Сравнение закрывает ряд, как на сайте.
                    if studio.completed.count > 1 {
                        SmallIconButton(symbol: "rectangle.split.2x1", label: "Сравнить арты", action: onCompare)
                            .accessibilityIdentifier("studio.compare")
                    }
                }
                .padding(.horizontal, 16)
                .animation(Theme.spring, value: studio.activeJobs.map(\.id))
            }
            // Лента создаётся заново после набора промпта и возврата в студию: выбранный арт снова на виду.
            .onAppear { if let id = studio.selectedID { proxy.scrollTo(id, anchor: .center) } }
            .onChange(of: studio.selected?.id) { _, id in
                guard let id else { return }
                withAnimation(Theme.spring) { proxy.scrollTo(id, anchor: .center) }
            }
        }
        .frame(height: 52)
        .modifier(DrawerFreeZone())
        .accessibilityIdentifier("studio.filmstrip")
    }
}

/// Плитка ленты: пока арт создаётся — место в очереди, затем сам арт.
private struct StripTile: View {
    @Environment(AppModel.self) private var model
    let job: StudioJob
    let isCurrent: Bool
    let isSelected: Bool

    var body: some View {
        ZStack {
            if job.isActive {
                QueueTile(job: job, isCurrent: isCurrent)
                    .transition(.identity)
            } else {
                Button {
                    model.studio.select(job)
                } label: {
                    StudioThumb(id: job.id)
                        .frame(width: 48, height: 48)
                        .clipShape(RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: Radius.small, style: .continuous)
                                .strokeBorder(isSelected ? Theme.ink : Color.clear, lineWidth: 2)
                        )
                }
                .buttonStyle(PressScaleStyle())
                .accessibilityLabel("Арт \(job.prompt.prefix(40))")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .accessibilityIdentifier("studio.thumb.strip")
                .transition(.identity)
            }
        }
        .frame(width: 48, height: 48)
    }
}

/// Рамка отмечает арт, который создаётся сейчас, часы — ожидание.
private struct QueueTile: View {
    @Environment(AppModel.self) private var model
    let job: StudioJob
    let isCurrent: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.small, style: .continuous)
        shape.fill(Theme.surface)
            .overlay {
                if job.status == "queued" {
                    LineIcon("clock", size: IconSize.action)
                        .foregroundStyle(Theme.muted)
                        .accessibilityHidden(true)
                }
            }
            .frame(width: 48, height: 48)
            .overlay(shape.strokeBorder(isCurrent ? Theme.accent : Theme.line, lineWidth: isCurrent ? 1.5 : 1))
            .overlay(alignment: .topTrailing) {
                Button {
                    Task { await model.studio.stop(job) }
                } label: {
                    LineIcon("xmark", size: IconSize.badge, weight: .bold)
                        .foregroundStyle(Theme.ink)
                        .frame(width: 20, height: 20)
                        .background(Theme.fillActive, in: Circle())
                        // Зона нажатия 44 pt (было 32 — аудит 18.11.2026); кружок на прежнем месте.
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressScaleStyle())
                // Кружок крестика целиком внутри плитки: лента обрезает всё, что выступает за её высоту.
                .offset(x: 12, y: -12)
                .accessibilityLabel(job.status == "queued" ? "Убрать из очереди" : "Остановить генерацию")
                .accessibilityValue(Text(job.prompt))
            }
            .accessibilityIdentifier("studio.queue")
    }
}

/// Квадратная миниатюра арта (320 px с сервера, обрезана по центру).
/// Все места показа — квадраты (история, лента, чип при наборе).
struct StudioThumb: View {
    @Environment(AppModel.self) private var model
    let id: String
    /// Картинка вместе с номером арта: у плитки, перешедшей к другому, прежняя не остаётся.
    @State private var picture: (id: String, image: UIImage)?

    /// Готовая миниатюра стоит с первого кадра: лента, созданная заново, иначе мигала пустыми плитками.
    private var shown: UIImage? {
        if let picture, picture.id == id { return picture.image }
        return ImageStore.image("art:\(id):t").map(Self.square)
    }

    var body: some View {
        // Размер задаёт подложка, а картинка заранее обрезана в квадрат: `scaledToFill`
        // неквадратной картинки выступал за ячейку — в 0.7 миниатюры истории наезжали друг на друга,
        // а невидимый выступ после `clipped` всё равно ловил нажатия.
        Theme.surface
            .overlay {
                if let shown {
                    Image(uiImage: shown)
                        .resizable()
                        .scaledToFill()
                        .transition(.opacity)
                }
            }
            .clipped()
            .contentShape(Rectangle())
            .task(id: id) {
                guard picture?.id != id else { return }
                if let ready = ImageStore.image("art:\(id):t") {
                    picture = (id, Self.square(ready))
                } else if let loaded = await model.studio.thumbnail(id), !Task.isCancelled {
                    let square = Self.square(loaded)
                    withAnimation(.easeOut(duration: 0.2)) { picture = (id, square) }
                }
            }
    }

    /// Центральный квадрат картинки (в пикселях — от ориентации не зависит).
    static func square(_ image: UIImage) -> UIImage {
        guard let cg = image.cgImage, cg.width != cg.height else { return image }
        let side = min(cg.width, cg.height)
        let rect = CGRect(x: (cg.width - side) / 2, y: (cg.height - side) / 2, width: side, height: side)
        guard let cropped = cg.cropping(to: rect) else { return image }
        return UIImage(cgImage: cropped, scale: image.scale, orientation: image.imageOrientation)
    }
}

/// «Арт удалён · Вернуть».
struct StudioUndoBar: View {
    @Environment(AppModel.self) private var model
    let undo: StudioModel.Undo

    var body: some View {
        HStack(spacing: 12) {
            Text(text)
                .font(.system(size: TextSize.note))
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
            Spacer(minLength: 8)
            Button("Вернуть") {
                Task { await model.studio.restore() }
            }
            .disabled(!model.studio.canRestore)
            .font(.system(size: TextSize.note, weight: .semibold))
            .foregroundStyle(Theme.ink)
            .frame(minHeight: 40)
        }
        .padding(.horizontal, 16)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        .padding(.horizontal, 16)
    }

    private var text: String {
        switch undo {
        case .settings(_, let title): return title
        case .single: return "Арт удалён"
        case .batch(_, let count): return "Удалено артов · \(count)"
        }
    }
}

/// Маленькая круглая кнопка для действий под артом.
struct SmallIconButton: View {
    let symbol: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            LineIcon(symbol, size: IconSize.action)
                .foregroundStyle(Theme.ink)
                .frame(width: 36, height: 36)
                .background(Theme.fill, in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel(label)
    }
}

/// Над полем — быстрые параметры. Во время ввода само поле растёт до клавиатуры.
private struct StudioComposer: View {
    @Environment(AppModel.self) private var model
    var typing: Binding<Bool>
    @State private var caret = StudioPromptCaret()
    /// Задание ставится дольше трети секунды — вместо значка колёсико; быстрое им не мигает.
    @State private var slow = false
    let onPanel: (StudioPanel) -> Void
    let onWindow: (StudioWindow) -> Void
    let onOpenArt: () -> Void

    private var studio: StudioModel { model.studio }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if studio.klein { kleinRow.padding(.horizontal, 8) }
            if typing.wrappedValue {
                recentRow.padding(.horizontal, 8)
            }
            HStack(spacing: 0) {
                chips
                addMenu
                if typing.wrappedValue {
                    Button {
                        typing.wrappedValue = false
                    } label: {
                        LineIcon("chevron.down", size: IconSize.row)
                            .foregroundStyle(Theme.ink)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressScaleStyle())
                    .accessibilityLabel("Скрыть клавиатуру")
                }
            }
            .frame(height: 44)
            card
            if let text = message {
                Text(text)
                    .font(.system(size: TextSize.caption))
                    .foregroundStyle(isError ? Theme.danger : Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8)
                    .padding(.top, 8)
                    .accessibilityIdentifier("studio.message")
            }
        }
        .padding(.horizontal, typing.wrappedValue ? 8 : 16)
        .padding(.top, 4)
        .padding(.bottom, typing.wrappedValue ? 8 : 0)
        .disabled(!studio.ready)
    }

    private var card: some View {
        let editing = typing.wrappedValue
        let shape = RoundedRectangle(cornerRadius: editing ? Radius.panel : Radius.composer, style: .continuous)
        return ZStack(alignment: .bottomTrailing) {
            prompt
                .padding(.trailing, editing ? 0 : 130)
                .padding(.bottom, editing ? 52 : 0)
                .frame(maxWidth: .infinity, minHeight: 56, maxHeight: editing ? .infinity : nil, alignment: editing ? .topLeading : .leading)
            HStack(spacing: 0) {
                if showsClear {
                    quickAction("xmark.circle.fill", title: "Очистить промпт") {
                        studio.edit { $0.prompt = "" }
                    }
                    .accessibilityIdentifier("studio.prompt.clear")
                }
                quickAction("repeat", title: studio.loop ? "Выключить непрерывную генерацию" : "Включить непрерывную генерацию",
                            active: studio.loop) { Task { await studio.toggleLoop() } }
                    .disabled(studio.busy || (!studio.loop && !studio.valid))
                    .opacity(studio.loop || studio.valid ? 1 : 0.42)
                    .accessibilityIdentifier("studio.loop")
                quickAction("character.bubble", title: "Перевести") { onPanel(.translation) }
                    .accessibilityIdentifier("studio.translate")
                createButton
            }
            .padding(.trailing, 6)
            .padding(.bottom, 6)
        }
        .background(Theme.capsule, in: shape)
        .overlay(shape.strokeBorder(Theme.capsuleLine).allowsHitTesting(false))
        .contentShape(Rectangle())
        .simultaneousGesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { caret.begin($0) }
            .onEnded { caret.finish($0) })
    }

    private func quickAction(_ symbol: String, title: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button {
            guard !DrawerSwipe.blocksTaps else { return }
            action()
        } label: {
            LineIcon(symbol, size: IconSize.row)
                .foregroundStyle(active ? Theme.buttonPrimaryText : Theme.ink)
                .frame(width: 36, height: 36)
                .background(active ? Theme.buttonPrimary : Theme.capsuleControl, in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel(title)
    }

    private var addMenu: some View {
        Menu {
            Button("Настройки генерации", icon: "slider.horizontal.3") { onPanel(.settings) }
                .accessibilityIdentifier("studio.settings")
            Button("LoRA", icon: "rectangle.on.rectangle.angled") { onPanel(.loras) }
            Toggle(isOn: Binding(get: { studio.seedLocked }, set: { _ in studio.toggleSeedLock() })) {
                Label("Закрепить seed", icon: "lock")
            }
        } label: {
            LineIcon("slider.horizontal.3", size: IconSize.row)
                .foregroundStyle(Theme.muted)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .modifier(DrawerLock())
        .accessibilityLabel("Настройки и режимы")
        .accessibilityIdentifier("studio.add")
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                // Сцена спрятана, пока набирается промпт, — последний арт остаётся под рукой (как на сайте).
                if typing.wrappedValue, let job = studio.selected {
                    Button(action: onOpenArt) {
                        StudioThumb(id: job.id)
                            .frame(width: 36, height: 36)
                            .clipShape(RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: Radius.small, style: .continuous).strokeBorder(Theme.line))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressScaleStyle())
                    .accessibilityLabel("Открыть последний арт на весь экран")
                    .accessibilityIdentifier("studio.thumb")
                }
                quickSetting(StudioModels.name(studio.draft.model), panel: .model)
                    .accessibilityIdentifier("studio.model")
                quickSetting(formatName, panel: .format, ratio: true)
                    .accessibilityIdentifier("studio.format")
                Chip(title: studio.draft.loras.isEmpty ? "LoRA" : "LoRA · \(studio.draft.loras.count)", symbol: nil) { onPanel(.loras) }
                    .accessibilityIdentifier("studio.loras")
                StudioRecipeMenu(onPanel: onPanel)
            }
        }
        .frame(height: 44)
        .modifier(DrawerFreeZone())
    }

    private func quickSetting(_ title: String, panel: StudioPanel, ratio: Bool = false) -> some View {
        Button { onPanel(panel) } label: {
            HStack(spacing: 5) {
                if ratio { ratioIcon }
                Text(title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: ratio ? 108 : 132)
                if !ratio { LineIcon("chevron.down", size: IconSize.badge) }
            }
            .font(.system(size: TextSize.caption, weight: .medium))
            .foregroundStyle(Theme.muted)
            .padding(.horizontal, 6)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel(title)
    }

    /// FLUX 3 Klein: референсы (нажатие на миниатюру вставляет её тег), расширение промпта и рамки.
    private var kleinRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Chip(title: counted("Референсы", studio.draft.references.count), symbol: nil) { onPanel(.references) }
                    .accessibilityIdentifier("studio.references")
                ForEach(Array(studio.draft.references.enumerated()), id: \.offset) { index, reference in
                    Button {
                        studio.insertTag(StudioKlein.referenceTag(index))
                    } label: {
                        StudioReferenceThumb(reference: reference, index: index, side: 36)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressScaleStyle())
                    .disabled(!studio.canReuse)
                }
                Chip(title: "Расширять промпт", symbol: nil, active: studio.upsamplerOn) {
                    Haptics.tap()
                    studio.toggleUpsampler()
                }
                .disabled(studio.upsamplerBlock != nil)
                .opacity(studio.upsamplerBlock == nil ? 1 : 0.4)
                Chip(title: counted("Рамки", studio.draft.boxes.count), symbol: nil) { onWindow(.boxes) }
                    .accessibilityIdentifier("studio.boxes")
            }
        }
        .modifier(EdgeToEdgeRow())
        .modifier(DrawerFreeZone())
    }

    private func counted(_ title: String, _ count: Int) -> String {
        count == 0 ? title : "\(title) · \(count)"
    }

    /// Последние промпты чипами — только пока идёт набор; нажатие подставляет промпт целиком.
    @ViewBuilder
    private var recentRow: some View {
        let recent = studio.recentPrompts.filter { $0 != studio.draft.prompt.trimmingCharacters(in: .whitespacesAndNewlines) }
        if !recent.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    LineIcon("clock.arrow.circlepath", size: IconSize.inline)
                        .foregroundStyle(Theme.subtle)
                    ForEach(recent, id: \.self) { text in
                        Button {
                            Haptics.tap()
                            studio.edit { $0.prompt = text }
                        } label: {
                            Text(text)
                                .font(.system(size: TextSize.caption))
                                .foregroundStyle(Theme.ink)
                                .lineLimit(1)
                                .frame(maxWidth: 220)
                                .padding(.horizontal, 12)
                                .frame(height: 32)
                                .background(Theme.fill, in: Capsule())
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(PressScaleStyle())
                        .accessibilityLabel("Подставить промпт: \(text.prefix(60))")
                    }
                }
            }
            .modifier(EdgeToEdgeRow())
            .modifier(DrawerFreeZone())
            .accessibilityIdentifier("studio.recent")
            .transition(.opacity)
        }
    }

    private var formatName: String {
        if studio.draft.size == "custom" { return "\(studio.draft.width) × \(studio.draft.height)" }
        if studio.draft.size == "ref" { return "По референсу" }
        return StudioFormat.all.first { $0.value == studio.draft.size }?.name ?? "Свой размер"
    }

    private var ratioIcon: AnyView {
        let (w, h) = studio.draft.dimensions
        let ratio = h > 0 && w > 0 ? CGFloat(w) / CGFloat(h) : 1
        return AnyView(
            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .strokeBorder(Theme.muted, lineWidth: 1.5)
                .frame(width: ratio >= 1 ? 16 : 16 * ratio, height: ratio >= 1 ? 16 / ratio : 16)
                .frame(width: 16, height: 16)
        )
    }

    private var prompt: some View {
        let editing = typing.wrappedValue
        let value = Binding<String>(
            get: { studio.draft.prompt },
            set: { next in
                if StudioPromptInput.isReturnPress(old: studio.draft.prompt, new: next) {
                    Haptics.tap()
                    typing.wrappedValue = false
                    return
                }
                studio.edit { $0.prompt = next }
            }
        )
        return StudioPromptEditor(text: value, typing: typing, caret: caret)
            .frame(maxWidth: .infinity, maxHeight: editing ? .infinity : nil, alignment: .topLeading)
            .overlay(alignment: .topLeading) {
                if value.wrappedValue.isEmpty {
                    Text("Опишите арт…")
                        .font(.system(size: TextSize.reading))
                        .foregroundStyle(Theme.subtle)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 14)
            .modifier(DrawerFreeZone())
    }

    private var showsClear: Bool { typing.wrappedValue && !studio.draft.prompt.isEmpty }

    private var createButton: some View {
        Button {
            guard !DrawerSwipe.blocksTaps else { return }
            if studio.loop {
                Task { await studio.toggleLoop() }
            } else {
                // Пока рисуется прежний, новый арт встаёт в очередь (остановка — у плитки и у строки хода).
                typing.wrappedValue = false
                Task { await studio.generate() }
            }
        } label: {
            Group {
                if slow, studio.busy {
                    ProgressView().tint(Theme.buttonPrimaryText).controlSize(.small)
                } else {
                    LineIcon(studio.loop ? "stop.fill" : "sparkles", size: studio.loop ? IconSize.badge : IconSize.row)
                }
            }
            .foregroundStyle(Theme.buttonPrimaryText)
            .frame(width: 36, height: 36)
            .background(Theme.buttonPrimary, in: Circle())
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .disabled(createDisabled)
        .opacity(createDisabled && !studio.busy ? 0.45 : 1)
        .task(id: studio.busy) {
            slow = false
            guard studio.busy else { return }
            try? await Task.sleep(for: .milliseconds(350))
            if !Task.isCancelled { slow = true }
        }
        .accessibilityLabel(createTitle)
        .accessibilityIdentifier("studio.create")
    }

    private var createTitle: String {
        if studio.loop { return "Остановить цикл" }
        if studio.busy { return "Запускаю…" }
        if studio.queueFull { return "Очередь полна" }
        return studio.pendingJob == nil ? "Создать" : "В очередь"
    }

    private var createDisabled: Bool {
        if studio.busy || !studio.ready { return true }
        if studio.loop { return false }
        return !studio.valid || !studio.available || studio.queueFull
    }

    private var message: String? {
        if let error = studio.shownError { return error }
        if let flash = studio.flash { return flash }
        if studio.loop, studio.loopPaused, !studio.settling { return "Следующий арт ждёт корректных настроек" }
        if let notice = studio.notice { return notice }
        if studio.queueFull { return "Очередь полна" }
        if studio.seedLocked { return "Seed закреплён · \(studio.draft.seed)" }
        return nil
    }

    private var isError: Bool { studio.shownError != nil }
}

/// Кнопка-«таблетка» быстрой настройки.
private struct Chip: View {
    let title: String
    var leading: AnyView?
    let symbol: String?
    /// Включённый режим.
    var active = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ChipLabel(title: title, leading: leading, symbol: symbol, active: active)
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// Вид «таблетки» — общий для кнопок и меню.
private struct ChipLabel: View {
    let title: String
    var leading: AnyView?
    let symbol: String?
    var active = false

    var body: some View {
        HStack(spacing: 6) {
            if let leading { leading }
            Text(title)
                .font(.system(size: TextSize.caption, weight: .medium))
                .lineLimit(1)
            if let symbol {
                LineIcon(symbol, size: IconSize.badge, weight: .bold)
                    .foregroundStyle(active ? Theme.buttonPrimaryText : Theme.muted)
            }
        }
        .foregroundStyle(active ? Theme.buttonPrimaryText : Theme.ink)
        .padding(.horizontal, 14)
        .frame(height: 36)
        .background(active ? Theme.buttonPrimary : Theme.fill, in: Capsule())
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

/// Пресеты настроек: выбор, сохранение и правка в одном меню, как чип мобильной студии сайта (`StudioRecipes.tsx`).
private struct StudioRecipeMenu: View {
    @Environment(AppModel.self) private var model
    let onPanel: (StudioPanel) -> Void
    @State private var deleting: StudioRecipe?

    var body: some View {
        let studio = model.studio
        Menu {
            list
            Divider()
            Button("Сохранить как пресет", icon: "plus") { onPanel(.recipeCreate) }
            if let current = studio.recipe {
                Button("Обновить «\(current.name)»", icon: "arrow.clockwise") { onPanel(.recipeUpdate) }
                Button("Переименовать", icon: "pencil") { onPanel(.recipeRename) }
                Button("Не использовать пресет", icon: "xmark") { studio.recipeID = nil }
                Button("Удалить пресет", icon: "trash", role: .destructive) { deleting = current }
            }
        } label: {
            ChipLabel(title: title, symbol: "chevron.down")
        }
        .menuOrder(.fixed)
        .modifier(DrawerLock())
        .disabled(studio.recipeBusy || !studio.canImport)
        .accessibilityIdentifier("studio.recipes")
        .confirmationDialog("Удалить пресет «\(deleting?.name ?? "")»?",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("Удалить пресет", role: .destructive) {
                if let recipe = deleting { Task { await studio.deleteRecipe(recipe) } }
                deleting = nil
            }
            Button("Отмена", role: .cancel) { deleting = nil }
        } message: {
            Text("Текущие настройки и арты сохранятся.")
        }
    }

    @ViewBuilder
    private var list: some View {
        let studio = model.studio
        if let failure = studio.recipesError {
            Section(failure) {
                Button("Обновить список", icon: "arrow.clockwise") { Task { await studio.loadRecipes() } }
            }
        } else if !studio.recipesReady {
            Text("Загружаю пресеты…")
        } else if studio.recipes.isEmpty {
            Text("Сохранённых пресетов пока нет.")
        }
        ForEach(studio.recipes) { recipe in
            Button {
                Task { await studio.applyRecipe(recipe) }
            } label: {
                if recipe.id == studio.recipeID {
                    Label(recipe.name, icon: "checkmark")
                } else {
                    Text(recipe.name)
                }
            }
        }
    }

    private var title: String {
        guard let recipe = model.studio.recipe else { return "Пресет" }
        let name = recipe.name.count > 24 ? String(recipe.name.prefix(24)) + "…" : recipe.name
        return model.studio.recipeChanged ? name + " · изменён" : name
    }
}
