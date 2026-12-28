import SwiftUI
import UIKit

/// Сцена студии: арты листаются своей прокруткой UIKit. Пока палец ведёт арт и он доезжает, состояние студии не меняется:
/// выбранным он становится, когда встал. `TabView` менял выбор на полпути — за ним в том же кадре пересчитывались весь экран,
/// тридцать страниц, лента и фон, и свайп дёргался.
struct StudioPager: UIViewRepresentable {
    let ids: [String]
    let selected: String
    let app: AppModel
    /// Арт встал на место.
    let onSettle: (String) -> Void
    /// Началось и закончилось движение.
    let onMove: (Bool) -> Void
    /// У показанного арта есть картинка.
    let onPicture: (String, UIImage) -> Void
    let onOpen: (ViewerOrigin?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> PagerView {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.minimumLineSpacing = 0
        layout.minimumInteritemSpacing = 0
        let view = PagerView(frame: .zero, collectionViewLayout: layout)
        view.isPagingEnabled = true
        view.showsHorizontalScrollIndicator = false
        view.contentInsetAdjustmentBehavior = .never
        view.scrollsToTop = false
        view.backgroundColor = .clear
        view.register(ArtCell.self, forCellWithReuseIdentifier: "art")
        view.dataSource = context.coordinator
        view.delegate = context.coordinator
        view.page = { [weak coordinator = context.coordinator] in coordinator?.place ?? 0 }
        return view
    }

    func updateUIView(_ view: PagerView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.apply(view)
    }

    @MainActor
    final class Coordinator: NSObject, UICollectionViewDataSource, UICollectionViewDelegate {
        var parent: StudioPager
        var ids: [String] = []
        /// Арт, на котором стоит сцена.
        var shown = ""
        private var moving = false

        init(_ parent: StudioPager) { self.parent = parent }

        func place(of id: String) -> Int { ids.firstIndex(of: id) ?? 0 }
        var place: Int { place(of: shown) }

        func collectionView(_ view: UICollectionView, numberOfItemsInSection section: Int) -> Int { ids.count }

        func collectionView(_ view: UICollectionView, cellForItemAt path: IndexPath) -> UICollectionViewCell {
            let cell = view.dequeueReusableCell(withReuseIdentifier: "art", for: path)
            if let cell = cell as? ArtCell, ids.indices.contains(path.item) {
                let id = ids[path.item]
                cell.onPicture = { [weak self] image in
                    guard let self, id == self.shown else { return }
                    // Разметка SwiftUI в это время может обновляться: сообщаем следующим тактом.
                    DispatchQueue.main.async { if id == self.shown { self.parent.onPicture(id, image) } }
                }
                cell.show(id, app: parent.app)
            }
            return cell
        }

        func collectionView(_ view: UICollectionView, didSelectItemAt path: IndexPath) {
            view.deselectItem(at: path, animated: false)
            guard !moving else { return }
            parent.onOpen((view.cellForItem(at: path) as? ArtCell)?.origin)
        }

        // MARK: - Движение

        /// Список и выбор студии. Пока идёт свой свайп, он и решает, какой арт выбран: остальное применит `settle`.
        func apply(_ view: PagerView) {
            guard !view.isDragging, !view.isDecelerating else { return }
            let selected = parent.selected
            if ids != parent.ids {
                let before = shown
                ids = parent.ids
                shown = selected
                view.reloadData()
                // Тот же арт остаётся на месте без движения, новый сменяет прежний растворением.
                jump(view, fade: !before.isEmpty && before != selected)
            } else if shown != selected {
                let step = place(of: selected) - place
                shown = selected
                if abs(step) == 1 { slide(view) } else { jump(view, fade: true) }
            }
        }

        func jump(_ view: PagerView, fade: Bool) {
            // Прыжок обрывает доезд, и о его конце UIKit уже не сообщит.
            move(false)
            let change = {
                view.setContentOffset(CGPoint(x: CGFloat(self.place) * view.bounds.width, y: 0), animated: false)
                view.layoutIfNeeded()
            }
            if fade, view.window != nil {
                UIView.transition(with: view, duration: 0.22, options: [.transitionCrossDissolve, .allowUserInteraction], animations: change)
            } else {
                change()
            }
            tell(view)
        }

        func slide(_ view: PagerView) {
            move(true)
            view.setContentOffset(CGPoint(x: CGFloat(place) * view.bounds.width, y: 0), animated: true)
        }

        private func move(_ value: Bool) {
            guard moving != value else { return }
            moving = value
            DispatchQueue.main.async { self.parent.onMove(value) }
        }

        func scrollViewWillBeginDragging(_ view: UIScrollView) {
            #if DEBUG
            HitchMeter.shared.mark("art")
            #endif
            move(true)
        }
        func scrollViewDidEndDragging(_ view: UIScrollView, willDecelerate: Bool) { if !willDecelerate { settle(view) } }
        func scrollViewDidEndDecelerating(_ view: UIScrollView) { settle(view) }
        func scrollViewDidEndScrollingAnimation(_ view: UIScrollView) { settle(view) }

        private func settle(_ view: UIScrollView) {
            guard view.bounds.width > 0, !ids.isEmpty else { return }
            let index = min(max(Int((view.contentOffset.x / view.bounds.width).rounded()), 0), ids.count - 1)
            move(false)
            // Выбор подтвердит студия: её ответ придёт в `updateUIView` и принесёт отложенный список.
            let chosen = ids[index] != shown && parent.ids.contains(ids[index])
            shown = ids[index]
            if chosen { parent.onSettle(shown) }
            guard let view = view as? PagerView else { return }
            tell(view)
            if !chosen { DispatchQueue.main.async { [weak self, weak view] in if let self, let view { self.apply(view) } } }
        }

        /// Картинка показанного арта — для кнопок и фона; соседние готовятся заранее.
        private func tell(_ view: PagerView) {
            let index = place, app = parent.app
            if let cell = view.cellForItem(at: IndexPath(item: index, section: 0)) as? ArtCell, let image = cell.image { cell.onPicture?(image) }
            for near in [index + 1, index - 1, index + 2] where ids.indices.contains(near) {
                let id = ids[near]
                Task { _ = await app.artImage(id, preview: true) }
            }
        }
    }

    /// Держит размер страницы равным сцене: она меняется вместе с полем ввода и строкой статуса.
    final class PagerView: UICollectionView {
        var page: () -> Int = { 0 }
        private var laidWidth: CGFloat = 0

        override func layoutSubviews() {
            if let layout = collectionViewLayout as? UICollectionViewFlowLayout, bounds.width > 0, bounds.height > 0, layout.itemSize != bounds.size {
                // Высоту меняет и строка под «Создать»: ширина та же, поэтому начатый свайп остаётся где был.
                let kept = laidWidth == bounds.width ? contentOffset.x : nil
                laidWidth = bounds.width
                layout.itemSize = bounds.size
                layout.invalidateLayout()
                super.layoutSubviews()
                let place = CGPoint(x: kept ?? CGFloat(page()) * bounds.width, y: 0)
                if contentOffset != place { contentOffset = place }
            }
            super.layoutSubviews()
        }
    }
}

/// Один арт сцены. Картинка вписана в страницу и скруглена сама, рядом с ней пусто.
final class ArtCell: UICollectionViewCell {
    private let picture = UIImageView()
    private let note = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var load: Task<Void, Never>?
    private var id = ""
    var onPicture: ((UIImage) -> Void)?
    var image: UIImage? { picture.image }

