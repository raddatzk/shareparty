import Foundation
import JavaScriptCore
import Testing

/// The web page's texts (App/Resources/Web/i18n.js): complete in every language, and picked by the
/// browser's preferred languages.
struct WebTranslationTests {
    private static let web = URL(filePath: #filePath).deletingLastPathComponent()
        .appending(path: "../../../../App/Resources/Web").standardizedFileURL

    private static func source(_ file: String) throws -> String {
        try String(contentsOf: web.appending(path: file), encoding: .utf8)
    }

    /// Runs i18n.js, optionally with a browser's `navigator.languages`.
    private static func context(languages: [String]? = nil) throws -> JSContext {
        let context = try #require(JSContext())
        if let languages {
            context.setObject(["languages": languages], forKeyedSubscript: "navigator" as NSString)
        }
        context.evaluateScript(try source("i18n.js"))
        #expect(context.exception == nil)
        return context
    }

    private static func texts() throws -> [String: [String: String]] {
        try #require(context().evaluateScript("SPI18n.texts").toDictionary() as? [String: [String: String]])
    }

    private static func matches(_ pattern: String, in text: String) throws -> [String] {
        let regex = try NSRegularExpression(pattern: pattern)
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .map { String(text[Range($0.range(at: 1), in: text)!]) }
    }

    @Test func everyLanguageHasEveryTextWithTheSamePlaceholders() throws {
        let texts = try Self.texts()
        let english = try #require(texts["en"])
        #expect(Set(texts.keys) == ["en", "de"])
        for (language, table) in texts {
            #expect(Set(table.keys) == Set(english.keys), "\(language)")
            for (key, text) in table {
                #expect(!text.isEmpty, "\(language) \(key)")
                #expect(try Self.matches(#"\{(\w+)\}"#, in: text).sorted()
                    == Self.matches(#"\{(\w+)\}"#, in: english[key] ?? "").sorted(), "\(language) \(key)")
            }
        }
    }

    @Test func thePageUsesOnlyKnownTextsAndEveryTextIsUsed() throws {
        let english = try #require(Self.texts()["en"])
        let used = try Set(Self.matches(#"data-i18n(?:-placeholder)?="(\w+)""#, in: Self.source("index.html"))
            + Self.matches(#"\bt\('(\w+)'"#, in: Self.source("app.js"))
            + Self.matches(#"\bt\('(\w+)'"#, in: Self.source("i18n.js")))
        #expect(used == Set(english.keys))
    }

    @Test(arguments: [
        (["de-AT", "en"], "de"), (["en-US", "de"], "en"), (["fr", "de", "en"], "de"),
        (["DE"], "de"), (["fr-FR"], "en"), (["constructor"], "en"), ([], "en"),
    ])
    func theFirstSupportedLanguageWins(languages: [String], expected: String) throws {
        #expect(try Self.context(languages: languages).evaluateScript("SPI18n.language").toString() == expected)
    }

    @Test func placeholdersAreFilledIn() throws {
        let german = try Self.context(languages: ["de"])
        #expect(german.evaluateScript("SPI18n.t('uploaded', { name: 'a$&.txt' })").toString() == "„a$&.txt“ hochgeladen")
    }
}
