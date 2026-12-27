import Foundation

/// In-Note Find (`⌘F`) range locator with wrap-around stepping and live counter support.
public struct InNoteFinder: Sendable {
    public init() {}

    public static func findMatches(
        query: String,
        in text: String,
        caseSensitive: Bool = false
    ) -> [Range<String.Index>] {
        guard !query.isEmpty, !text.isEmpty else { return [] }
        let options: String.CompareOptions = caseSensitive ? [] : [.caseInsensitive]
        var ranges: [Range<String.Index>] = []
        var searchStart = text.startIndex
        while searchStart < text.endIndex,
              let found = text.range(of: query, options: options, range: searchStart..<text.endIndex) {
            ranges.append(found)
            searchStart = found.upperBound
        }
        return ranges
    }

    public static func stepNext(currentIndex: Int, totalCount: Int) -> Int {
        guard totalCount > 0 else { return 0 }
        return (currentIndex + 1) % totalCount
    }

    public static func stepPrevious(currentIndex: Int, totalCount: Int) -> Int {
        guard totalCount > 0 else { return 0 }
        return (currentIndex - 1 + totalCount) % totalCount
    }

    public func findMatches(query: String, in text: String, caseSensitive: Bool = false) -> [Range<String.Index>] {
        Self.findMatches(query: query, in: text, caseSensitive: caseSensitive)
    }

    public func stepNext(currentIndex: Int, totalMatches: Int) -> Int {
        Self.stepNext(currentIndex: currentIndex, totalCount: totalMatches)
    }

    public func stepPrevious(currentIndex: Int, totalMatches: Int) -> Int {
        Self.stepPrevious(currentIndex: currentIndex, totalCount: totalMatches)
    }
}
