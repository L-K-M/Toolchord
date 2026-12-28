/// How the glyphs of one result become the glyphs of the next.
///
/// The planner decides which characters are "the same piece of type" in both
/// results, so the stage can slide them to their new places instead of
/// replacing the text. It is pure and deterministic: the same glyphs always
/// give the same plan.
///
/// Strategies, tried in order:
///
/// 1. **Reflow**: the visible characters are identical and only whitespace
///    changed (Format, Minify, a new indent). Every glyph moves; when one
///    side shows more of the text, the rest arrives or leaves.
/// 2. **Lines**: at least half of the new glyphs sit on lines that exist
///    unchanged in the old text (Sort, Reverse, Deduplicate Lines). Those
///    lines move as units; the rest is diffed character by character.
/// 3. **Diff**: a case-insensitive longest common subsequence keeps at least
///    60% of the characters (Escape, case conversion, a unit change).
///    Characters that only changed case turn over in place.
/// 4. **Replace**: too little survives to be worth moving (a hash, a
///    decoded token, a new UUID). The old text leaves and the new arrives.
struct MorphPlan: Equatable, Sendable {
    enum Strategy: Equatable, Sendable {
        case reflow
        case lines
        case diff
        case replace
    }

    let strategy: Strategy
    /// For each target glyph, the source glyph it moves from, or nil when it arrives.
    let sources: [Int?]
    /// Target glyphs whose source reads differently, such as `a` becoming `A`.
    let changed: Set<Int>
    /// Source glyphs no target glyph comes from, in source order.
    let departures: [Int]

    /// The share of characters a diff must keep before glyphs move rather
    /// than being replaced. Unrelated text over a small alphabet shares a
    /// lot by chance: two random hex strings keep about 45%.
    static let minimumKeptShare = 0.6
    /// Edits beyond this make the diff give up and replace instead, which
    /// bounds its time and memory on large, unrelated results.
    static let maximumEdits = 900

    /// - Parameters:
    ///   - sourceContinues: The source text goes on below its visible part.
    ///   - targetContinues: The target text goes on below its visible part.
    static func make(from source: [MorphGlyph], to target: [MorphGlyph], sourceContinues: Bool = false, targetContinues: Bool = false) -> MorphPlan {
        if source.isEmpty || target.isEmpty {
            return replacing(sourceCount: source.count, targetCount: target.count)
        }
        // Only the visible part of a result is captured, so a reformatted
        // result is often a shorter window onto the same characters: the
        // shorter side must match the longer one's start.
        if zip(source, target).allSatisfy({ $0.text == $1.text }) {
            let shared = min(source.count, target.count)
            return MorphPlan(
                strategy: .reflow,
                sources: target.indices.map { $0 < shared ? $0 : nil },
                changed: [],
                departures: Array(shared..<source.count)
            )
        }
        if let lines = matchingLines(from: source, to: target) {
            return lines
        }
        if let diff = diffing(from: source, to: target, sourceContinues: sourceContinues, targetContinues: targetContinues) {
            return diff
        }
        return replacing(sourceCount: source.count, targetCount: target.count)
    }

    private static func replacing(sourceCount: Int, targetCount: Int) -> MorphPlan {
        MorphPlan(
            strategy: .replace,
            sources: Array(repeating: nil, count: targetCount),
            changed: [],
            departures: Array(0..<sourceCount)
        )
    }

    // MARK: - Lines

    /// Moves identical lines as units when they carry most of the target.
    private static func matchingLines(from source: [MorphGlyph], to target: [MorphGlyph]) -> MorphPlan? {
        let sourceLines = lineRuns(source)
        let targetLines = lineRuns(target)
        guard sourceLines.count >= 2, targetLines.count >= 2 else { return nil }

        // Identical lines pair up in order of appearance, so the first of
        // two duplicates stays first.
        var available: [String: [Range<Int>]] = [:]
        for run in sourceLines {
            available[text(of: run, in: source), default: []].append(run)
        }
        for key in available.keys {
            available[key]?.reverse()
        }

        var sources = [Int?](repeating: nil, count: target.count)
        var matchedSource = [Bool](repeating: false, count: source.count)
        var matchedCount = 0
        for run in targetLines {
            let key = text(of: run, in: target)
            guard let partner = available[key]?.popLast() else { continue }
            for (offset, targetIndex) in run.enumerated() {
                let sourceIndex = partner.lowerBound + offset
                sources[targetIndex] = sourceIndex
                matchedSource[sourceIndex] = true
            }
            matchedCount += run.count
        }
        guard Double(matchedCount) >= Double(target.count) * 0.5 else { return nil }

        // Whatever didn't match as a whole line is diffed character by
        // character, so an edited line keeps most of its glyphs. Leftovers
        // with little in common, such as a line scrolled into view and the
        // duplicates that left, don't trade letters: they arrive and leave.
        let looseSource = source.indices.filter { !matchedSource[$0] }
        let looseTarget = target.indices.filter { sources[$0] == nil }
        var changed = Set<Int>()
        if !looseSource.isEmpty, !looseTarget.isEmpty,
           let pairs = commonPairs(
               looseSource.map { fold(source[$0].text) },
               looseTarget.map { fold(target[$0].text) },
               maxEdits: maximumEdits
           ),
           Double(pairs.count) >= Double(max(looseSource.count, looseTarget.count)) * minimumKeptShare {
            for (a, b) in pairs {
                let sourceIndex = looseSource[a]
                let targetIndex = looseTarget[b]
                sources[targetIndex] = sourceIndex
                matchedSource[sourceIndex] = true
                if source[sourceIndex].text != target[targetIndex].text { changed.insert(targetIndex) }
            }
        }
        let departures = source.indices.filter { !matchedSource[$0] }
        return MorphPlan(strategy: .lines, sources: sources, changed: changed, departures: departures)
    }

