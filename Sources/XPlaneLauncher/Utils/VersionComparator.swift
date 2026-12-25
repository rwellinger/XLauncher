//
//  Copyright (c) 2026 Jeremie Corbier
//
//  Permission is hereby granted, free of charge, to any person obtaining a copy
//  of this software and associated documentation files (the "Software"), to deal
//  in the Software without restriction, including without limitation the rights
//  to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
//  copies of the Software, and to permit persons to whom the Software is
//  furnished to do so, subject to the following conditions:
//
//  The above copyright notice and this permission notice shall be included in all
//  copies or substantial portions of the Software.
//
//  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
//  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
//  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
//  AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
//  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
//  OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
//  SOFTWARE.
//

import Foundation

enum VersionComparator {
    /// Returns true if `versionA` is strictly newer than `versionB`.
    static func isNewer(_ versionA: String, than versionB: String) -> Bool {
        compare(versionA, versionB) == .orderedDescending
    }

    /// Compares two version strings. Returns .orderedDescending if versionA > versionB,
    /// .orderedAscending if versionA < versionB, and .orderedSame if they are equal.
    ///
    /// Add-on authors do not follow semantic versioning: "12.1r1", "1.0b6" and
    /// "v1.12.1" are all in use. The leading dotted number decides first, then
    /// the rest token by token. A pre-release tag ("b6", "-beta.2", "rc1") sorts
    /// before the plain version, any other suffix ("r1") after it.
    static func compare(_ versionA: String, _ versionB: String) -> ComparisonResult {
        let a = ParsedVersion(versionA)
        let b = ParsedVersion(versionB)

        for index in 0..<max(a.release.count, b.release.count) {
            let result = compareNumbers(
                index < a.release.count ? a.release[index] : "0",
                index < b.release.count ? b.release[index] : "0"
            )
            if result != .orderedSame { return result }
        }

        for index in 0..<max(a.suffix.count, b.suffix.count) {
            let result = compareTokens(
                index < a.suffix.count ? a.suffix[index] : nil,
                index < b.suffix.count ? b.suffix[index] : nil
            )
            if result != .orderedSame { return result }
        }
        return .orderedSame
    }

    private enum Token {
        case number(String)
        case text(String)
        /// Lower stages are earlier: dev, alpha, beta, release candidate.
        case prerelease(Int)

        /// Position relative to the end of the version, which counts as 0.
        var rank: Int {
            switch self {
            case .prerelease: return -1
            case .number(let digits): return compareNumbers(digits, "0") == .orderedSame ? 0 : 2
            case .text: return 1
            }
        }
    }

    private struct ParsedVersion {
        var release: [String] = []
        var suffix: [Token] = []

        init(_ version: String) {
            var text = version.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            // Build metadata carries no precedence.
            if let plus = text.firstIndex(of: "+") { text = String(text[..<plus]) }
            if text.hasPrefix("v"), text.dropFirst().first?.isASCIIDigit == true { text.removeFirst() }

            var rest = Substring(text)
            while rest.first?.isASCIIDigit == true {
                let digits = rest.prefix(while: \.isASCIIDigit)
                release.append(String(digits))
                rest = rest.dropFirst(digits.count)
                guard rest.first == ".", rest.dropFirst().first?.isASCIIDigit == true else { break }
                rest = rest.dropFirst()
            }

            while let first = rest.first {
                if first.isASCIIDigit {
                    let digits = rest.prefix(while: \.isASCIIDigit)
                    suffix.append(.number(String(digits)))
                    rest = rest.dropFirst(digits.count)
                } else if first.isLetter {
                    let word = String(rest.prefix(while: \.isLetter))
                    rest = rest.dropFirst(word.count)
                    suffix.append(Self.token(for: word, isNumbered: rest.first?.isASCIIDigit == true))
                } else {
                    rest = rest.dropFirst()
                }
            }
        }

        /// A single "a" or "b" is a pre-release only when a number follows:
        /// "1.0b6" is a beta, while "1.0b" is the letter after "1.0a".
        private static func token(for word: String, isNumbered: Bool) -> Token {
            switch word {
            case "dev", "draft": return .prerelease(0)
            case "alpha": return .prerelease(1)
            case "beta": return .prerelease(2)
            case "rc", "pre", "preview": return .prerelease(3)
            case "a" where isNumbered: return .prerelease(1)
            case "b" where isNumbered: return .prerelease(2)
            default: return .text(word)
            }
        }
    }

    private static func compareTokens(_ a: Token?, _ b: Token?) -> ComparisonResult {
        switch (a, b) {
        case (.number(let x)?, .number(let y)?): return compareNumbers(x, y)
        case (.text(let x)?, .text(let y)?): return x.compare(y)
        case (.prerelease(let x)?, .prerelease(let y)?): return order(x, y)
        default: return order(a?.rank ?? 0, b?.rank ?? 0)
        }
    }

    /// Compares digit strings by value, so date-like numbers cannot overflow.
    private static func compareNumbers(_ a: String, _ b: String) -> ComparisonResult {
        let x = String(a.drop { $0 == "0" })
        let y = String(b.drop { $0 == "0" })
        return x.count == y.count ? x.compare(y) : order(x.count, y.count)
    }

    private static func order(_ a: Int, _ b: Int) -> ComparisonResult {
        a == b ? .orderedSame : (a < b ? .orderedAscending : .orderedDescending)
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
