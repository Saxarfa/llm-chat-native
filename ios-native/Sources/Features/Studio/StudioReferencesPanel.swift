import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

extension StudioFile {
    init(photo: PhotosPickerItem) {
        self.init {
            guard let data = try await photo.loadTransferable(type: Data.self) else {
                throw APIError(status: 0, message: "Не удалось загрузить фото из галереи.")
            }
            return data
        }
    }
}

/// Референсы FLUX 3 Klein: порядок (он же номер в теге), загрузка и арты студии (`StudioKleinReferences.tsx`).
struct StudioReferencesPanel: View {
    @Environment(AppModel.self) private var model
    let done: () -> Void
    @State private var choosingPhotos = false
    @State private var choosingFiles = false
    @State private var photos: [PhotosPickerItem] = []

    var body: some View {
        let studio = model.studio
        let room = StudioKlein.referenceLimit - studio.draft.references.count
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                SheetHeader(title: "Референсы", subtitle: "\(studio.draft.references.count) из \(StudioKlein.referenceLimit)",
                            busy: studio.uploadingReference)
                Group {
                    if !studio.draft.references.isEmpty { list.transition(.opacity) }
                    HStack(spacing: 8) {
                        WideButton(title: "Из «Фото»", symbol: "photo") { choosingPhotos = true }
                        WideButton(title: "Из файлов", symbol: "folder") { choosingFiles = true }
                    }
                    .disabled(room <= 0 || studio.uploadingReference)
                    .opacity(room <= 0 || studio.uploadingReference ? 0.4 : 1)
                    if let error = studio.error { SettingsNote(text: error, symbol: "exclamationmark.circle") }
                    if !studio.completed.isEmpty {
                        SectionCaption(text: "Арты студии")
                        arts
                    }
                }
                .disabled(!studio.canReuse)
                .padding(.horizontal, RowMetrics.cardInset)
            }
            .padding(.bottom, 32)
            .animation(Theme.appear, value: studio.draft.references)
            .animation(Theme.appear, value: studio.error)
            .animation(Theme.appear, value: studio.uploadingReference)
        }
        // `.compatible` — снимок iPhone приходит в JPEG: HEIC сервер не принимает.
        .photosPicker(isPresented: $choosingPhotos, selection: $photos, maxSelectionCount: max(1, room),
                      matching: .images, preferredItemEncoding: .compatible)
        .fileImporter(isPresented: $choosingFiles, allowedContentTypes: [.png, .jpeg, .webP], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { Task { await studio.addReferences(urls.map { StudioFile(url: $0) }) } }
        }
        .onChange(of: photos) { _, items in
            guard !items.isEmpty else { return }
            photos = []
            Task { await studio.addReferences(items.map { StudioFile(photo: $0) }) }
        }
    }

    private var list: some View {
        SettingsCard {
            ForEach(StudioKlein.rows(model.studio.draft.references)) { item in
                if item.index > 0 { CardDivider() }
                row(item.index, item.reference)
            }
        }
    }

    private func row(_ index: Int, _ reference: StudioReference) -> some View {
        let studio = model.studio
        let tag = StudioKlein.referenceTag(index)
        return HStack(spacing: 0) {
            Button {
                studio.insertTag(tag)
                done()
            } label: {
                HStack(spacing: 12) {
                    StudioReferenceThumb(reference: reference, index: index, side: 48)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(tag).font(.system(size: TextSize.body)).foregroundStyle(Theme.ink)
                        if reference.width > 0, reference.height > 0 {
                            Text(verbatim: "\(reference.width) × \(reference.height)")
                                .font(.system(size: TextSize.caption).monospacedDigit())
                                .foregroundStyle(Theme.subtle)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Вставить тег \(tag)")
            Menu {
                Button("Вставить тег", icon: "text.badge.plus") {
                    studio.insertTag(tag)
                    done()
                }
                if index > 0 {
                    Button("Сдвинуть выше", icon: "arrow.up") { studio.moveReference(from: index, to: index - 1) }
                }
                if index < studio.draft.references.count - 1 {
                    Button("Сдвинуть ниже", icon: "arrow.down") { studio.moveReference(from: index, to: index + 1) }
                }
                Button("Удалить референс", icon: "trash", role: .destructive) { studio.removeReference(at: index) }
            } label: {
                LineIcon("ellipsis", size: IconSize.action)
                    .foregroundStyle(Theme.muted)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .menuOrder(.fixed)
            .accessibilityLabel("Действия с референсом \(index)")
        }
        .padding(.leading, 16)
        .padding(.trailing, 4)
        .padding(.vertical, 8)
    }

    private var arts: some View {
        let studio = model.studio
        return ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 8) {
                ForEach(studio.completed.prefix(30)) { job in
                    let index = studio.draft.references.firstIndex { $0.jobID == job.id }
                    Button {
                        if let index { studio.removeReference(at: index) } else { studio.addReference(job) }
                    } label: {
                        StudioThumb(id: job.id)
                            .frame(width: 72, height: 72)
                            .clipShape(RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: Radius.small, style: .continuous)
                                .strokeBorder(index == nil ? Color.clear : Theme.ink, lineWidth: 2))
                    }
                    .buttonStyle(PressScaleStyle())
                    .accessibilityLabel("Арт \(job.prompt.prefix(40))")
                    .accessibilityAddTraits(index == nil ? [] : .isSelected)
                }
            }
            .padding(.vertical, 2)
        }
        // Лента уходит за край экрана, а не обрезается по полям.
        .contentMargins(.horizontal, RowMetrics.cardInset, for: .scrollContent)
        .padding(.horizontal, -RowMetrics.cardInset)
        .frame(height: 76)
    }
}

/// Квадрат референса с его номером.
struct StudioReferenceThumb: View {
    @Environment(AppModel.self) private var model
    let reference: StudioReference
    let index: Int
    let side: CGFloat
    @State private var loaded: (id: String, image: UIImage)?

    /// Готовая миниатюра видна с первого кадра, прежняя к другому референсу не переходит.
    private var image: UIImage? {
        if let loaded, loaded.id == reference.id { return loaded.image }
        let key = reference.jobID.map { "art:\($0):t" } ?? "ref:\(reference.id):t"
        return ImageStore.image(key).map(StudioThumb.square)
    }

    var body: some View {
        Theme.surface
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                }
            }
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.small, style: .continuous).strokeBorder(Theme.line))
            .overlay(alignment: .bottomTrailing) {
                Text(String(index))
                    .font(.system(size: TextSize.micro, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .frame(minWidth: 16, minHeight: 16)
                    .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: Radius.tiny, style: .continuous))
                    .padding(2)
            }
            .task(id: reference.id) {
                guard loaded?.id != reference.id else { return }
                let picture = await model.studio.referenceImage(reference, large: false)
                if !Task.isCancelled { loaded = picture.map { (reference.id, StudioThumb.square($0)) } }
            }
    }
}
