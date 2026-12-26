import Foundation
import Testing
@testable import SkyfallCore

/// Questions about the page in front, and "the first result" on it.
@Suite struct PageQuestionTests: Sendable {
    private let safari = FrontAppInfo(
        name: "Safari", bundleId: "com.apple.Safari",
        windowTitle: "istanbul hava durumu - Google'da Ara", url: "https://www.google.com/search?q=istanbul+hava+durumu"
    )

    private func results() throws -> [Element] {
        try parseTreeFile(repoRoot().appendingPathComponent("tests/fixtures/google_results_tr_tree.txt"))
    }

    private func args(_ task: String, noVision: Bool = false, image: URL? = nil) -> ActArgs {
        ActArgs(
            task: task, treeFile: nil, image: image, threshold: 0.7, noVision: noVision, shortlist: nil,
            model: URL(fileURLWithPath: "/nonexistent"), litertLib: nil, dispatchDir: nil
        )
    }

    private func decide(_ args: ActArgs, _ elements: [Element], front: FrontAppInfo?, model: any Model) throws -> Decision {
        var timings = Timings()
        var model: (any Model)? = model
        return try cascadeDecide(
            args, elements: elements, frontApp: front, model: &model, timings: &timings, totalStarted: .now()
        )
    }

    private func answer(_ decision: Decision) -> String? {
        if case .answer(let text)? = decision.actions.first { text } else { nil }
    }

    // MARK: The first result

    @Test("The first result is the first link to a page, not a tab, a tool or a page number", arguments: [
        "bu sayfadaki ilk bağlantıya tıkla", "İlk bağlantıya tıkla.", "ilk sonucu aç", "ilk arama sonucuna tıklar mısın",
        "ilk sonuç", "click the first search result", "open the first link", "Click the first result.",
        "Could you open the first link on this page, please?", "çıkan ilk linke tıkla",
    ])
    func firstResult(task: String) throws {
        var timings = Timings()
        let decision = cascadeRules(
            args(task), elements: screenCandidates(try results(), task: task).top, frontApp: safari,
            timings: &timings, totalStarted: .now()
        )
        guard case .click(let element, _, _)? = decision?.actions.first else {
            Issue.record("no click: \(String(describing: decision?.actions))")
            return
        }
        #expect(element.label.hasPrefix("İstanbul Hava Durumu - Meteoroloji"))
    }

    @Test("On a page with more elements than the prompt holds, the first result still comes first")
    func firstResultOnALargePage() throws {
        let filler = (0..<80).map {
            Element(id: "", role: "AXButton", label: "İlk sonuç bağlantısı \($0)", x: 0, y: 0, width: 10, height: 10, enabled: true)
        }
        let screen = screenCandidates(filler + (try results()), task: "ilk sonuç bağlantısına tıkla")
        #expect(screen.top.first?.label.hasPrefix("İstanbul Hava Durumu - Meteoroloji") == true)
        #expect(screen.top.count == maxModelIds)
        #expect(screen.top.count + screen.overflow.count == filler.count + (try results().count))
    }

    @Test("A question about the first result, a no, or a request for another one does not open it", arguments: [
        "ilk sonucun başlığı ne", "what does the first result say", "ilk sonuç nedir", "ilk sonuç ne",
        "ilk bağlantı hangisi", "how do I open the first link", "does the first link go to Wikipedia",
        "is the first result open now", "don't click the first link", "dont click the first link",
        "ilk Hürriyet sonucunu aç", "open the first result from NTV", "go to the first page of results",
        "open my first LinkedIn message", "ilk üç sonucu aç", "open the first three links",
    ])
    func notTheFirstResult(task: String) throws {
        var timings = Timings()
        let decision = cascadeRules(
            args(task), elements: screenCandidates(try results(), task: task).top, frontApp: safari,
            timings: &timings, totalStarted: .now()
        )
        #expect(decision?.element?.label.hasPrefix("İstanbul Hava Durumu - Meteoroloji") != true)
    }

