import SwiftUI

/// «Увеличить арт»: модель, масштаб, ход работы и сравнение с оригиналом.
struct StudioUpscaleWindow: View {
    @Environment(AppModel.self) private var model
    let source: StudioJob
    @AppStorage("studio.upscaleModel") private var saved = ""
    @State private var catalog: StudioUpscale?
    @State private var chosen = ""
    @State private var scale = 2
    @State private var job: StudioJob?
    @State private var busy = false
    @State private var before = false
    @State private var problem: String?

    private var pending: Bool { job?.isActive == true }
    private var ready: StudioJob? { job.flatMap { $0.isDone ? $0 : nil } }
    private var fits: Bool { catalog?.fits(source, scale) == true }

    var body: some View {
        VStack(spacing: 12) {
            SheetDismissBar(title: "Увеличить арт") {
                if let ready {
                    CircleIconButton(symbol: "square.and.arrow.up", label: "Поделиться") { Task { await model.studio.share(ready) } }
                }
            }
            picture
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    options
                    if let notice { SettingsNote(text: notice) }
                    if let problem {
                        SettingsNote(text: problem, symbol: "exclamationmark.triangle")
                        if !pending { Button("Повторить загрузку") { Task { await load() } }.buttonStyle(PillButtonStyle()) }
                    }
                }
                .animation(Theme.appear, value: catalog)
                .animation(Theme.appear, value: problem)
                .padding(.horizontal, RowMetrics.cardInset)
                .padding(.bottom, 12)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 340)
            action
                .padding(.horizontal, RowMetrics.cardInset)
                .padding(.bottom, 12)
        }
        .background(Theme.canvas.ignoresSafeArea())
        .task { await load() }
        .task(id: job.map { "\($0.id)|\($0.isActive)" }) { await watch() }
    }

    private var picture: some View {
        ZStack {
            // Оригинал остаётся под результатом: смена не просвечивает фоном.
            StudioComparisonImage(id: source.id)
            if let ready, !before { StudioComparisonImage(id: ready.id).transition(.opacity) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 12)
        .overlay(alignment: .top) {
            if let job, job.isActive {
                HStack(spacing: 8) {
                    WaveText(text: StudioUpscale.phase(job), size: TextSize.note)
                    if let progress = job.progress { Text("\(progress)%").monospacedDigit().foregroundStyle(Theme.ink) }
                }
                .font(.system(size: TextSize.note, weight: .medium))
                .padding(.horizontal, 14)
                .frame(height: 36)
                .background(Theme.surface, in: Capsule())
                .padding(.top, 8)
                .transition(.opacity)
            }
        }
        .overlay(alignment: .bottom) {
            if ready != nil {
                HStack(spacing: 4) {
                    side("Оригинал", active: before) { before = true }
                    side("Результат", active: !before) { before = false }
                }
                .padding(4)
                .background(Theme.surface, in: Capsule())
                .padding(.bottom, 8)
                .transition(.opacity)
            }
        }
        .animation(Theme.appear, value: before)
        .animation(Theme.appear, value: job?.status)
    }

    private func side(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.selection()
            action()
        } label: {
            Text(title)
                .font(.system(size: TextSize.note, weight: .medium))
                .foregroundStyle(active ? Theme.ink : Theme.muted)
                .padding(.horizontal, 16)
                .frame(height: 36)
                .background(active ? Theme.fillActive : .clear, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(PressScaleStyle())
    }

    @ViewBuilder
    private var options: some View {
        if let catalog, !catalog.models.isEmpty {
            SettingsCard {
                ForEach(catalog.models) { item in
                    if item.id != catalog.models.first?.id { CardDivider() }
                    row(item)
                }
            }
            .disabled(busy || pending)
            SettingsCard {
                SegmentRow(title: "Увеличение", choices: [Choice("2", "2×"), Choice("4", "4×")], selected: String(scale)) { scale = Int($0) ?? 2 }
                    .disabled(busy || pending)
                CardDivider()
                ValueRow(title: "Размер", value: "\(source.width) × \(source.height) → \(source.width * scale) × \(source.height * scale)")
            }
        } else if catalog == nil, problem == nil {
            ProgressView().tint(Theme.muted).frame(maxWidth: .infinity).padding(.top, 24)
        }
    }

    private func row(_ item: StudioUpscale.Model) -> some View {
        Button {
            Haptics.selection()
            chosen = item.id
            saved = item.id
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name).font(.system(size: TextSize.body)).foregroundStyle(Theme.ink)
                    if !item.about.isEmpty { Text(item.about).font(.system(size: TextSize.caption)).foregroundStyle(Theme.muted) }
                }
                Spacer(minLength: 8)
                if chosen == item.id { SelectedMark() }
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, RowMetrics.plainLeading)
            .padding(.vertical, 8)
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
    }

    private var notice: String? {
        guard let catalog else { return nil }
        if catalog.models.isEmpty { return "Модели апскейла не найдены в ComfyUI." }
        if !fits { return "Для такого исходника выберите меньший масштаб." }
        if let ready { return "Готово: \(ready.width) × \(ready.height)" }
        return job?.status == "cancelled" ? "Апскейл остановлен" : nil
    }

    @ViewBuilder
    private var action: some View {
        if pending {
            Button("Остановить") { Task { await stop() } }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(busy || job?.status == "preparing")
        } else {
            Button("Увеличить \(scale)×") { Task { await start() } }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(busy || chosen.isEmpty || !fits)
        }
    }

    // MARK: - Работа

    private func load() async {
        problem = nil
        if model.preview != nil {
            catalog = StudioUpscale(json: ["models": [["id": "a", "name": "UltraSharp", "description": "Чёткие линии"], ["id": "b", "name": "Remacri", "description": "Мягкие текстуры"]],
                                           "max_side": 8192, "max_pixels": 40_000_000, "max_native_pixels": 40_000_000] as [String: Any])
            chosen = "a"
            return
        }
        guard let api = model.api else { return }
        do {
            let found = StudioUpscale(json: try await api.json("/api/images/upscalers", timeout: 20))
            let history = try await api.json("/api/images", timeout: 20)
            let jobs = ((history["jobs"] as? [[String: Any]]) ?? []).compactMap(StudioJob.init(json:))
            catalog = found
            if chosen.isEmpty { chosen = found.models.first { $0.id == saved }?.id ?? found.models.first?.id ?? "" }
            if job == nil, let existing = StudioUpscale.existing(of: source.id, in: jobs) {
                job = existing
                chosen = existing.upscaleModel ?? chosen
                scale = existing.upscaleScale ?? scale
            }
        } catch is CancellationError {
        } catch {
            problem = (error as? APIError)?.message ?? "Не удалось загрузить модели апскейла."
        }
    }

    private func start() async {
        guard !busy, !pending, let api = model.api else { return }
        busy = true
        defer { busy = false }
        problem = nil
        Haptics.tap()
        do {
            let answer = try await api.json("/api/images/\(APIClient.pathSafe(source.id))/upscale", method: "POST",
                                            body: ["model": chosen, "scale": scale], timeout: 90)
            job = StudioJob(json: ChatConfig.dict(answer["job"]))
            before = false
            await model.studio.refreshJobs()
        } catch {
            problem = (error as? APIError)?.message ?? "Не удалось начать апскейл."
            Haptics.error()
        }
    }

    private func stop() async {
        guard !busy, let job, let api = model.api else { return }
        busy = true
        defer { busy = false }
        Haptics.tap()
        do {
            _ = try await api.json("/api/images/\(APIClient.pathSafe(job.id))/stop", method: "POST", timeout: 30)
            try await refresh(job.id, api)
        } catch {
            problem = (error as? APIError)?.message ?? "Не удалось остановить апскейл."
        }
    }

    private func refresh(_ id: String, _ api: APIClient) async throws {
        let answer = try await api.json("/api/images/\(APIClient.pathSafe(id))", timeout: 20)
        guard let fresh = StudioJob(json: ChatConfig.dict(answer["job"])), job?.id == id else { return }
        if fresh != job { job = fresh }
    }

    /// Ход работы, пока она идёт.
    private func watch() async {
        while !Task.isCancelled, let id = job?.id, pending, let api = model.api {
            do {
                try await Task.sleep(for: .milliseconds(800))
                try await refresh(id, api)
                if problem != nil, !busy { problem = nil }
            } catch is CancellationError {
                return
            } catch {
                problem = (error as? APIError)?.message ?? "Нет связи с компьютером."
                try? await Task.sleep(for: .seconds(1.2))
            }
        }
        guard !Task.isCancelled, let job, !job.isActive else { return }
        if let error = job.error, !error.isEmpty { problem = error }
        await model.studio.refreshJobs()
    }
}
