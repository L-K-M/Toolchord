import Testing
@testable import ToolchordMac

/// Splits text into the glyphs a capture would produce: no whitespace, and
/// one line number per paragraph.
private func glyphs(_ text: String) -> [MorphGlyph] {
    var result: [MorphGlyph] = []
    for (line, paragraph) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
        for character in paragraph where !character.isWhitespace {
            result.append(MorphGlyph(text: String(character), line: line))
        }
    }
    return result
}

/// The text each target glyph came from, or "+" for an arrival.
private func origins(_ plan: MorphPlan, source: [MorphGlyph]) -> String {
    plan.sources.map { $0.map { source[$0].text } ?? "+" }.joined()
}

@Suite struct MorphPlanTests {
    @Test func formattingMovesEveryGlyph() {
        let source = glyphs(#"{"a":1,"b":[2,3]}"#)
        let target = glyphs("{\n  \"a\": 1,\n  \"b\": [\n    2,\n    3\n  ]\n}")
        let plan = MorphPlan.make(from: source, to: target)
        #expect(plan.strategy == .reflow)
        #expect(plan.sources == target.indices.map { $0 })
        #expect(plan.departures.isEmpty)
        #expect(plan.changed.isEmpty)
    }

    @Test func aVisibleWindowOfTheSameTextStillReflows() {
        // Pasted minified JSON, all visible, becoming formatted JSON whose
        // lower lines are scrolled out of view.
        let source = glyphs(#"{"a":1,"b":[2,3]}"#)
        let target = glyphs("{\n  \"a\": 1,\n  \"b\": [")
        let plan = MorphPlan.make(from: source, to: target)
        #expect(plan.strategy == .reflow)
        #expect(plan.sources == target.indices.map { $0 })
        #expect(plan.departures == Array(target.count..<source.count))

        let growing = MorphPlan.make(from: target, to: source)
        #expect(growing.strategy == .reflow)
        #expect(growing.sources.suffix(source.count - target.count).allSatisfy { $0 == nil })
        #expect(growing.departures.isEmpty)
    }

    @Test func sortedLinesMoveAsWholeLines() {
        let source = glyphs("pear\napple\nfig")
        let target = glyphs("apple\nfig\npear")
        let plan = MorphPlan.make(from: source, to: target)
        #expect(plan.strategy == .lines)
        // "apple" in the target comes from the second source line, glyph for glyph.
        let appleStart = 4
        #expect(Array(plan.sources[0..<5]) == (0..<5).map { appleStart + $0 })
        #expect(plan.sources.allSatisfy { $0 != nil })
        #expect(plan.departures.isEmpty)
    }

    @Test func duplicateLinesPairInOrderAndExtrasLeave() {
        let source = glyphs("b\na\nb\nc")
        let target = glyphs("a\nb\nc")
        let plan = MorphPlan.make(from: source, to: target)
        #expect(plan.strategy == .lines)
        // The kept "b" is the first one; the second leaves.
        #expect(plan.sources == [1, 0, 3])
        #expect(plan.departures == [2])
    }

    @Test func unrelatedLeftoverLinesDontTradeLetters() {
        // Sorted lines become the original order; "zsh" was scrolled out of
        // view before and the second "bat" leaves.
        let source = glyphs("bat\nbat\nfd\njq")
        let target = glyphs("zsh\nfd\nbat\njq")
        let plan = MorphPlan.make(from: source, to: target)
        #expect(plan.strategy == .lines)
        #expect(Array(plan.sources[0..<3]) == [nil, nil, nil])
        #expect(plan.departures == [3, 4, 5])
    }

    @Test func caseConversionTurnsLettersOverInPlace() {
        let source = glyphs("userAccountId")
        let target = glyphs("user_account_id")
        let plan = MorphPlan.make(from: source, to: target)
        #expect(plan.strategy == .diff)
        #expect(origins(plan, source: source) == "user+Account+Id")
        // "A" -> "a" and "I" -> "i" turn over; the underscores arrive.
        #expect(plan.changed == [5, 13])
        #expect(plan.departures.isEmpty)
    }

    @Test func escapingKeepsTheTextAndAddsBackslashes() {
        let source = glyphs(#"say "hi""#)
        let target = glyphs(#""say \"hi\"""#)
        let plan = MorphPlan.make(from: source, to: target)
        #expect(plan.strategy == .diff)
        #expect(plan.departures.isEmpty)
        #expect(plan.sources.compactMap { $0 }.count == source.count)
    }

    @Test func aCutOffSourceIsComparedWithTheTargetsStart() {
        // Validate JSON shows two lines of a long input; Escape JSON String
        // shows all of its longer result.
        let input = #"{"requestId":"req_81f2c9","status":200,"cache":"HIT","user":{"id":4821,"email":"dana@example.com"}}"#
        let source = glyphs(String(input.prefix(40)))
        let escaped = "\"" + input.replacingOccurrences(of: "\"", with: "\\\"") + "\""
        let target = glyphs(escaped)
        #expect(MorphPlan.make(from: source, to: target).strategy == .replace)
        let plan = MorphPlan.make(from: source, to: target, sourceContinues: true)
        #expect(plan.strategy == .diff)
        #expect(plan.departures.isEmpty)
        // And back: the cut-off target matches the start of the full source.
        let back = MorphPlan.make(from: target, to: source, targetContinues: true)
        #expect(back.strategy == .diff)
        #expect(back.sources.allSatisfy { $0 != nil })
    }

    @Test func unrelatedTextIsReplaced() {
        let source = glyphs("2f1c9e0b-6a4d-4c3e-9b8a-7d5e6f1a2b3c")
        let target = glyphs("9d4e2a7f-1b3c-4e5d-8a9b-0c1d2e3f4a5b")
        let plan = MorphPlan.make(from: source, to: target)
        #expect(plan.strategy == .replace)
        #expect(plan.sources.allSatisfy { $0 == nil })
        #expect(plan.departures == Array(source.indices))
    }

    @Test func emptySidesArriveOrLeave() {
        let text = glyphs("abc")
        let arriving = MorphPlan.make(from: [], to: text)
        #expect(arriving.strategy == .replace)
        #expect(arriving.sources == [nil, nil, nil])
        let leaving = MorphPlan.make(from: text, to: [])
        #expect(leaving.departures == [0, 1, 2])
        #expect(leaving.sources.isEmpty)
    }

    @Test func diffFindsALongestCommonSubsequence() throws {
        let a = Array("ABCABBA").map(String.init)
        let b = Array("CBABAC").map(String.init)
        let pairs = try #require(MorphPlan.commonPairs(a, b, maxEdits: 20))
        #expect(pairs.count == 4)
        for (i, j) in pairs {
            #expect(a[i] == b[j])
        }
        // Pairs increase on both sides, so they form a subsequence.
        for (first, second) in zip(pairs, pairs.dropFirst()) {
            #expect(first.0 < second.0 && first.1 < second.1)
        }
    }

    @Test func diffGivesUpBeyondItsEditBudget() {
        let a = Array("abcdefgh").map(String.init)
        let b = Array("stuvwxyz").map(String.init)
        #expect(MorphPlan.commonPairs(a, b, maxEdits: 10) == nil)
        #expect(MorphPlan.commonPairs(a, b, maxEdits: 16)?.isEmpty == true)
    }

    @Test func unitChangeKeepsTheSharedDigits() {
        let source = glyphs("1765644000")
        let target = glyphs("1765644000000")
        let plan = MorphPlan.make(from: source, to: target)
        // The seconds are the start of the milliseconds: a reflow that adds three digits.
        #expect(plan.strategy == .reflow)
        #expect(plan.sources.prefix(10).allSatisfy { $0 != nil })
        #expect(plan.sources.suffix(3).allSatisfy { $0 == nil })
    }
}
