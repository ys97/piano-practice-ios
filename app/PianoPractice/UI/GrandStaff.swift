import SwiftUI

enum NoteKind { case live, target, queue, hit, wrong }

/// Notes drawn at one horizontal position. `x` runs 0...1 across the note area.
/// Notes go to `clef` if set, else each to the staff its pitch belongs on.
struct StaffChord {
    let notes: [SpelledNote]
    let x: Double
    let kind: NoteKind
    var clef: Clef? = nil
    var label: String? = nil
}

private typealias M = StaffMetrics

/// The staff's horizontal extent for one drawing: where notes go and where the staff ends.
private struct Frame {
    let start: Double
    let end: Double
    let rightX: Double
}

private struct StaffColors {
    let ink: Color
    let line: Color
    let landmark: Color
    let live: Color
    let hit: Color
    let wrong: Color
}

struct GrandStaff: View {
    let chords: [StaffChord]
    var showLandmarks = true
    var only: Clef? = nil
    var keySignature = KeySignature.c
    @Environment(\.tokens) private var t
    @Environment(\.compact) private var compact

    var body: some View {
        let colors = StaffColors(ink: t.ink, line: t.ink.opacity(0.55), landmark: t.missed.opacity(0.5), live: t.accent, hit: t.correct, wrong: t.wrong)
        // Show the staves plus room for the notes' ledger lines, stems and labels.
        let ys = chords.flatMap { c in c.notes.map { StaffLayout.stepToY($0.diatonicStep, c.clef ?? StaffLayout.autoClef($0)) } }
        let staffTop = only == .bass ? M.bassTopY : M.trebleTopY
        let staffBottom = only == .treble ? M.trebleBottomY : M.bassBottomY
        let margin = chords.contains { $0.label != nil } ? 74.0 : 52.0
        let top = min(staffTop - 34, (ys.min() ?? staffTop) - margin)
        let bottom = max(staffBottom + 30, (ys.max() ?? staffBottom) + margin)
        let keyCount = abs(keySignature.fifths)
        let noteAreaStart = keyCount == 0 ? M.noteAreaStart : max(M.noteAreaStart, M.leftX + 68 + Double(keyCount - 1) * 14 + 32)
        Canvas { ctx, size in
            // On a phone in landscape the staff gets narrower, not smaller: the notes stay as large as the
            // height allows.
            let span = bottom - top
            let aspect = Double(size.width / max(1, size.height))
            let width: Double = compact ? min(M.width, max(560 + Double(keyCount) * 12, aspect * span)) : M.width
            let scale = min(Double(size.width) / width, Double(size.height) / span)
            let f = Frame(start: noteAreaStart, end: width - (M.width - M.noteAreaEnd), rightX: width - (M.width - M.rightX))
            ctx.translateBy(x: (size.width - CGFloat(width * scale)) / 2, y: (size.height - CGFloat(span * scale)) / 2 - CGFloat(top * scale))
            ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
            drawStaff(&ctx, colors, f)
            if showLandmarks { drawLandmarks(&ctx, colors, f) }
            for c in chords { drawChord(&ctx, c, colors, f) }
        }
        .clipped()
        .accessibilityLabel(description)
    }

    private var description: String {
        var s = "五线谱"
        if keySignature != .c { s += " \(keySignature.zh)" }
        let visible = chords.filter { $0.kind == .target || $0.kind == .live }.flatMap(\.notes)
        if !visible.isEmpty { s += ": " + visible.map { $0.label(.letter) }.joined(separator: " ") }
        return s
    }

