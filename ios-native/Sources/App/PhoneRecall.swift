import Foundation

/// Память аккаунта и базы знаний для модели телефона. Факты хранятся на телефоне копией и действуют без ПК; базы знаний
/// ищет ПК.
extension AppModel {
    // MARK: - Память

    /// Обновляет копию памяти с ПК и отправляет туда то, что просили запомнить или забыть без связи.
    func refreshPhoneMemory() async {
        guard preview == nil, !offline, let api, let owner = user?.id else { return }
        let store = self.store
        func current() -> Bool { self.api === api && user?.id == owner && self.store === store }
        for item in store.pendingFacts {
            guard current() else { return }
            do {
                switch item {
                case .add(let text):
                    _ = try await api.json("/api/memory", method: "POST", body: ["text": text, "scope": ""])
                case .remove(let id, let version):
                    _ = try await api.json("/api/memory/\(APIClient.pathSafe(id))?version=\(version)", method: "DELETE")
                }
            } catch let error as APIError where [400, 404, 409, 413, 422].contains(error.status) {
                // Факта уже нет, он изменился или ПК такой не примет: спорить не о чем.
            } catch {
                // Нет связи или ПК сломался — уйдёт в другой раз.
                return
            }
            guard current() else { return }
            store.sent(item)
        }
        guard let json = try? await api.json("/api/memory"), current() else { return }
        store.saveMemory(json)
    }

    /// Факты для модели телефона: новые сверху. Пусто — память выключена (в настройках, у модели или в «Инкогнито»).
    func phoneFacts(_ id: String, model: String) -> [String] {
        guard memoryEnabled(model), store.chats[id]?.isTemporary != true, store.memory.enabled else { return [] }
        return store.memory.facts.filter { $0.scope.isEmpty }.map(\.text)
    }

    /// «Запомни…» и «забудь…»: выполняет просьбу и говорит модели, что вышло.
    func memoryRequest(_ id: String, model: String, question: String, upTo end: Int) async -> PhoneFindings {
        guard let request = PhoneFacts.request(question), memoryEnabled(model), store.memory.enabled,
              store.chats[id]?.isTemporary != true, preview == nil else { return PhoneFindings() }
        switch request {
        case .remember: return await rememberFact(id, model: model, question: question, upTo: end)
        case .forget: return await forgetFact(id, model: model, upTo: end)
        }
    }

    private func rememberFact(_ id: String, model: String, question: String, upTo end: Int) async -> PhoneFindings {
        let answer = await askAside(id, model: model, upTo: end, request: PhoneFacts.rememberRequest, maxTokens: 90, grammar: PhoneFacts.factGrammar)
        guard !Task.isCancelled, let fact = answer.flatMap({ PhoneFacts.clean($0) }) ?? PhoneFacts.fallback(question) else { return PhoneFindings() }
        var event = PhoneToolEvent("remember_memory").done(results: 1)
        event["fact"] = fact
        let computer = await liveComputer()
        guard !Task.isCancelled else { return PhoneFindings() }
        if let api = computer {
            do {
                _ = try await api.json("/api/memory", method: "POST", body: ["text": fact, "scope": ""])
                Task { await refreshPhoneMemory() }
            } catch let error as APIError where error.status == 0 {
                store.queue(.add(fact))
            } catch {
                let text = (error as? APIError)?.message ?? "Не удалось сохранить."
                return PhoneFindings(blocks: ["Запомнить не вышло: \(text). Скажи об этом пользователю."],
                                     events: [PhoneToolEvent("remember_memory").done(error: text)])
            }
        } else {
            store.queue(.add(fact))
        }
        return PhoneFindings(blocks: ["Служебно: факт «\(fact)» уже сохранён в памяти. Коротко подтверди это и ответь на остальное, если оно есть."],
                             events: [event])
    }

