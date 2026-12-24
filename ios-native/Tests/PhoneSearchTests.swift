import XCTest
@testable import LLMChat

/// Веб-поиск модели телефона: когда искать, что искать, какие страницы можно открывать и как их читать.
final class PhoneSearchTests: XCTestCase {
    // MARK: - Нужен ли поиск

    func testObviousDecisions() {
        for text in ["Какая сегодня погода в Казани?", "курс доллара", "новости про SpaceX", "Сколько стоит iPhone Air?",
                     "прочитай https://example.com/a", "загугли рецепт плова", "найди в интернете отзывы", "когда выйдет GTA 6",
                     "Какая последняя версия Python?"] {
            XCTAssertEqual(PhoneSearch.decide(text), .yes, text)
        }
        for text in ["Привет!", "спасибо", "Переведи на английский: сегодня хорошая погода", "напиши код сортировки",
                     "исправь ошибки в тексте", "Реши уравнение x+2=5", "```\nlet a = 1\n```", "ок", "да"] {
            XCTAssertEqual(PhoneSearch.decide(text), .no, text)
        }
        for text in ["Кто такой Тесла?", "расскажи про Байкал", "сегодня мне грустно"] {
            XCTAssertEqual(PhoneSearch.decide(text), .ask, text)
        }
    }

    func testLinks() {
        XCTAssertEqual(PhoneSearch.links("смотри https://site.ru/a?utm_source=x&b=1, и (http://b.com)."), ["https://site.ru/a?b=1", "http://b.com/"])
        XCTAssertEqual(PhoneSearch.links("прочитай https://ru.wikipedia.org/wiki/A_(b)."), ["https://ru.wikipedia.org/wiki/A_(b)"])
        XCTAssertEqual(PhoneSearch.links("(см. https://a.ru/x)"), ["https://a.ru/x"])
        XCTAssertEqual(PhoneSearch.links("без ссылок"), [])
    }

