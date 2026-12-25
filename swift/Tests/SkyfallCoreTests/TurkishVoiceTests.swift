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
        guard case .found(let app) = index.resolve("WhatsApp") else {
            Issue.record("Expected WhatsApp to be found inside WhatsApp.localized")
            return
        }
        #expect(app.bundleId == "net.whatsapp.WhatsApp")
        #expect(app.name == "WhatsApp")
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
}
