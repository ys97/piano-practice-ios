/// Keys whose note-ons land within this many ms of a group's first key are one chord.
/// Hand-played block chords spread ~10–30 ms (a beginner's up to ~40); the quickest legato
/// a learner plays, sixteenths at 120 BPM, is 125 ms between onsets. 50 ms splits the two.
let chordWindowMs: Int64 = 50

/// What was played, grouped by onset only: the last `keep` notes or chords, oldest first.
/// A key struck after the window starts a new group, even while earlier keys are held or
/// pedalled, so legato and resting fingers read as separate notes.
struct Onsets: Equatable {
    private(set) var groups: [Set<Int>] = []
    private var start: Int64 = 0
    private var keep = 4

    init(keep: Int = 4) { self.keep = keep }

    var latest: Set<Int> { groups.last ?? [] }

    func on(_ e: InputEvent) -> Onsets {
        guard case let .noteOn(midi, _, time, _) = e else { return self }
        var next = self
        if let last = groups.last, time - start <= chordWindowMs * 1_000_000 {
            next.groups[groups.count - 1] = last.union([midi])
        } else {
            next.groups = Array((groups + [[midi]]).suffix(keep))
            next.start = time
        }
        return next
    }
}
