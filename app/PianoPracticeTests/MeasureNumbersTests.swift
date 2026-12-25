import Testing
@testable import PianoPractice

/// What the counter, loop pill, heat map and history show for a measure index.
struct MeasureNumbersTests {
    /// Beyer 67: a pickup numbered 0, then 1…17.
    private let pickup = MeasureNumbers(printed: Array(0...17))
    /// Twinkle-like: 1…12, as every score without a pickup prints.
    private let plain = MeasureNumbers(printed: Array(1...12))

    @Test func pickupBarReadsWeakStartAndDoesNotCount() {
        #expect(pickup.isPickup(0))
        #expect(!pickup.isPickup(1))
        #expect(pickup.label(0) == "弱起")
        #expect(pickup.label(3) == "3")
        #expect(pickup.phrase(0) == "弱起小节")
        #expect(pickup.phrase(3) == "第 3 小节")
        #expect(pickup.total(18) == 17)
        #expect(pickup.progress(0, of: 18) == "弱起 / 17 小节")
        #expect(pickup.progress(3, of: 18) == "第 3 / 17 小节")
        #expect(pickup.progress(17, of: 18) == "第 17 / 17 小节")
        #expect(pickup.progressSpoken(3, of: 18) == "第 3 小节，共 17 小节")
        #expect(pickup.progressSpoken(0, of: 18) == "弱起小节，共 17 小节")
    }

    @Test func pickupLoopRangeUsesPrintedNumbers() {
        #expect(pickup.loopPill(3, 3) == "循环 3–3 ×")
        #expect(pickup.loopPill(3, 5) == "循环 3–5 ×")
        #expect(pickup.loopPill(0, 2) == "循环 弱起–2 ×")
        #expect(pickup.loopPill(0, 0) == "循环 弱起 ×")
        #expect(pickup.span(3, 5) == "第 3–5 小节")
        #expect(pickup.span(3, 5, dash: " – ") == "第 3 – 5 小节")
        #expect(pickup.span(0, 4, dash: " – ") == "弱起 – 第 4 小节")
        #expect(pickup.span(0, 0) == "弱起小节")
    }

    /// Without a pickup every string reads exactly as before: index + 1, total = measure count.
    @Test func scoresWithoutAPickupAreUnchanged() {
        for numbers in [plain, MeasureNumbers()] {
            #expect(!numbers.isPickup(0))
            #expect(numbers.label(0) == "1")
            #expect(numbers.total(12) == 12)
            #expect(numbers.progress(0, of: 12) == "第 1 / 12 小节")
            #expect(numbers.progress(3, of: 12) == "第 4 / 12 小节")
            #expect(numbers.progressSpoken(3, of: 12) == "第 4 小节，共 12 小节")
            #expect(numbers.loopPill(3, 3) == "循环 4–4 ×")
            #expect(numbers.loopPill(0, 3) == "循环 1–4 ×")
            #expect(numbers.span(0, 3, dash: " – ") == "第 1 – 4 小节")
            #expect(numbers.span(2, 5) == "第 3–6 小节")
            #expect(numbers.phrase(0) == "第 1 小节")
        }
    }

    /// An index past what the page reported keeps counting on from the last printed number.
    @Test func indexPastTheReportedNumbersCountsOn() {
        #expect(pickup.number(18) == 18)
        #expect(MeasureNumbers().number(7) == 8)
        #expect(MeasureNumbers().total(0) == 0)
    }

    @Test func parseReadsThePrintedNumbers() throws {
        let json = #"{"steps":[{"measure":0,"time":0,"notes":[{"midi":67,"hand":"R","dur":0.125}]},{"measure":1,"time":0.125,"notes":[{"midi":64,"hand":"R","dur":0.125}]}],"end":0.75,"measures":3,"nums":[0,1,2],"beats":2,"beatType":4,"bpm":88}"#
        let loaded = try ScoreJSON.parse(json)
        #expect(loaded.numbers.printed == [0, 1, 2])
        #expect(loaded.numbers.label(0) == "弱起")
        let old = try ScoreJSON.parse(json.replacingOccurrences(of: #""nums":[0,1,2],"#, with: ""))
        #expect(old.numbers.printed.isEmpty)
        #expect(old.numbers.label(0) == "1")
    }
}