    /// Index ranges of glyphs that share a line, in order.
    private static func lineRuns(_ glyphs: [MorphGlyph]) -> [Range<Int>] {
        var runs: [Range<Int>] = []
        var start = 0
        for index in 1...glyphs.count {
            if index == glyphs.count || glyphs[index].line != glyphs[start].line {
                runs.append(start..<index)
                start = index
            }
        }
        return runs
    }

    private static func text(of run: Range<Int>, in glyphs: [MorphGlyph]) -> String {
        glyphs[run].map(\.text).joined()
    }

    // MARK: - Diff

    /// A side cut off by the visible area shows only the start of its text,
    /// so it is compared with about as much of the other side's start, and
    /// its share is measured against what it shows.
    static let windowAllowance = 1.6

    private static func diffing(from source: [MorphGlyph], to target: [MorphGlyph], sourceContinues: Bool, targetContinues: Bool) -> MorphPlan? {
        var sourceCount = source.count
        var targetCount = target.count
        var measured = max(sourceCount, targetCount)
        if sourceContinues && !targetContinues {
            targetCount = min(targetCount, Int(Double(sourceCount) * windowAllowance) + 8)
            measured = sourceCount
        } else if targetContinues && !sourceContinues {
            sourceCount = min(sourceCount, Int(Double(targetCount) * windowAllowance) + 8)
            measured = targetCount
        }
        let keptNeeded = Int((Double(measured) * minimumKeptShare).rounded(.up))
        // A diff can never keep more than the shorter text, and it needs at
        // least |n - m| edits.
        guard min(sourceCount, targetCount) >= keptNeeded else { return nil }
        let edits = min(maximumEdits, sourceCount + targetCount - 2 * keptNeeded)
        guard let pairs = commonPairs(
            source.prefix(sourceCount).map { fold($0.text) },
            target.prefix(targetCount).map { fold($0.text) },
            maxEdits: edits
        ), pairs.count >= keptNeeded
        else { return nil }

        var sources = [Int?](repeating: nil, count: target.count)
        var matchedSource = [Bool](repeating: false, count: source.count)
        var changed = Set<Int>()
        for (a, b) in pairs {
            sources[b] = a
            matchedSource[a] = true
            if source[a].text != target[b].text { changed.insert(b) }
        }
        let departures = source.indices.filter { !matchedSource[$0] }
        return MorphPlan(strategy: .diff, sources: sources, changed: changed, departures: departures)
    }

    /// Case-folded text, so `a` and `A` count as one piece of type that turns over.
    private static func fold(_ text: String) -> String {
        text.lowercased()
    }

    /// Index pairs of a longest common subsequence of `a` and `b`, found with
    /// Myers' O((N+M)D) algorithm. Returns nil when the sequences need more
    /// than `maxEdits` insertions and deletions.
    static func commonPairs(_ a: [String], _ b: [String], maxEdits: Int) -> [(Int, Int)]? {
        // Comparing small integers is much cheaper than comparing strings.
        var ids: [String: Int] = [:]
        let x = a.map { key in ids[key] ?? { ids[key] = ids.count; return ids.count - 1 }() }
        let y = b.map { key in ids[key] ?? { ids[key] = ids.count; return ids.count - 1 }() }
        let n = x.count
        let m = y.count
        let limit = min(maxEdits, n + m)
        guard limit >= 0 else { return nil }

        // v[k + offset] is the furthest x reached on diagonal k. Each round
        // keeps only the diagonals it can reach, -d - 1 ... d + 1.
        let offset = limit + 1
        var v = [Int](repeating: 0, count: 2 * limit + 3)
        var trace: [[Int]] = []
        for d in 0...limit {
            trace.append(Array(v[(offset - d - 1)...(offset + d + 1)]))
            for k in stride(from: -d, through: d, by: 2) {
                var col: Int
                if k == -d || (k != d && v[offset + k - 1] < v[offset + k + 1]) {
                    col = v[offset + k + 1]
                } else {
                    col = v[offset + k - 1] + 1
                }
                var row = col - k
                while col < n, row < m, x[col] == y[row] {
                    col += 1
                    row += 1
                }
                v[offset + k] = col
                if col >= n && row >= m {
                    return backtrack(trace: trace, n: n, m: m, edits: d)
                }
            }
        }
        return nil
    }

    private static func backtrack(trace: [[Int]], n: Int, m: Int, edits: Int) -> [(Int, Int)] {
        var pairs: [(Int, Int)] = []
        var col = n
        var row = m
        var d = edits
        while d > 0 {
            // trace[d] holds diagonals -d - 1 ... d + 1 as they were before round d.
            let saved = trace[d]
            func reach(_ k: Int) -> Int { saved[k + d + 1] }
            let k = col - row
            let previousK = (k == -d || (k != d && reach(k - 1) < reach(k + 1))) ? k + 1 : k - 1
            let previousCol = reach(previousK)
            let previousRow = previousCol - previousK
            let snakeStartCol = previousK == k + 1 ? previousCol : previousCol + 1
            let snakeStartRow = snakeStartCol - k
            while col > snakeStartCol, row > snakeStartRow {
                col -= 1
                row -= 1
                pairs.append((col, row))
            }
            col = previousCol
            row = previousRow
            d -= 1
        }
        while col > 0, row > 0 {
            col -= 1
            row -= 1
            pairs.append((col, row))
        }
        return pairs.reversed()
    }
}