    @Test("A first link that destroys or sends something is confirmed", arguments: [
        ("Delete repository", true), ("Hesabı sil", true), ("KALDIR", true), ("Çöp Sepeti'ne Taşı", true),
        ("Silinen öğeler nasıl bulunur", false), ("Hesabım", false),
    ])
    func riskyFirstLink(label: String, confirmed: Bool) throws {
        let link = Element(id: "a", role: "AXLink", label: label, x: 0, y: 0, width: 10, height: 10, enabled: true)
        var timings = Timings()
        let decision = cascadeRules(args("open the first link"), elements: [link], frontApp: safari, timings: &timings, totalStarted: .now())
        #expect(decision?.needsConfirmation == confirmed)
    }

    private func link(_ label: String, x: Double = 190, y: Double, width: Double = 560, height: Double = 50) -> Element {
        Element(id: "\(label) \(y)", role: "AXLink", label: label, x: x, y: y, width: width, height: height, enabled: true)
    }

    @Test("Google's own links are never the first result", arguments: [
        "Google ana sayfasına git", "Go to Google Home", "Google Home", "Oturum açın", "Sign in",
        "Google uygulamaları", "Google apps", "Arama ayarları", "Search settings", "Change to English",
        "Türkçe kullanmaya devam et", "Dil ayarları", "Tümünü göster", "Show all", "Diğer sorular",
        "People also ask", "Geri bildirim gönder", "Send feedback",
    ])
    func searchPageChrome(label: String) {
        let result = link("Yapay zekâ - Vikipedi", y: 400)
        #expect(contentLinks([link(label, y: 200), result]).map(\.label) == [result.label])
    }

    @Test("A logo, or a link beside the search box, comes after the links of the page")
    func headerLinks() {
        let search = Element(id: "q", role: "AXTextField", label: "Ara", x: 190, y: 126, width: 560, height: 44, enabled: true)
        let logo = link("Doodle", x: 30, y: 60, width: 27, height: 29), account = link("Aytunç", x: 1300, y: 130, width: 90, height: 40)
        let result = link("Yapay zekâ - Vikipedi", y: 400)
        #expect(contentLinks([logo, search, account, result]).map(\.label) == [result.label, "Doodle", "Aytunç"])
        #expect(contentLinks([logo]).map(\.label) == ["Doodle"])
    }

    @Test("The same article in the overview and in the list is no question: the wide one is opened")
    func sameLinkTwice() throws {
        let label = "Yapay zekâ - Vikipedi"
        let page = [link(label, x: 900, y: 260, width: 240), link("Yapay zekâ nedir? - IBM", y: 420), link(label, y: 620)]
        let model = RouteTestModel()
        model.decideResult = ModelDecision(index: 0, p: 0.95)
        let decision = try decide(
            args("Yapay zekâ Vikipedi linkine tıkla", noVision: true), page, front: safari, model: model
        )
        guard case .click(let element, _, _)? = decision.actions.first else {
            Issue.record("no click: \(decision.actions)")
            return
        }
        #expect(element.y == 620)
        #expect(!decision.needsConfirmation)
    }

    @Test("Opening a link needs no second opinion, a link that does something does", arguments: [
        ("Turing testi", true), ("Yapay zekâ - Vikipedi", true), ("Silinen öğeler nasıl bulunur", true),
        ("Hesabı sil", false), ("Delete repository", false), ("Satın al", false), ("Checkout", false), ("Ödeme yap", false),
        ("Gönder", false), ("Submit", false), ("Oturum aç", false), ("Sign in with Google", false), ("Log out", false),
        ("Çıkış yap", false), ("Sepete ekle", false), ("Subscribe", false),
    ])
    func linkSafety(label: String, skipped: Bool) throws {
        let model = RouteTestModel()
        model.decideResult = ModelDecision(index: 0, p: 0.95)
        model.shuffledResult = ModelDecision(index: nil, p: 0.9)
        let decision = try decide(args("şuna git: \(label)", noVision: true), [link(label, y: 300)], front: safari, model: model)
        let clicks = if case .click? = decision.actions.first { true } else { false }
        #expect(clicks == skipped, "\(decision.actions)")
    }

    // MARK: One step and done

