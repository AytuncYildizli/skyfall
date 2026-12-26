import Foundation
import Testing
@testable import SkyfallCore

@Suite struct TurkishVoiceTests {
    private func makeIndex() -> AppIndex {
        AppIndex(scanDirs: [], running: [
            AppRef(bundleId: "net.whatsapp.WhatsApp", name: "WhatsApp", url: "/Applications/WhatsApp.localized/WhatsApp.app"),
            AppRef(bundleId: "com.apple.Safari", name: "Safari", url: "/System/Applications/Safari.app"),
            AppRef(bundleId: "com.tinyspeck.slackmacgap", name: "Slack", url: "/Applications/Slack.app"),
            AppRef(bundleId: "com.google.Chrome", name: "Google Chrome", url: "/Applications/Google Chrome.app"),
            AppRef(bundleId: "com.apple.Terminal", name: "Terminal", url: "/System/Applications/Utilities/Terminal.app"),
            AppRef(bundleId: "com.apple.Notes", name: "Notes", url: "/System/Applications/Notes.app"),
            AppRef(bundleId: "com.apple.systempreferences", name: "System Settings", url: "/System/Applications/System Settings.app"),
            AppRef(bundleId: "com.apple.calculator", name: "Calculator", url: "/System/Applications/Calculator.app"),
        ])
    }

    @Test func cleanDisplayNameStripsInvisibleBidiCharacters() {
        #expect(AppIndex.cleanDisplayName("\u{200E}WhatsApp") == "WhatsApp")
        #expect(AppIndex.cleanDisplayName("\u{200F}\u{FEFF}  Safari \u{200E}") == "Safari")
        #expect(AppIndex.cleanDisplayName("\u{200E}") == "")
    }

