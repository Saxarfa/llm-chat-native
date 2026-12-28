import SwiftUI

struct AgentTreeSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    private struct Branch: Identifiable {
        let value: AgentSession
        let depth: Int
        var id: String { value.id }
    }

    private var branches: [Branch] {
        let agent = model.agent
        guard let list = agent.projects.first(where: { AgentText.sameFolder(agent.folder, $0.folder) })?.sessions,
              var root = agent.session else { return [] }
        var parents = Set<String>()
        while let parent = list.first(where: { $0.id == root })?.parent, parents.insert(parent).inserted {
            root = parent
        }
        var seen = Set<String>()
        var result: [Branch] = []
        func add(_ id: String, _ depth: Int) {
            guard seen.insert(id).inserted else { return }
            if let current = list.first(where: { $0.id == id }) {
                result.append(Branch(value: current, depth: depth))
            }
            for child in list where child.parent == id { add(child.id, depth + 1) }
        }
        add(root, 0)
        return result
    }

    var body: some View {
        let agent = model.agent
        VStack(spacing: 0) {
            SheetHeader(title: "Дерево сессии", busy: agent.opening)
            ScrollView {
                SettingsCard {
                    if branches.isEmpty { Text(agent.title).foregroundStyle(Theme.ink).padding() }
                    ForEach(branches) { branch in
                        Button {
                            guard let folder = agent.folder else { return }
                            Task { if await agent.open(folder, session: branch.id) { dismiss() } }
                        } label: {
                            HStack {
                                if branch.depth > 0 { LineIcon("arrow.triangle.branch", size: IconSize.inline) }
                                Text(branch.value.title).lineLimit(2)
                                Spacer()
                                if branch.id == agent.session { SelectedMark() }
                            }
                            .foregroundStyle(Theme.ink)
                            .padding(.leading, CGFloat(min(branch.depth, 5)) * 12)
                            .padding(.horizontal, 14).frame(minHeight: 54)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(RowPressStyle())
                        .disabled(agent.opening)
                    }
                }
                .padding(.horizontal, RowMetrics.cardInset)
            }
        }
        .task { await agent.loadProjects() }
        .presentationDetents([.medium, .large])
    }
}

struct AgentPreferencesSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var memory = false
    @State private var original: String?
    @State private var initialMemory = false
    @State private var problem: String?
    @State private var busy = false

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: "Указания и память", busy: busy)
            ScrollView {
                if original == nil, let problem {
                    VStack(spacing: 14) {
                        Text(problem).foregroundStyle(Theme.danger)
                        Button("Повторить") { Task { await update(save: false) } }.buttonStyle(PillButtonStyle())
                    }
                    .padding(.bottom, 8)
                }
                VStack(alignment: .leading, spacing: 16) {
                    SectionCaption(text: "Указания для всех моделей")
                    TextEditor(text: $text)
                        .scrollContentBackground(.hidden)
                        .padding(12)
                        .frame(height: 200)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: Radius.large))
                    SettingsCard {
                        ToggleRow(title: "Память проектов для GPT", isOn: memory) { memory = $0 }
                    }
                    SettingsNote(text: "Изменения действуют для новых сессий на телефоне и компьютере.")
                    if original != nil, let problem { Text(problem).foregroundStyle(Theme.danger) }
                    Button("Сохранить") { Task { await update(save: true) } }
                        .buttonStyle(.borderedProminent)
                        .disabled(text.count > 20_000 || (text == original && memory == initialMemory))
                }
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, RowMetrics.cardInset)
                .disabled(original == nil || busy)
            }
        }
        .task { await update(save: false) }
        // Набранные указания не теряются от случайного свайпа окна вниз.
        .interactiveDismissDisabled(original != nil && (busy || text != original || memory != initialMemory))
    }

    private func update(save: Bool) async {
        guard !busy, model.preview == nil, let api = model.api else { return }
        problem = nil
        busy = true
        defer { busy = false }
        do {
            var values: [String: Any] = [:]
            if save && original != text { values["text"] = text }
            if save && initialMemory != memory { values["memoryForGpt"] = memory }
            let result = try await api.json("/api/agent/told", method: save ? "POST" : "GET", body: save ? values : nil)
            if save { dismiss(); return }
            text = result["text"] as? String ?? ""
            original = text
            memory = result["memoryForGpt"] as? Bool ?? false
            initialMemory = memory
        } catch { problem = (error as? APIError)?.message ?? "Не удалось обновить настройки." }
    }
}