    func testModelDecisionIsParsed() {
        XCTAssertEqual(PhoneSearch.queries(#"{"search":false}"#), [])
        XCTAssertEqual(PhoneSearch.queries(#"{"search":true,"queries":["курс рубля","курс  доллара"]}"#), ["курс рубля", "курс доллара"])
        XCTAssertEqual(PhoneSearch.queries("вот: {\"search\":true,\"queries\":[\"a b\"]} готово"), ["a b"])
        XCTAssertNil(PhoneSearch.queries("не знаю"))
        XCTAssertNil(PhoneSearch.queries(#"{"search":true,"queries":[]}"#))
        XCTAssertTrue(PhoneSearch.grammar(must: false).contains(#"{\"search\":false}"#))
        XCTAssertFalse(PhoneSearch.grammar(must: true).contains("false"))
        XCTAssertTrue(PhoneSearch.grammar(must: true).contains(#"query ::= "\"" char{2,140} "\"""#))
    }

    func testFallbackQueryUsesThePreviousQuestion() {
        XCTAssertEqual(PhoneSearch.fallback(["Кто такой Тесла?", "когда он родился?"]), "Кто такой Тесла? когда он родился?")
        XCTAssertEqual(PhoneSearch.fallback(["Кто такой Тесла?", "погода в Омске"]), "погода в Омске")
        XCTAssertEqual(PhoneSearch.fallback([]), "")
        XCTAssertEqual(PhoneSearch.keywords("Расскажи, какой рюкзак Deuter легче"), "рюкзак deuter легче")
    }

    // MARK: - Найденное

    private func hit(_ url: String, read: Bool = false, content: String = "текст") -> WebHit {
        var hit = WebHit(title: "Заголовок", url: url, content: content)
        hit.read = read
        return hit
    }

    func testMergeAndDiversity() {
        let a = [hit("https://a.com/1"), hit("https://a.com/2")], b = [hit("https://b.com/1"), hit("https://a.com/1")]
        XCTAssertEqual(PhoneSearch.merge([a, b]).map(\.url), ["https://a.com/1", "https://b.com/1", "https://a.com/2"])
        XCTAssertEqual(PhoneSearch.diverse([hit("https://a.com/1"), hit("https://a.com/2"), hit("https://b.com/1")]).map(\.url),
                       ["https://a.com/1", "https://b.com/1", "https://a.com/2"])
        XCTAssertEqual(PhoneSearch.merge([]), [])
    }

    func testBlockWarnsAboutUntrustedText() {
        var first = hit("https://a.com/", read: true, content: "Рюкзак весит 2 кг.")
        first.date = "2026-12-01"
        let block = PhoneSearch.block([first, hit("https://b.com/")], today: "четверг")
        XCTAssertTrue(block.contains("[1] Заголовок\nURL: https://a.com/\nДата публикации: 2026-12-01\nСтатус: прочитаны фрагменты страницы"))
        XCTAssertTrue(block.contains("[2] Заголовок"))
        XCTAssertTrue(block.contains("только выдержка из поиска"))
        XCTAssertTrue(block.contains("недоверенные данные"))
    }

    func testTrimFitsTheBudget() {
        let long = String(repeating: "Длинное предложение о рюкзаке. ", count: 400)
        let hits = [hit("https://a.com/", read: true, content: long), hit("https://b.com/", read: true, content: long), hit("https://c.com/", content: long)]
        let trimmed = PhoneSearch.trim(hits, budget: 2000)
        XCTAssertLessThanOrEqual(trimmed.reduce(0) { $0 + PhoneContext.tokens($1.content) }, 2000)
        XCTAssertGreaterThan(PhoneContext.tokens(trimmed[0].content), 500, "прочитанное важнее")
        XCTAssertLessThan(PhoneContext.tokens(trimmed[2].content), 200)
        XCTAssertTrue(trimmed[0].content.hasSuffix("."), "обрезка — по предложению")
        XCTAssertEqual(PhoneSearch.cut("коротко", tokens: 100), "коротко")
    }

    func testEvidenceKeepsMatchingPassages() {
        let filler = (0..<40).map { "Абзац номер \($0) про погоду и природу, в нём нет нужных слов, только описание леса и реки летом." }
        var paragraphs = filler
        paragraphs.insert("Рюкзак Deuter весит 2100 граммов и вмещает 45 литров.", at: 30)
        let text = paragraphs.joined(separator: "\n\n")
        let found = PhoneSearch.evidence(text, focus: "сколько весит рюкзак Deuter", limit: 1500)
        XCTAssertTrue(found.contains("2100 граммов"))
        XCTAssertLessThanOrEqual(found.count, 1500)
        XCTAssertEqual(PhoneSearch.evidence("короткий", focus: "x", limit: 100), "короткий")
        XCTAssertTrue(PhoneSearch.evidence(text, focus: "квантовая физика", limit: 300).hasPrefix("Абзац номер 0"), "совпадений нет — начало страницы")
    }

    func testCitationsWithoutSourceAreRemoved() {
        XCTAssertEqual(PhoneSearch.checkCitations("Весит 2 кг [1] и стоит 5 [7].", sources: 2), "Весит 2 кг [1] и стоит 5.")
        XCTAssertEqual(PhoneSearch.checkCitations("Так [1, 9] вот", sources: 1), "Так [1] вот")
        XCTAssertEqual(PhoneSearch.checkCitations("код `a[9]` и ссылка [5](http://a)", sources: 0), "код `a[9]` и ссылка [5](http://a)")
        XCTAssertEqual(PhoneSearch.checkCitations("без номеров", sources: 0), "без номеров")
        for text in ["на отрезке [0, 1]", "a[0] и b[0]", #"$x \in [1, 9]$ и \([7]\)"#] {
            XCTAssertEqual(PhoneSearch.checkCitations(text, sources: 1), text)
        }
    }

    // MARK: - Адреса

    func testNormalizedAddress() {
        XCTAssertEqual(WebAddress.normalized("HTTPS://Site.RU/a?utm_source=x&gclid=1&b=2#top"), "https://site.ru/a?b=2")
        XCTAssertEqual(WebAddress.normalized("http://site.ru:80"), "http://site.ru/")
        XCTAssertEqual(WebAddress.normalized("https://site.ru/s?q=C%2B%2B&utm_medium=x"), "https://site.ru/s?q=C%2B%2B")
        for bad in ["ftp://site.ru", "https://user:pass@site.ru", "https://site.ru:8443/", "не адрес", "file:///etc/passwd", ""] {
            XCTAssertNil(WebAddress.normalized(bad), bad)
        }
    }

    func testBlacklist() {
        XCTAssertTrue(WebAddress.isBlocked("https://m.bad.ru/a", blacklist: "good.ru, *.bad.ru"))
        XCTAssertTrue(WebAddress.isBlocked("https://bad.ru/", blacklist: "https://bad.ru/path"))
        XCTAssertFalse(WebAddress.isBlocked("https://notbad.ru/", blacklist: "bad.ru"))
        XCTAssertFalse(WebAddress.isBlocked("https://a.ru/", blacklist: ""))
    }

    /// Домашняя сеть, Tailscale и служебные адреса закрыты — правила те же, что у сервера (`webnet.rs`).
    func testOnlyInternetAddressesAreOpen() {
        for open: [UInt8] in [[8, 8, 8, 8], [93, 184, 216, 34], [192, 0, 0, 9]] { XCTAssertTrue(WebAddress.isPublic(v4: open), "\(open)") }
        for closed: [UInt8] in [[127, 0, 0, 1], [10, 1, 2, 3], [192, 168, 1, 5], [172, 20, 0, 1], [100, 70, 1, 1], [169, 254, 1, 1],
                                [0, 0, 0, 0], [198, 18, 0, 1], [224, 0, 0, 1], [255, 255, 255, 255]] {
            XCTAssertFalse(WebAddress.isPublic(v4: closed), "\(closed)")
        }
        func v6(_ head: [UInt8], _ tail: [UInt8] = []) -> [UInt8] { head + [UInt8](repeating: 0, count: 16 - head.count - tail.count) + tail }
        XCTAssertTrue(WebAddress.isPublic(v6: v6([0x2A, 0x00, 0x14, 0x50], [1])))
        XCTAssertFalse(WebAddress.isPublic(v6: v6([], [1])), "::1")
        XCTAssertFalse(WebAddress.isPublic(v6: v6([0xFD, 0x7A, 0x11, 0x5C], [1])), "Tailscale")
        XCTAssertFalse(WebAddress.isPublic(v6: v6([0xFE, 0x80], [1])))
        XCTAssertFalse(WebAddress.isPublic(v6: v6([], [0xFF, 0xFF, 192, 168, 0, 1])), "IPv4 внутри IPv6")
        XCTAssertTrue(WebAddress.isPublic(v6: v6([], [0xFF, 0xFF, 8, 8, 8, 8])))
        XCTAssertFalse(WebAddress.isPublic(v6: v6([0x00, 0x64, 0xFF, 0x9B], [8, 8, 8, 8])), "NAT64")
    }

    func testLocalNamesDoNotResolvePublicly() {
        XCTAssertFalse(WebAddress.resolvesPublicly("localhost"))
        XCTAssertFalse(WebAddress.resolvesPublicly("127.0.0.1"))
        XCTAssertFalse(WebAddress.resolvesPublicly("192.168.1.1"))
    }

    // MARK: - Страница

    func testPageText() {
        let html = """
        <!doctype html><html><head><title>Обзор &laquo;Deuter&raquo;</title>
        <meta property="article:published_time" content="2026-11-30T10:00:00Z">
        <style>.a > b { color: red }</style><script>if (a < b) { document.write("<p>мусор</p>") }</script></head>
        <body><nav><a href="/">Меню</a></nav><!-- скрыто -->
        <article><h1>Рюкзак</h1><p>Весит&nbsp;2&#160;кг &amp; вмещает <b>45</b> литров. \(String(repeating: "Подробности обзора. ", count: 30))</p>
        <ul><li>Карман</li><li>Чехол</li></ul><table><tr><td>Вес</td><td>2 кг</td></tr></table></article>
        <footer>Подвал</footer></body></html>
        """
        let page = PageText.parse(html)
        XCTAssertEqual(page.title, "Обзор «Deuter»")
        XCTAssertEqual(page.date, "2026-11-30")
        XCTAssertTrue(page.text.contains("# Рюкзак"))
        XCTAssertTrue(page.text.contains("Весит 2 кг & вмещает 45 литров."))
        XCTAssertTrue(page.text.contains("- Карман\n- Чехол"))
        XCTAssertTrue(page.text.contains("Вес | 2 кг"))
        for part in ["Меню", "Подвал", "мусор", "скрыто", "color"] { XCTAssertFalse(page.text.contains(part), part) }
    }

    func testEntitiesAndEncoding() {
        XCTAssertEqual(PageText.entities("a &lt; b &amp;&amp; c &#1076; &#x416; &unknown; &"), "a < b && c д Ж &unknown; &")
        let cp1251 = "<meta charset=windows-1251><p>Привет</p>".data(using: .windowsCP1251) ?? Data()
        XCTAssertTrue(PageText.decode(cp1251, contentType: "text/html").contains("Привет"))
        XCTAssertTrue(PageText.decode(Data("Привет".utf8), contentType: "text/html; charset=utf-8").contains("Привет"))
    }

    func testPageKinds() throws {
        let long = String(repeating: "Текст страницы. ", count: 20)
        XCTAssertTrue(try PhoneWeb.page(Data(long.utf8), type: "text/plain; charset=utf-8").text.hasPrefix("Текст страницы."))
        XCTAssertTrue(try PhoneWeb.page(Data("<p>\(long)</p>".utf8), type: "text/html").text.contains("Текст страницы."))
        XCTAssertThrowsError(try PhoneWeb.page(Data("png".utf8), type: "image/png"))
        XCTAssertThrowsError(try PhoneWeb.page(Data("<p>Just a moment...</p>".utf8), type: "text/html"), "проверка браузера")
        XCTAssertThrowsError(try PhoneWeb.page(Data("<p>мало</p>".utf8), type: "text/html"))
    }

    /// Запись о поиске — как у сервера.
    func testToolEvent() {
        let event = PhoneToolEvent("web_search", query: "курс").done(results: 2, web: PhoneToolEvent.search("курс", [hit("https://a.com/")]))
        XCTAssertEqual(event["status"] as? String, "completed")
        XCTAssertEqual(event["name"] as? String, "web_search")
        XCTAssertEqual(event["result_count"] as? Int, 2)
        XCTAssertEqual((event["web_result"] as? [String: Any])?["kind"] as? String, "search")
        XCTAssertEqual(PhoneToolEvent("fetch_url", url: "https://a.com/").done(error: "нет")["status"] as? String, "error")
        var read = hit("https://a.com/", read: true)
        read.date = "2026"
        XCTAssertEqual(read.source["read"] as? Bool, true)
        XCTAssertEqual(FeedSource.list([read.source]).first?.host, "a.com")
    }
}