    @Test("A click that was all of the request ends it", arguments: [
        ("Turing testi linkine tıkla", "click Turing testi"),
        ("Yapay zekâ Vikipedi linkine tıkla", "click Yapay zekâ - Vikipedi"),
        ("İlk sonuca tıkla", "click İstanbul Hava Durumu - Meteoroloji"), ("ilk sonucu aç", "click MGM"),
        ("ikinci linke tıkla", "click Hürriyet"), ("Gönder düğmesine basar mısın", "click Gönder"),
        ("click the Turing test link", "click Turing test"), ("open the first result", "click MGM"),
        ("Safari'yi aç", "open Safari"),
    ])
    func oneStep(goal: String, step: String) {
        #expect(isDoneInOneStep(goal, done: [step], appName: "Safari"))
    }

    @Test("A request with more to it goes on", arguments: [
        ("Turing testi linkine tıkla ve özetle", "click Turing testi"),
        ("ilk sonucu aç, sonra aşağı kaydır", "click MGM"), ("click Inbox and click the second link", "click Inbox"),
        ("Turing testi linkine tıkla", "click Yapay zekâ"), ("ilk sonuca tıkla", "click Show more"),
        ("search for red shoes", "click Search"), ("Copy the newest receipts into a folder", "click Receipt 1"),
        ("arama kutusuna ankara yaz", "click Ara"), ("Make me a note", "click New Note"),
    ])
    func moreSteps(goal: String, step: String) {
        #expect(!isDoneInOneStep(goal, done: [step], appName: "Safari"))
    }

    @Test("The planner agrees that a Turkish click is done", arguments: [
        ("Turing testi linkine tıkla", "click Turing testi"),
        ("Yapay zekâ Vikipedi linkine tıkla", "click Yapay zekâ - Vikipedi"), ("İlk sonuca tıkla", "click MGM"),
    ])
    func plannerCompletes(goal: String, step: String) throws {
        let next = try planNextStep(goal: goal, done: [step], elements: try results(), appName: "Safari", model: RouteTestModel()).step
        let isComplete = if case .complete = next { true } else { false }
        #expect(isComplete, "\(next)")
    }

    // MARK: What the page is about

    @Test("What a page is about is answered without asking the router", arguments: [
        "bu sayfa ne hakkında", "Bu sayfa neyle ilgili?", "sayfayı özetle", "Bu sayfayı özetler misin",
        "what is this page about", "What's this page about?", "summarize this page", "Can you summarize the article, please?",
    ])
    func pageGist(task: String) throws {
        let model = RouteTestModel()
        model.routeDecision = RouteDecision(route: .click, p: 0.99)
        let decision = try decide(args(task, noVision: true), try results(), front: safari, model: model)
        #expect(answer(decision) == "fake answer", "\(decision.actions)")
    }

    @Test("Other words make it another request", arguments: [
        "sayfayı özetle ve Dana'ya gönder", "don't summarize this page", "open the about page",
        "hakkında sayfasını aç", "what is this", "sayfayı kapat",
    ])
    func notThePageGist(task: String) {
        #expect(!asksWhatPageIsAbout(task))
    }

    @Test("What comes after the first result is not dropped", arguments: [
        "ilk sonucu aç ve özetle", "open the first result and tell me what it says",
    ])
    func firstResultAndMore(task: String) throws {
        var timings = Timings()
        let decision = cascadeRules(args(task), elements: try results(), frontApp: safari, timings: &timings, totalStarted: .now())
        #expect(decision?.element?.label.hasPrefix("İstanbul Hava Durumu - Meteoroloji") == true)
        #expect(decision?.isFirstPart == true)
    }

    @Test("In a longer request the first result is opened once, after what comes before it")
    func firstResultAsALaterStep() throws {
        let goal = "click Ara ve ilk sonucu aç"
        func next(_ done: [String]) throws -> NextStep {
            try planNextStep(goal: goal, done: done, elements: try results(), appName: "Safari", model: RouteTestModel()).step
        }
        guard case .click(let link) = try next(["click Ara"]) else {
            Issue.record("no click")
            return
        }
        #expect(link.label.hasPrefix("İstanbul Hava Durumu - Meteoroloji"))
        guard case .complete = try next(["click Ara", "click \(link.label)"]) else {
            Issue.record("the first result is opened again")
            return
        }
    }