    @Test func scansLocalizedSubdirectoryAndCleansBundleName() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("yondu-appindex-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let contents = root.appendingPathComponent("WhatsApp.localized/WhatsApp.app/Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleIdentifier": "net.whatsapp.WhatsApp",
            "CFBundleDisplayName": "\u{200E}WhatsApp",
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))

        let index = AppIndex(scanDirs: [root], running: [])
        for spoken in [
            "WhatsApp", "\u{200E}WhatsApp", "vatsap", "vatsapı", "vatsapi", "what's up", "what\u{2019}s up", "whats up",
        ] {
            guard case .found(let app) = index.resolveHeard(spoken) else {
                Issue.record("Expected \(spoken) to be found inside WhatsApp.localized")
                continue
            }
            #expect(app.bundleId == "net.whatsapp.WhatsApp")
            #expect(app.name == "WhatsApp")
            #expect(app.url?.hasSuffix("/WhatsApp.localized/WhatsApp.app") == true)
        }
    }

    @Test func aQuestionWithWhatDoesNotNameWhatsApp() {
        let toggle = Element(
            id: "e0", role: "AXCheckBox", label: "WhatsApp", x: 0, y: 0, width: 10, height: 10, enabled: true
        )
        #expect(requestNamesElement(task: "turn on WhatsApp", element: toggle))
        #expect(!requestNamesElement(task: "what does this switch do", element: toggle))
    }

    @Test func resolvesTurkishInflectedAppNames() {
        let index = makeIndex()
        let cases: [(String, String)] = [
            ("WhatsApp'ı", "net.whatsapp.WhatsApp"),
            ("WhatsApp\u{2019}ı", "net.whatsapp.WhatsApp"),
            ("whatsappı", "net.whatsapp.WhatsApp"),
            ("WHATSAPP'I", "net.whatsapp.WhatsApp"),
            ("Safari'yi", "com.apple.Safari"),
            ("safariyi", "com.apple.Safari"),
            ("Slack'i", "com.tinyspeck.slackmacgap"),
            ("slacki", "com.tinyspeck.slackmacgap"),
            ("Chrome'u", "com.google.Chrome"),
            ("Terminal'i", "com.apple.Terminal"),
            ("Notları", "com.apple.Notes"),
            ("Ayarları", "com.apple.systempreferences"),
            ("Hesap makinesini", "com.apple.calculator"),
        ]
        for (spoken, expectedBundle) in cases {
            guard case .found(let app) = index.resolveHeard(spoken) else {
                Issue.record("Expected \(spoken) to resolve to \(expectedBundle)")
                continue
            }
            #expect(app.bundleId == expectedBundle, "Mismatch for \(spoken)")
        }
    }

    @Test func resolvesTurkishQuitAppNames() {
        let index = makeIndex()
        #expect(index.resolveToQuit("Slack'i")?.bundleId == "com.tinyspeck.slackmacgap")
        #expect(index.resolveToQuit("WhatsApp'ı")?.bundleId == "net.whatsapp.WhatsApp")
        #expect(index.resolveToQuit("Safari'yi")?.bundleId == "com.apple.Safari")
    }

    @Test func parsesTurkishOpenQuitAndWindowCommands() {
        #expect(parseRequest("WhatsApp'ı aç.") == .openList(names: ["whatsapp'ı"]))
        #expect(parseRequest("whatsappı aç") == .openList(names: ["whatsappı"]))
        #expect(parseRequest("Safari'yi aç!") == .openList(names: ["safari'yi"]))
        #expect(parseRequest("Lütfen Slack'e geç") == .openList(names: ["slack'e"]))
        #expect(parseRequest("WhatsApp ve Safari'yi aç") == .openList(names: ["whatsapp", "safari'yi"]))
        #expect(parseRequest("WhatsApp uygulamasını aç") == .openList(names: ["whatsapp"]))
        #expect(parseRequest("Slack'i kapat.") == .single(.quitApp(name: "slack'i")))
        #expect(parseRequest("gizle") == .single(.press(KeyCombo(machine: "cmd+h")!)))
        #expect(parseRequest("küçült") == .single(.press(KeyCombo(machine: "cmd+m")!)))
        #expect(parseRequest("tam ekran") == .single(.press(KeyCombo(machine: "ctrl+cmd+f")!)))
        #expect(parseRequest("kopyala") == .single(.copy))
        #expect(parseRequest("yapıştır") == .single(.paste))
        #expect(parseRequest("geri al") == .single(.undo))
    }

    @Test func spokenNamesPrioritizesWhatsAppOverAlphabeticalNoise() {
        var running: [AppRef] = (1...30).map { i in
            AppRef(bundleId: "com.example.a\(i)", name: "AAA App \(i)", url: "/Applications/AAA App \(i).app")
        }
        running.append(AppRef(bundleId: "net.whatsapp.WhatsApp", name: "WhatsApp", url: "/Applications/WhatsApp.localized/WhatsApp.app"))
        running.append(AppRef(bundleId: "com.tinyspeck.slackmacgap", name: "Slack", url: "/Applications/Slack.app"))
        let index = AppIndex(scanDirs: [], running: running)
        let names = index.spokenNames(limit: 10)
        #expect(names.contains("WhatsApp"))
        #expect(names.contains("Slack"))
    }

    @Test func parsesPoliteTurkishOpenAndQuitRequests() {
        #expect(parseRequest("WhatsApp açar mısın") == .openList(names: ["whatsapp"]))
        #expect(parseRequest("whatsapp açar mısın?") == .openList(names: ["whatsapp"]))
        #expect(parseRequest("WhatsApp'ı açar mısın") == .openList(names: ["whatsapp'ı"]))
        #expect(parseRequest("WhatsApp açabilir misin") == .openList(names: ["whatsapp"]))
        #expect(parseRequest("WhatsApp açsana") == .openList(names: ["whatsapp"]))
        #expect(parseRequest("Bana Safari'yi açar mısın") == .openList(names: ["safari'yi"]))
        #expect(parseRequest("Slack'i kapatır mısın") == .single(.quitApp(name: "slack'i")))
        #expect(parseRequest("Slack'i kapatabilir misin") == .single(.quitApp(name: "slack'i")))
    }

    @Test func slackTurkishSuffixResolvesToSlack() {
        let index = AppIndex(scanDirs: [], running: [
            AppRef(bundleId: "com.tinyspeck.slackmacgap", name: "Slack", url: "/Applications/Slack.app"),
            AppRef(bundleId: "com.tinyspeck.slackmacgap.helper", name: "Slack Helper", url: "/Applications/Slack.app/Contents/Frameworks/Slack Helper.app"),
        ])
        for phrase in ["slacki aç", "Slack'i aç", "slaki aç", "sleki aç"] {
            let parsed = parseRequest(phrase)
            guard case .openList(let names) = parsed, let first = names.first else {
                Issue.record("did not parse \(phrase): \(String(describing: parsed))")
                continue
            }
            guard case .found(let app) = index.resolveHeard(first) else {
                Issue.record("did not resolve \(phrase) from \(first): \(String(describing: index.resolveHeard(first)))")
                continue
            }
            #expect(app.bundleId == "com.tinyspeck.slackmacgap")
        }
    }

    @Test func hardcoreTurkishAppMatrixResolves() {
        let apps = [
            AppRef(bundleId: "net.whatsapp.WhatsApp", name: "WhatsApp", url: "/Applications/WhatsApp.localized/WhatsApp.app"),
            AppRef(bundleId: "com.tinyspeck.slackmacgap", name: "Slack", url: "/Applications/Slack.app"),
            AppRef(bundleId: "com.tinyspeck.slackmacgap.helper", name: "Slack Helper", url: "/Applications/Slack.app/Contents/Frameworks/Slack Helper.app"),
            AppRef(bundleId: "com.apple.Safari", name: "Safari", url: "/Applications/Safari.app"),
            AppRef(bundleId: "com.google.Chrome", name: "Google Chrome", url: "/Applications/Google Chrome.app"),
            AppRef(bundleId: "com.todesktop.230313mzl4w4u92", name: "Cursor", url: "/Applications/Cursor.app"),
            AppRef(bundleId: "com.apple.Terminal", name: "Terminal", url: "/System/Applications/Utilities/Terminal.app"),
            AppRef(bundleId: "com.apple.finder", name: "Finder", url: "/System/Library/CoreServices/Finder.app"),
            AppRef(bundleId: "com.spotify.client", name: "Spotify", url: "/Applications/Spotify.app"),
            AppRef(bundleId: "com.hnc.Discord", name: "Discord", url: "/Applications/Discord.app"),
            AppRef(bundleId: "com.anthropic.claudefordesktop", name: "Claude", url: "/Applications/Claude.app"),
            AppRef(bundleId: "com.openai.codex", name: "ChatGPT", url: "/Applications/ChatGPT.app"),
            AppRef(bundleId: "com.openai.chat", name: "ChatGPT", url: "/Applications/ChatGPT Classic.app"),
            AppRef(bundleId: "us.zoom.xos", name: "zoom.us", url: "/Applications/zoom.us.app"),
            AppRef(bundleId: "com.apple.systempreferences", name: "System Settings", url: "/System/Applications/System Settings.app"),
            AppRef(bundleId: "com.apple.Notes", name: "Notes", url: "/System/Applications/Notes.app"),
            AppRef(bundleId: "com.apple.MobileSMS", name: "Messages", url: "/System/Applications/Messages.app"),
            AppRef(bundleId: "com.apple.iCal", name: "Calendar", url: "/System/Applications/Calendar.app"),
            AppRef(bundleId: "com.apple.calculator", name: "Calculator", url: "/System/Applications/Calculator.app"),
            AppRef(bundleId: "com.apple.mail", name: "Mail", url: "/System/Applications/Mail.app"),
            AppRef(bundleId: "com.apple.Preview", name: "Preview", url: "/System/Applications/Preview.app"),
            AppRef(bundleId: "com.apple.screenshot.launcher", name: "Screenshot", url: "/System/Applications/Utilities/Screenshot.app"),
            AppRef(bundleId: "com.apple.ActivityMonitor", name: "Activity Monitor", url: "/System/Applications/Utilities/Activity Monitor.app"),
            AppRef(bundleId: "notion.id", name: "Notion", url: "/Applications/Notion.app"),
            AppRef(bundleId: "ru.keepcoder.Telegram", name: "Telegram", url: "/Applications/Telegram.app"),
            AppRef(bundleId: "com.figma.Desktop", name: "Figma", url: "/Applications/Figma.app"),
            AppRef(bundleId: "company.thebrowser.Browser", name: "Arc", url: "/Applications/Arc.app"),
            AppRef(bundleId: "com.google.antigravity", name: "Antigravity", url: "/Applications/Antigravity.app"),
            AppRef(bundleId: "com.superset.desktop", name: "Superset", url: "/Applications/Superset.app"),
            AppRef(bundleId: "com.apple.dt.Xcode", name: "Xcode", url: "/Applications/Xcode.app"),
        ]
        let index = AppIndex(scanDirs: [], running: apps)
        let cases: [(String, String)] = [
            ("slacki aç", "com.tinyspeck.slackmacgap"),
            ("Slack'i aç", "com.tinyspeck.slackmacgap"),
            ("slaki aç", "com.tinyspeck.slackmacgap"),
            ("sleki aç", "com.tinyspeck.slackmacgap"),
            ("Slack açar mısın", "com.tinyspeck.slackmacgap"),
            ("vatsabı aç", "net.whatsapp.WhatsApp"),
            ("WhatsApp açar mısın", "net.whatsapp.WhatsApp"),
            ("kromu aç", "com.google.Chrome"),
            ("körsır aç", "com.todesktop.230313mzl4w4u92"),
            ("fayndır aç", "com.apple.finder"),
            ("klod aç", "com.anthropic.claudefordesktop"),
            ("çetgipiti aç", "com.openai.codex"),
            ("ChatGPT'yi aç", "com.openai.codex"),
            ("zumu aç", "us.zoom.xos"),
            ("noşın aç", "notion.id"),
            ("önizleme aç", "com.apple.Preview"),
            ("ekran görüntüsü aç", "com.apple.screenshot.launcher"),
            ("etkinlik monitörü aç", "com.apple.ActivityMonitor"),
            ("Ayarları aç", "com.apple.systempreferences"),
            ("Bana Safari'yi açar mısın", "com.apple.Safari"),
            ("Open Slack", "com.tinyspeck.slackmacgap"),
            ("Slack’i aç", "com.tinyspeck.slackmacgap"),
            ("smaki aç", "com.tinyspeck.slackmacgap"),
            ("smacke aç", "com.tinyspeck.slackmacgap"),
            ("Telegram'ı aç", "ru.keepcoder.Telegram"),
            ("Figma'yı aç", "com.figma.Desktop"),
            ("Arc'ı aç", "company.thebrowser.Browser"),
            ("Antigravity'yi aç", "com.google.antigravity"),
            ("Superset'i aç", "com.superset.desktop"),
            ("Xcode'u aç", "com.apple.dt.Xcode"),
        ]
        for (phrase, bundle) in cases {
            guard case .openList(let names) = parseRequest(phrase), let first = names.first else {
                Issue.record("parse failed for (phrase)")
                continue
            }
            guard case .found(let app) = index.resolveHeard(first) else {
                Issue.record("resolve failed for (phrase) name (first): (String(describing: index.resolveHeard(first)))")
                continue
            }
            #expect(app.bundleId == bundle, "(phrase)")
        }
        #expect(parseRequest("Slack'i gizle") == .compound([
            .open(names: ["slack'i"]),
            .press(KeyCombo(machine: "cmd+h")!),
        ]))
        #expect(parseRequest("Slack'i küçült") == .compound([
            .open(names: ["slack'i"]),
            .press(KeyCombo(machine: "cmd+m")!),
        ]))
        #expect(parseRequest("sesi aç") == nil)
        #expect(parseRequest("sesi kapat") == nil)
        #expect(parseRequest("Slack ve WhatsApp'ı aç") == .openList(names: ["slack", "whatsapp'ı"]))
        #expect(parseRequest("hide") == .single(.press(KeyCombo(machine: "cmd+h")!)))
        #expect(parseRequest("minimize") == .single(.press(KeyCombo(machine: "cmd+m")!)))
        #expect(parseRequest("fullscreen") == .single(.press(KeyCombo(machine: "ctrl+cmd+f")!)))
        #expect(parseRequest("hide Slack") == .compound([
            .open(names: ["slack"]),
            .press(KeyCombo(machine: "cmd+h")!),
        ]))
        #expect(parseRequest("minimize Slack") == .compound([
            .open(names: ["slack"]),
            .press(KeyCombo(machine: "cmd+m")!),
        ]))
    }
}
