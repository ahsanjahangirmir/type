import Foundation

/// Fuzzy matching for Open Quickly and page-link suggestions: the query's letters must appear in
/// order. Letters at the start of words and runs of consecutive letters score higher; long gaps and
/// long titles score lower. Case and accents never matter.
enum FuzzyMatch {
    struct Result: Equatable {
        var score: Double
        /// Where the matched letters are in the candidate (UTF-16 ranges, runs merged).
        var ranges: [NSRange]
    }

    /// One letter of a string, folded for comparing, with where it is in the original.
    private struct Unit {
        let folded: Character
        let range: NSRange
        let wordStart: Bool
    }

    private static func units(_ s: String) -> [Unit] {
        var out: [Unit] = []
        var offset = 0
        var previous: Character?
        for ch in s {
            let length = ch.utf16.count
            let folded = String(ch).folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).first ?? ch
            let start: Bool = {
                guard let p = previous else { return true }
                if !(p.isLetter || p.isNumber) { return ch.isLetter || ch.isNumber }
                // camelCase and letter→digit boundaries.
                return (p.isLowercase && ch.isUppercase) || (p.isLetter && ch.isNumber)
            }()
            out.append(Unit(folded: folded, range: NSRange(location: offset, length: length), wordStart: start))
            offset += length
            previous = ch
        }
        return out
    }

    /// How well `query` matches `candidate`, or nil when its letters aren't all there in order.
    /// Spaces in the query are ignored, so "new pr" finds "New Project".
    static func match(_ query: String, in candidate: String) -> Result? {
        let q = units(query).map(\.folded).filter { !$0.isWhitespace }
        guard !q.isEmpty else { return Result(score: 0, ranges: []) }
        let c = units(candidate)
        let n = c.count, m = q.count
        guard m <= n else { return nil }

        // score[i][j]: best score with query letter i on candidate letter j.
        let none = -Double.infinity
        var score = [[Double]](repeating: [Double](repeating: none, count: n), count: m)
        var parent = [[Int]](repeating: [Int](repeating: -1, count: n), count: m)
        let gap = 0.6        // per skipped letter between matched ones
        let leadGap = 0.15   // per letter skipped before the first match
        for i in 0..<m {
            // Running best of score[i-1][k] + gap * k over k < j - 1 (a match with a gap before j).
            var bestGapped = none, bestGappedAt = -1
            for j in 0..<n {
                if i > 0, j >= 2 {
                    let k = j - 2
                    let v = score[i - 1][k] + gap * Double(k)
                    if v > bestGapped { bestGapped = v; bestGappedAt = k }
                }
                guard c[j].folded == q[i] else { continue }
                let bonus = 1 + (c[j].wordStart ? (j == 0 ? 10 : 8) : 0)
                if i == 0 {
                    score[i][j] = Double(bonus) - leadGap * Double(j)
                    continue
                }
                var best = none, from = -1
                if j >= 1, score[i - 1][j - 1] > none {
                    best = score[i - 1][j - 1] + 6
                    from = j - 1
                }
                if bestGappedAt >= 0, bestGapped > none {
                    let v = bestGapped - gap * Double(j - 1)
                    if v > best { best = v; from = bestGappedAt }
                }
                guard from >= 0 else { continue }
                score[i][j] = best + Double(bonus)
                parent[i][j] = from
            }
        }
        var end = -1, total = none
        for j in 0..<n where score[m - 1][j] > total { total = score[m - 1][j]; end = j }
        guard end >= 0 else { return nil }

        var positions: [Int] = []
        var j = end
        for i in stride(from: m - 1, through: 0, by: -1) {
            positions.append(j)
            j = parent[i][j]
        }
        positions.reverse()
        var ranges: [NSRange] = []
        for p in positions {
            let r = c[p].range
            if let last = ranges.last, NSMaxRange(last) == r.location {
                ranges[ranges.count - 1].length += r.length
            } else {
                ranges.append(r)
            }
        }
        // Shorter titles win ties; an exact or prefix match wins outright.
        let folded = PageLinks.key(candidate), fq = PageLinks.key(query)
        var bonus = -0.12 * Double(min(n, 80))
        if folded == fq { bonus += 30 } else if folded.hasPrefix(fq) { bonus += 12 }
        return Result(score: total + bonus, ranges: ranges)
    }
}