    @Test("A name with an \u{201C}and\u{201D} in it is one step, and only a click on that name finishes it", arguments: [
        ("Siyah ve Beyaz filtresine tıkla", "click Siyah ve Beyaz", true),
        ("click the Black and White filter", "click Black and White", true),
        ("click the Black and White filter and then click Ara", "click Black and White", false),
        ("delete the Black and White photo", "click Black and White", false),
        ("click the Black and White filter", "click Black", false),
    ])
    func connectorInsideAName(goal: String, done: String, finished: Bool) throws {
        let step = try planNextStep(goal: goal, done: [done], elements: try results(), appName: "Photos", model: RouteTestModel()).step
        let isComplete = if case .complete = step { true } else { false }
        #expect(isComplete == finished, "\(step)")
    }

    @Test("A page that names a result like the search engine keeps it")
    func resultsNamedLikeChrome() {
        func link(_ label: String) -> Element {
            Element(id: "", role: "AXLink", label: label, x: 0, y: 0, width: 10, height: 10, enabled: true)
        }
        for label in ["Google Haritalar - Apps on Google Play", "2025 Page Awards", "Next.js by Vercel"] {
            #expect(isContentLink(link(label)), "\(label)")
        }
        for label in ["2. sayfa", "Page 2", "Skip to main content", "GÖRSELLER", "Oturum aç", "3"] {
            #expect(!isContentLink(link(label)), "\(label)")
        }
    }

    // MARK: Questions

    static let questions = [
        "bu sayfanın başlığı nedir", "bu sayfada kaç tane arama sonucu bağlantısı var, say", "sayfada kaç link var",
        "bu sayfada ne yazıyor", "sayfayı özetle", "bu sayfayı kim yazmış", "ilk sonucun başlığı ne",
        "what is the title of this page", "how many links are on this page", "count the search results",
        "summarize this page", "what does this page say",
    ]

    @Test("No rule turns a question into a click or a key", arguments: questions)
    func questionsReachTheModel(task: String) throws {
        var timings = Timings()
        let screen = try results()
        let decision = cascadeRules(args(task), elements: screen, frontApp: safari, timings: &timings, totalStarted: .now())
        #expect(decision == nil, "\(String(describing: decision?.actions))")
        var find = Element(id: "", role: "AXMenuItem", label: "Find…", x: 0, y: 0, width: 0, height: 0, enabled: true)
        find.menu = ["Edit"]
        #expect(menuCommand(task, screen: screen, menus: { [find] }) == nil)
    }

    @Test("A router that leans to an answer answers; one that only guesses it lets a shortcut win", arguments: [0.6, 0.3])
    func unsureAnswer(p: Double) throws {
        let model = RouteTestModel()
        model.routeDecision = RouteDecision(route: .answer, p: p)
        model.keymapDecideResult = ModelDecision(index: 0, p: 0.97)
        let decision = try decide(
            args("bu sayfada kaç tane arama sonucu bağlantısı var, say"), try results(), front: safari, model: model
        )
        if p >= 0.5 {
            #expect(answer(decision) == "fake answer")
        } else {
            guard case .press? = decision.actions.first else {
                Issue.record("\(decision.actions)")
                return
            }
        }
    }

    @Test("The answer is made from the app, the window title, the address and the page")
    func whatTheAnswerReads() throws {
        let text = screenText(try results(), frontApp: safari, windowPid: nil)
        #expect(text.contains("App: Safari"))
        #expect(text.contains("Window title: istanbul hava durumu - Google'da Ara"))
        #expect(text.contains("URL: https://www.google.com/search?q=istanbul+hava+durumu"))
        #expect(text.contains("AccuWeather"))
    }

    @Test("A window with a title and nothing else is enough for an answer, without a picture")
    func titleAlone() throws {
        let model = RouteTestModel()
        model.routeDecision = RouteDecision(route: .answer, p: 0.95)
        model.generateReply = "Başlık: Boş sayfa"
        let front = FrontAppInfo(name: "Safari", bundleId: "com.apple.Safari", windowTitle: "Boş sayfa")
        let decision = try decide(args("bu sayfanın başlığı nedir", noVision: true), [], front: front, model: model)
        #expect(answer(decision) == "Başlık: Boş sayfa")
    }