    private func line(_ ctx: inout GraphicsContext, _ color: Color, _ a: CGPoint, _ b: CGPoint, _ w: Double, dash: [CGFloat] = []) {
        var p = Path()
        p.move(to: a)
        p.addLine(to: b)
        ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: w, dash: dash))
    }

    private func circle(_ ctx: inout GraphicsContext, _ color: Color, _ r: Double, _ c: CGPoint) {
        ctx.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(color))
    }

    private func text(_ ctx: inout GraphicsContext, _ s: String, _ x: Double, _ y: Double, _ size: Double, _ color: Color, bold: Bool = false) {
        ctx.draw(Text(s).font(.system(size: size, weight: bold ? .semibold : .regular)).tinted(color), at: CGPoint(x: x, y: y))
    }

    private func drawStaff(_ ctx: inout GraphicsContext, _ c: StaffColors, _ f: Frame) {
        let treble = only != .bass
        let bass = only != .treble
        for i in 0..<5 {
            let yt = M.trebleTopY + Double(i) * M.lineSpacing
            let yb = M.bassTopY + Double(i) * M.lineSpacing
            if treble { line(&ctx, c.line, CGPoint(x: M.leftX, y: yt), CGPoint(x: f.rightX, y: yt), 1.3) }
            if bass { line(&ctx, c.line, CGPoint(x: M.leftX, y: yb), CGPoint(x: f.rightX, y: yb), 1.3) }
        }
        let y0 = treble ? M.trebleTopY : M.bassTopY
        let y1 = bass ? M.bassBottomY : M.trebleBottomY
        line(&ctx, c.ink, CGPoint(x: M.leftX, y: y0), CGPoint(x: M.leftX, y: y1), 1.6)
        line(&ctx, c.ink, CGPoint(x: f.rightX - 6, y: y0), CGPoint(x: f.rightX - 6, y: y1), 1.6)
        line(&ctx, c.ink, CGPoint(x: f.rightX, y: y0), CGPoint(x: f.rightX, y: y1), 4)
        if treble { drawTrebleClef(&ctx, c.ink, M.leftX + 34, StaffLayout.stepToY(4, .treble)) }
        if bass { drawBassClef(&ctx, c.ink, M.leftX + 32, StaffLayout.stepToY(-4, .bass)) }
        if keySignature.fifths != 0 {
            let acc = keySignature.fifths > 0 ? 1 : -1
            for clef in [Clef.treble, .bass] where clef == .treble ? treble : bass {
                for (i, step) in keySignature.accidentalSteps(clef).enumerated() {
                    drawAccidental(&ctx, acc, M.leftX + 68 + Double(i) * 14, StaffLayout.stepToY(step, clef), c.ink)
                }
            }
        }
        if only != nil { return }
        let top = M.trebleTopY, bottom = M.bassBottomY, mid = (top + bottom) / 2, bx = M.leftX - 8
        var brace = Path()
        brace.move(to: CGPoint(x: bx, y: top))
        brace.addCurve(to: CGPoint(x: bx - 22, y: mid), control1: CGPoint(x: bx - 18, y: top + 14), control2: CGPoint(x: bx - 10, y: mid - 22))
        brace.addCurve(to: CGPoint(x: bx, y: bottom), control1: CGPoint(x: bx - 10, y: mid + 22), control2: CGPoint(x: bx - 18, y: bottom - 14))
        brace.addCurve(to: CGPoint(x: bx - 15, y: mid), control1: CGPoint(x: bx - 11, y: bottom - 18), control2: CGPoint(x: bx - 3, y: mid + 20))
        brace.addCurve(to: CGPoint(x: bx, y: top), control1: CGPoint(x: bx - 3, y: mid - 20), control2: CGPoint(x: bx - 11, y: top + 18))
        brace.closeSubpath()
        ctx.fill(brace, with: .color(c.ink))
    }

    // Hand-tuned G clef; origin on the G4 line.
    private func drawTrebleClef(_ ctx: inout GraphicsContext, _ ink: Color, _ ox: Double, _ oy: Double) {
        func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: ox + x, y: oy + y) }
        var path = Path()
        path.move(to: p(-2, 2))
        let curves: [(Double, Double, Double, Double, Double, Double)] = [
            (-10, 2, -13, -10, -4, -14), (6, -18, 15, -10, 14, 2), (13, 14, 0, 20, -10, 14), (-22, 7, -21, -12, -8, -24),
            (4, -35, 11, -48, 8, -62), (6, -71, -1, -74, -4, -66), (-7, -57, -2, -34, 2, 10), (4, 24, 3, 34, -4, 38), (-10, 41, -16, 37, -15, 31),
        ]
        for c in curves { path.addCurve(to: p(c.4, c.5), control1: p(c.0, c.1), control2: p(c.2, c.3)) }
        ctx.stroke(path, with: .color(ink), style: StrokeStyle(lineWidth: 3.4, lineCap: .round))
        circle(&ctx, ink, 3.4, p(-12, 31))
    }

    // F clef; origin on the F3 line.
    private func drawBassClef(_ ctx: inout GraphicsContext, _ ink: Color, _ ox: Double, _ oy: Double) {
        func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: ox + x, y: oy + y) }
        circle(&ctx, ink, 4.5, p(-11, 0))
        var path = Path()
        path.move(to: p(-12, -1))
        path.addCurve(to: p(6, -14), control1: p(-14, -13), control2: p(-3, -19))
        path.addCurve(to: p(7, 21), control1: p(16, -9), control2: p(17, 8))
        path.addCurve(to: p(-18, 38), control1: p(-1, 30), control2: p(-11, 35))
        ctx.stroke(path, with: .color(ink), style: StrokeStyle(lineWidth: 4.4, lineCap: .round))
        circle(&ctx, ink, 3.1, p(22, -8))
        circle(&ctx, ink, 3.1, p(22, 8))
    }

    private func drawLandmarks(_ ctx: inout GraphicsContext, _ c: StaffColors, _ f: Frame) {
        let lineStart = max(M.leftX + 76, f.start - 16)
        for (note, clef) in StaffLayout.landmarks {
            if let only, clef != only { continue }
            let y = StaffLayout.stepToY(note.diatonicStep, clef)
            line(&ctx, c.landmark, CGPoint(x: lineStart, y: y), CGPoint(x: f.rightX - 54, y: y), 1.2, dash: [4, 5])
            ctx.fill(Path(roundedRect: CGRect(x: f.rightX - 52, y: y - 8, width: 30, height: 16), cornerRadius: 4), with: .color(c.landmark.opacity(0.16)))
            let letter = Array("CDEFGAB")[note.letter]
            text(&ctx, "\(letter)\(note.octave)", f.rightX - 37, y, 10, c.landmark.opacity(0.9), bold: true)
        }
    }

    private func drawChord(_ ctx: inout GraphicsContext, _ chord: StaffChord, _ c: StaffColors, _ f: Frame) {
        let color: Color = switch chord.kind {
        case .live: c.live
        case .target: c.ink
        case .queue: c.ink.opacity(0.35)
        case .hit: c.hit
        case .wrong: c.wrong
        }
        let x = f.start + chord.x * (f.end - f.start)
        let groups = Dictionary(grouping: chord.notes) { chord.clef ?? StaffLayout.autoClef($0) }
        var labelY = Double.nan
        for clef in [Clef.treble, .bass] {
            guard let notes = groups[clef] else { continue }
            let extent = drawStaffChord(&ctx, notes.sorted { $0.diatonicStep < $1.diatonicStep }, x, clef, color, chord.kind)
            if clef == .treble || labelY.isNaN { labelY = extent }
        }
        if let label = chord.label {
            let y = groups[.treble] != nil ? min(labelY - 14, M.trebleTopY - 22) : max(labelY + 14, M.bassBottomY + 22)
            text(&ctx, label, x, y, 14, color, bold: true)
        }
    }

    /// Engraves one staff's part of a chord: shared stem, seconds set off to the other side,
    /// accidentals staggered. Returns the top y (treble) or bottom y (bass) for the label.
    private func drawStaffChord(_ ctx: inout GraphicsContext, _ notes: [SpelledNote], _ x: Double, _ clef: Clef, _ color: Color, _ kind: NoteKind) -> Double {
        let steps = notes.map(\.diatonicStep)
        let stemUp = Double(steps.reduce(0, +)) / Double(steps.count) < Double(StaffLayout.middleStep(clef))
        let headW = 19.0
        var shift = Array(repeating: 0.0, count: notes.count)
        let order = stemUp ? Array(notes.indices) : Array(notes.indices.reversed())
        for k in order.indices.dropFirst() {
            let i = order[k], prev = order[k - 1]
            if abs(steps[i] - steps[prev]) == 1 && shift[prev] == 0 { shift[i] = stemUp ? headW : -headW }
        }
        let minShift = shift.min() ?? 0, maxShift = shift.max() ?? 0
        for s in Set(steps.flatMap { StaffLayout.ledgerSteps($0, clef) }) {
            let y = StaffLayout.stepToY(s, clef)
            line(&ctx, color, CGPoint(x: x - 16 + minShift, y: y), CGPoint(x: x + 16 + maxShift, y: y), 1.6)
        }
        // Accidentals top to bottom, stepping left when they would collide; skip those the key implies.
        var column = 0
        var lastAccStep = Int.max
        let accBase = x - 22 + minShift
        for n in notes.reversed() {
            if n.accidental == keySignature.accidentalForLetter(n.letter) { continue }
            if lastAccStep != Int.max && lastAccStep - n.diatonicStep < 6 { column += 1 } else { column = 0 }
            lastAccStep = n.diatonicStep
            drawAccidental(&ctx, n.accidental, accBase - Double(column) * 12, StaffLayout.stepToY(n.diatonicStep, clef), color)
        }
        let ys = steps.map { StaffLayout.stepToY($0, clef) }
        let top = ys.min()!, bottom = ys.max()!
        let stemX = stemUp ? x + 8.5 : x - 8.5
        if stemUp {
            line(&ctx, color, CGPoint(x: stemX, y: bottom - 2), CGPoint(x: stemX, y: top - 46), 1.8)
        } else {
            line(&ctx, color, CGPoint(x: stemX, y: top + 2), CGPoint(x: stemX, y: bottom + 46), 1.8)
        }
        for i in notes.indices {
            let cx = x + shift[i], cy = ys[i]
            var head = ctx
            head.translateBy(x: cx, y: cy)
            head.rotate(by: .degrees(-18))
            if kind == .live || kind == .hit {
                head.fill(Path(ellipseIn: CGRect(x: -15, y: -11.5, width: 30, height: 23)), with: .color(color.opacity(0.18)))
            }
            head.fill(Path(ellipseIn: CGRect(x: -9.5, y: -7, width: 19, height: 14)), with: .color(color))
            // A wrong key also carries a cross, so it never depends on red alone.
            if kind == .wrong {
                let gx = cx + 16
                line(&ctx, color, CGPoint(x: gx, y: cy - 6), CGPoint(x: gx + 12, y: cy + 6), 2.6)
                line(&ctx, color, CGPoint(x: gx, y: cy + 6), CGPoint(x: gx + 12, y: cy - 6), 2.6)
            }
        }
        return clef == .treble ? min(top, stemUp ? top - 46 : top) : max(bottom, stemUp ? bottom : bottom + 46)
    }

    private func drawAccidental(_ ctx: inout GraphicsContext, _ acc: Int, _ x: Double, _ y: Double, _ color: Color) {
        func l(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, _ w: Double) { line(&ctx, color, CGPoint(x: x1, y: y1), CGPoint(x: x2, y: y2), w) }
        func flat(_ fx: Double) {
            l(fx, y - 16, fx, y + 6, 1.5)
            var bowl = Path()
            bowl.move(to: CGPoint(x: fx, y: y + 6))
            bowl.addCurve(to: CGPoint(x: fx, y: y - 2), control1: CGPoint(x: fx + 10, y: y), control2: CGPoint(x: fx + 9, y: y - 7))
            ctx.stroke(bowl, with: .color(color), lineWidth: 2.2)
        }
        if acc > 0 {
            l(x - 2.5, y - 11, x - 2.5, y + 12, 1.4)
            l(x + 2.5, y - 12, x + 2.5, y + 11, 1.4)
            l(x - 6, y - 3, x + 6, y - 6, 3)
            l(x - 6, y + 5, x + 6, y + 2, 3)
            if acc > 1 { circle(&ctx, color, 2, CGPoint(x: x + 8, y: y - 8)) }
        } else if acc == 0 {
            l(x - 3, y - 13, x - 3, y + 6, 1.5)
            l(x + 3, y - 6, x + 3, y + 13, 1.5)
            l(x - 3, y - 4, x + 3, y - 6, 2.4)
            l(x - 3, y + 6, x + 3, y + 4, 2.4)
        } else {
            flat(x - 3)
            if acc < -1 { flat(x - 11) }
        }
    }
}
