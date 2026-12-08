import Foundation
import Testing
@testable import SharepartyCore

@Suite struct LinkDetectorTests {
    private func found(_ text: String) -> [String] {
        LinkDetector.links(in: text).map { String(text[$0.range]) }
    }

    @Test func findsHTTPAndHTTPSLinks() {
        let text = "see https://example.com/a?b=1#c and http://intranet.local:8080/x"
        #expect(found(text) == ["https://example.com/a?b=1#c", "http://intranet.local:8080/x"])
        #expect(LinkDetector.links(in: text).first?.url == URL(string: "https://example.com/a?b=1#c"))
    }

    @Test func wwwLinksGetHTTPS() {
        let links = LinkDetector.links(in: "go to www.example.com now")
        #expect(links.count == 1)
        #expect(links.first?.url == URL(string: "https://www.example.com"))
    }

    @Test func ignoresBareDomainsFileNamesAndMail() {
        #expect(found("report.pdf example.com mail me@example.com").isEmpty)
    }

    @Test func ignoresOtherSchemes() {
        #expect(found("javascript:alert(1) file:///etc/passwd ftp://host/x").isEmpty)
    }

    @Test func trimsTrailingPunctuation() {
        #expect(found("Link: https://example.com/page.") == ["https://example.com/page"])
        #expect(found("(see https://example.com/x)") == ["https://example.com/x"])
        #expect(found("https://en.wikipedia.org/wiki/Foo_(bar)") == ["https://en.wikipedia.org/wiki/Foo_(bar)"])
    }

    @Test func plainTextHasNoLinks() {
        #expect(LinkDetector.links(in: "nothing to see here").isEmpty)
        #expect(LinkDetector.links(in: "").isEmpty)
    }
}