    /// Finds nothing in a short text and cannot look at pictures.
    private final class TextOnlyModel: Model, @unchecked Sendable {
        var name: String { "text-only" }
        var loadMs: Double { 0 }
        var seesPictures = false
        func ensureReady() throws -> Double { 0 }
        func prepare(_ elements: [ModelElement]) throws -> Double { 0 }
        func decide(_ elements: [ModelElement], task: String, shortlist: Int?) throws -> ModelDecision { ModelDecision(index: nil, p: 0) }
        func ground(image: URL, target: String) throws -> GroundPoint { throw SkyfallError("no pictures") }
        func prepareShuffled(_ elements: [ModelElement]) throws -> Double { 0 }
        func decideShuffled(_ elements: [ModelElement], task: String, shortlist: Int?) throws -> ModelDecision { ModelDecision(index: nil, p: 0) }
        func prepareRouter(appName: String?, summary: String) throws -> Double { 0 }
        func route(_ task: String) throws -> RouteDecision { RouteDecision(route: .answer, p: 0.95) }
        func generate(_ prompt: String, maxTokens: Int) throws -> String {
            prompt.contains("NOT_IN_TEXT") ? "NOT_IN_TEXT" : "The window is called cat.png."
        }
        func answer(image: URL, question: String) throws -> AnswerResult {
            guard seesPictures else { throw SkyfallError("HTTP 400: image_url is not supported") }
            return AnswerResult(text: "A cat.", firstTokenMs: 0, totalMs: 0)
        }
        func verify(label: String, role: String, task: String) throws -> VerifyResult { VerifyResult(text: "no", pYes: 0, firstTokenMs: 0, totalMs: 0) }
    }

    @Test("What only the picture shows is looked at; a model without eyes still says something", arguments: [true, false])
    func pictures(seesPictures: Bool) throws {
        let model = TextOnlyModel()
        model.seesPictures = seesPictures
        let decision = try decide(
            args("what is in this picture", image: repoRoot().appendingPathComponent("tests/fixtures/bench-ui.png")), [],
            front: FrontAppInfo(name: "Preview", bundleId: nil, windowTitle: "cat.png"), model: model
        )
        #expect(answer(decision) == (seesPictures ? "A cat." : "The window is called cat.png."))
    }

    /// A browser that shows a picture still has the text of its own toolbar.
    private func pictureInSafari(_ model: TextOnlyModel, noVision: Bool = false) throws -> Decision {
        let front = FrontAppInfo(
            name: "Safari", bundleId: "com.apple.Safari", windowTitle: "Cat03.jpg 1200×1199 pixels",
            url: "https://upload.wikimedia.org/wikipedia/commons/thumb/3/3a/Cat03.jpg/1200px-Cat03.jpg"
        )
        let toolbar = Array(try results().prefix(8))
        #expect(screenText(toolbar, frontApp: front, windowPid: nil).count >= TREE_ANSWER_MIN_CHARS)
        return try decide(
            args("what is in this picture", noVision: noVision, image: repoRoot().appendingPathComponent("tests/fixtures/bench-ui.png")),
            toolbar, front: front, model: model
        )
    }

    @Test("A picture in a browser is looked at, whatever text is around it", arguments: [true, false])
    func pictureInABrowser(seesPictures: Bool) throws {
        let model = TextOnlyModel()
        model.seesPictures = seesPictures
        #expect(answer(try pictureInSafari(model)) == (seesPictures ? "A cat." : "The window is called cat.png."))
    }

    @Test("An answer about a picture made without looking says so")
    func pictureWithoutVision() throws {
        let decision = try pictureInSafari(TextOnlyModel(), noVision: true)
        #expect(answer(decision) == "The window is called cat.png.")
        #expect(decision.visionSkipped)
    }

    // MARK: Keys

    /// What is pressed when the router picks a key and the model writes `reply`.
    private func pressed(_ task: String, reply: String) throws -> String? {
        let model = RouteTestModel()
        model.routeDecision = RouteDecision(route: .press, p: 0.95)
        model.generateReply = reply
        let decision = try decide(args(task, noVision: true), try results(), front: safari, model: model)
        if case .press(let combo)? = decision.actions.first { return combo.keys }
        return nil
    }