    /// Откуда вылетает просмотр во весь экран.
    var origin: ViewerOrigin? {
        guard let image = picture.image, window != nil else { return nil }
        return ViewerOrigin(frame: picture.convert(picture.bounds, to: nil), cornerRadius: Radius.large, image: image)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        picture.clipsToBounds = true
        picture.contentMode = .scaleToFill
        picture.layer.cornerRadius = Radius.large
        picture.layer.cornerCurve = .continuous
        note.font = .systemFont(ofSize: TextSize.note)
        note.textColor = UIColor(Theme.muted)
        note.textAlignment = .center
        note.numberOfLines = 0
        spinner.hidesWhenStopped = true
        for view in [picture, note, spinner] { contentView.addSubview(view) }
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        let box = contentView.bounds
        picture.frame = picture.image.map { ZoomScrollView.fitRect($0.size, in: box.size) } ?? .zero
        note.frame = box.insetBy(dx: 32, dy: 0)
        spinner.center = CGPoint(x: box.midX, y: box.midY)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        load?.cancel()
        load = nil
        onPicture = nil
        set(nil)
        picture.layer.removeAllAnimations()
        picture.alpha = 1
        note.text = nil
        spinner.stopAnimating()
    }

    private func set(_ image: UIImage?) {
        picture.image = image
        setNeedsLayout()
        guard let image else { return }
        note.text = nil
        spinner.stopAnimating()
        onPicture?(image)
    }

    /// Докачанная картинка проступает: из пустоты — прозрачностью, на месте миниатюры — растворением.
    private func reveal(_ image: UIImage) {
        guard window != nil else { return set(image) }
        if picture.image == nil {
            picture.alpha = 0
            set(image)
            layoutIfNeeded()
            UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) { self.picture.alpha = 1 }
        } else {
            UIView.transition(with: picture, duration: 0.2, options: [.transitionCrossDissolve, .allowUserInteraction],
                              animations: { self.set(image) })
        }
    }

    /// Готовая картинка встаёт сразу, на время загрузки большой — миниатюра.
    func show(_ id: String, app: AppModel) {
        self.id = id
        let ready = ImageStore.image("art:\(id):p")
        set(ready ?? ImageStore.image("art:\(id):t"))
        guard ready == nil else { return }
        load = Task { [weak self] in await self?.fetch(id, app) }
    }

    /// При обрыве связи загрузка повторяется через 1, 2, 4 и дальше каждые 10 секунд.
    private func fetch(_ id: String, _ app: AppModel) async {
        // Быстрый ответ не мигает колёсиком.
        let waiting = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self, self.id == id, self.picture.image == nil, self.note.text == nil else { return }
            self.spinner.startAnimating()
        }
        defer { waiting.cancel() }
        var wait = 1.0
        while !Task.isCancelled {
            do {
                let image = try await app.loadArt(id, preview: true)
                guard !Task.isCancelled, self.id == id else { return }
                reveal(image)
                return
            } catch {
                guard !Task.isCancelled, self.id == id else { return }
                let status = (error as? APIError)?.status ?? 0
                let again = status == 0 || status >= 500 || status == 408 || status == 429
                if picture.image == nil {
                    spinner.stopAnimating()
                    note.text = again ? "Не удалось загрузить изображение. Повторяю загрузку…"
                        : status == 404 ? "Файл арта не найден." : "Не удалось загрузить изображение."
                }
                guard again else { return }
                try? await Task.sleep(for: .seconds(wait))
                wait = min(10, wait * 2)
            }
        }
    }
}