    private func forgetFact(_ id: String, model: String, upTo end: Int) async -> PhoneFindings {
        let facts = Array(store.memory.facts.filter { $0.scope.isEmpty }.prefix(40))
        guard !facts.isEmpty else {
            return PhoneFindings(blocks: ["Служебно: сохранённых фактов нет, забывать нечего. Скажи об этом."])
        }
        let answer = await askAside(id, model: model, upTo: end, request: PhoneFacts.forgetRequest(facts.map(\.text)), maxTokens: 6,
                                    grammar: PhoneFacts.numberGrammar)
        guard !Task.isCancelled, let number = answer.flatMap({ Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }),
              facts.indices.contains(number - 1) else {
            return PhoneFindings(blocks: ["Служебно: подходящего факта в памяти нет, ничего не удалено. Скажи об этом."])
        }
        let fact = facts[number - 1]
        let computer = await liveComputer()
        guard !Task.isCancelled else { return PhoneFindings() }
        if store.forgetUnsent(fact) {
            // На ПК этого факта ещё нет.
        } else if computer != nil {
            do {
                try await deleteMemory(fact)
                Task { await refreshPhoneMemory() }
            } catch let error as APIError where error.status == 0 {
                store.queue(.remove(fact.id, fact.version))
            } catch {
                return PhoneFindings(blocks: ["Забыть не вышло: \((error as? APIError)?.message ?? "ошибка ПК"). Скажи об этом пользователю."])
            }
        } else {
            store.queue(.remove(fact.id, fact.version))
        }
        return PhoneFindings(blocks: ["Служебно: факт «\(fact.text)» удалён из памяти. Коротко подтверди."],
                             events: [PhoneToolEvent("forget_memory").done(results: 1)])
    }

    /// Служебный вопрос модели посреди разговора: его начало в памяти остаётся. `nil` — не ответила.
    func askAside(_ id: String, model: String, upTo end: Int, request: String, maxTokens: Int, grammar: String) async -> String? {
        var prompt = phonePrompt(id, model: model, upTo: end)
        guard !prompt.pictured else { return nil }
        prompt.messages.append((role: "user", content: request))
        // Два вопроса подряд понимают не все шаблоны: задание дописывается к последнему.
        if prompt.messages.count > 1, prompt.messages[prompt.messages.count - 2].role == "user" {
            prompt.messages.removeLast()
            prompt.messages[prompt.messages.count - 1].content += "\n\n" + request
        }
        let thinking = (phoneAnswerConfig(model, chat: id)["thinking"] as? Bool) ?? false
        let answer = await phone.ask(session: id, messages: prompt.messages,
                                     sampling: .service(maxTokens: maxTokens, thinking: thinking, grammar: grammar), background: false)
        return answer?.text
    }

    // MARK: - Базы знаний

    /// Отрывки из подключённых баз: ищет ПК. `first` — с какого номера идут источники.
    func knowledgeForPhone(_ id: String, question: String, upTo end: Int, free: PhoneRoom) async -> PhoneFindings {
        let selection = KnowledgeSelection(chatMeta[id]?.overrides["knowledge"])
        guard selection.enabled, !selection.collections.isEmpty, preview == nil, store.chats[id]?.isTemporary != true else { return PhoneFindings() }
        guard let api = await liveComputer() else {
            return PhoneFindings(blocks: ["Базы знаний пользователя сейчас недоступны: нет связи с ПК. Если вопрос про них, скажи об этом"
                                          + (selection.strict ? " и не отвечай по памяти." : ".")])
        }
        let asked = (rawChats[id]?.messages ?? []).prefix(end).filter { ($0["role"] as? String) == "user" }.map { ($0["content"] as? String) ?? "" }
        let query = PhoneSearch.fallback(asked.isEmpty ? [question] : asked)
        // Вопрос без слов (одна картинка) — искать нечего.
        guard !query.isEmpty else { return PhoneFindings() }
        lives[id]?.phase = "Поиск в базе знаний…"
        let event = PhoneToolEvent("search_knowledge", query: query)
        do {
            let json = try await api.json("/api/knowledge/search", method: "POST",
                                          body: ["query": query, "collections": selection.collections], timeout: 45)
            let found = ((json["results"] as? [[String: Any]]) ?? []).compactMap(KnowledgeHit.init(json:))
            let room = found.isEmpty ? 0 : await free.tokens()
            guard !Task.isCancelled else { return PhoneFindings() }
            let hits = KnowledgeHit.trim(found, budget: max(400, min(2500, room * 40 / 100)))
            guard !hits.isEmpty else {
                return PhoneFindings(blocks: ["В подключённых базах знаний ничего подходящего не нашлось."
                                              + (selection.strict ? " Скажи об этом и не отвечай по памяти." : "")],
                                     events: [event.done(results: 0)])
            }
            return PhoneFindings(blocks: [KnowledgeHit.block(hits, first: 1, strict: selection.strict)], sources: hits.map(\.source),
                                 events: [event.done(results: hits.count)])
        } catch is CancellationError {
            return PhoneFindings()
        } catch {
            let text = (error as? APIError)?.message ?? error.localizedDescription
            return PhoneFindings(blocks: ["Поиск по базам знаний не удался: \(text). Скажи об этом, если вопрос про них."],
                                 events: [event.done(error: text)])
        }
    }
}
