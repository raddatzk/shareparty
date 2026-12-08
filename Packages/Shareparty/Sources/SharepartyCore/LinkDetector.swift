import Foundation

/// Finds web links in shared text so the popover and activity window can make them clickable
/// (CONCEPT.md "Links in shared text"). Deliberately narrow and predictable: only `http://`,
/// `https://` and `www.` links, never bare domains, mail addresses or other schemes. The web UI
/// (`appendLinkified` in app.js) applies the same rules.
public enum LinkDetector {
    public struct Link: Equatable, Sendable {
        public let range: Range<String.Index>
        public let url: URL
    }

    public static func links(in text: String) -> [Link] {
        text.matches(of: pattern).compactMap { match in
            let range = trimmed(match.range, in: text)
            guard !range.isEmpty else { return nil }
            var candidate = String(text[range])
            if candidate.lowercased().hasPrefix("www.") { candidate = "https://" + candidate }
            guard let url = URL(string: candidate),
                  let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
                  let host = url.host(), !host.isEmpty
            else { return nil }
            return Link(range: range, url: url)
        }
    }

    // `https://`, `http://` or `www.`, then everything up to whitespace or a character that can't
    // be part of a link in running text.
    nonisolated(unsafe) private static let pattern = /(?i)(?:https?:\/\/|www\.)[^\s<>"'`]+/

    /// Drops trailing sentence punctuation and closing brackets that have no opening partner inside
    /// the link, so "(see https://x.y/z)." yields "https://x.y/z" but a Wikipedia "…_(bar)" stays.
    private static func trimmed(_ range: Range<String.Index>, in text: String) -> Range<String.Index> {
        var end = range.upperBound
        let pairs: [Character: Character] = [")": "(", "]": "[", "}": "{"]
        while end > range.lowerBound {
            let last = text[text.index(before: end)]
            if ".,;:!?".contains(last) {
                end = text.index(before: end)
            } else if let open = pairs[last] {
                let body = text[range.lowerBound..<end]
                if body.filter({ $0 == last }).count > body.filter({ $0 == open }).count {
                    end = text.index(before: end)
                } else {
                    break
                }
            } else {
                break
            }
        }
        return range.lowerBound..<end
    }
}