    @Test("Thanks, a goodbye or a hum presses nothing, whatever key the model makes up", arguments: [
        ("thank you", "cmd+n"), ("thank you so much", "cmd+q"), ("mm hmm", "cmd+z"), ("bye bye", "cmd+q"),
        ("ok thank you", "return"), ("Tamam, teşekkür ederim", "return"), ("there you go", "return"),
        ("sağ ol", "right"), ("ok cool", "return"),
    ])
    func inventedKey(task: String, reply: String) throws {
        #expect(try pressed(task, reply: reply) == nil)
    }

    @Test("A key that is asked for is pressed", arguments: [
        ("boşluğa bas", "space"), ("videoyu durdur", "space"), ("silme tuşuna bas", "delete"),
        ("press page down", "pagedown"), ("bir sayfa aşağı", "pagedown"), ("make the text larger", "cmd+="),
    ])
    func askedKey(task: String, reply: String) throws {
        #expect(try pressed(task, reply: reply) == reply)
    }

    // MARK: Turkish letters

    @Test("The dot of a Turkish İ is gone after lowercasing, the dot of a decomposed ż is not")
    func dottedCapitalI() {
        #expect(words("İLK İçerik") == ["ilk", "içerik"])
        #expect(normalizeLabel("İptal") == "iptal")
        #expect(normalizePhrase("İptal") == "iptal")
        #expect(containsPhrase(haystack: "İptal et", needle: "iptal"))
        #expect(parseWebSearch("İstanbul hava durumu ara")?.url.contains("istanbul%20hava") == true)
        #expect(words("Ksia\u{328}z\u{307}ka") == ["książka"])
    }

    // MARK: Live server

    /// Against the server of the settings, for changes to the prompts:
    ///   YONDU_LIVE_MODEL=1 swift test --filter PageQuestionTests
    @Test("The local model answers questions and does what it is told", .enabled(if:
        ProcessInfo.processInfo.environment["YONDU_LIVE_MODEL"] == "1"
    ))
    func liveModel() throws {
        let model = OpenAICompatModel(config: OpenAICompatConfig(apiBase: "http://127.0.0.1:8891/v1"))
        let elements = try results()
        func route(_ task: String) throws -> RouteDecision {
            let screen = screenCandidates(elements, task: task).top
            return try model.routeAndDecide(
                screen.map { ModelElement(role: $0.role, label: $0.label) }, task: task, shortlist: nil,
                appName: "Safari", summary: routerSummary(screen)
            ).route
        }
        _ = try model.prepareRouter(appName: "Safari", summary: routerSummary(elements))
        // Four at a time: one after the other takes a minute and a half.
        let lock = NSLock()
        nonisolated(unsafe) var answers: [String: String] = [:]
        nonisolated(unsafe) var wrong: [String] = []
        DispatchQueue.concurrentPerform(iterations: 4) { worker in
            for (index, task) in Self.questions.enumerated() where index % 4 == worker {
                let decision = try? decide(args(task), elements, front: safari, model: model)
                let route = try? model.route(task).route
                lock.withLock {
                    answers[task] = decision.flatMap(answer)
                    if decision?.route != "answer" || route != .answer { wrong.append("\(task): \(decision?.note ?? "failed")") }
                }
            }
        }
        #expect(wrong.isEmpty)
        for task in Self.questions { print("live:", task, "->", answers[task] ?? "no answer") }
        for (task, wanted) in [
            ("aşağı kaydır", Route.scroll), ("sesle arama yap düğmesine bas", .click), ("Hürriyet sonucuna tıkla", .click),
            ("yeni sekme aç", .press), ("arama kutusuna ankara yaz", .type), ("Notlar uygulamasını aç", .open),
        ] {
            #expect(try route(task).route == wanted, "\(task)")
        }
        #expect(answers["bu sayfanın başlığı nedir"]?.localizedCaseInsensitiveContains("istanbul hava durumu") == true)
        #expect(answers[Self.questions[1]]?.contains("4") == true)
    }
}
