import SwiftUI
import UIKit

struct KeyRect {
    let midi: Int
    let left: Double
    let width: Double
    let black: Bool
}

func layoutKeys(_ low: Int, _ high: Int, _ width: Double) -> [KeyRect] {
    let whites = (low...high).filter(isWhiteKey).count
    let w = width / Double(max(1, whites))
    var out: [KeyRect] = []
    var wi = -1
    for m in low...high {
        if isWhiteKey(m) {
            wi += 1
            out.append(KeyRect(midi: m, left: Double(wi) * w, width: w, black: false))
        } else {
            let bw = w * 0.62
            out.append(KeyRect(midi: m, left: Double(wi + 1) * w - bw / 2, width: bw, black: true))
        }
    }
    return out
}

/// Which key is under `p`: black keys first, over the upper 62 %.
func keyAt(_ p: CGPoint, _ keys: [KeyRect], _ size: CGSize) -> Int? {
    guard p.x >= 0, p.x <= size.width, p.y >= 0, p.y <= size.height else { return nil }
    let blackH = size.height * 0.62
    if p.y <= blackH, let k = keys.first(where: { $0.black && p.x >= $0.left && p.x <= $0.left + $0.width }) { return k.midi }
    return keys.first { !$0.black && p.x >= $0.left && p.x <= $0.left + $0.width }?.midi
}

/// Multi-touch keyboard; each finger is tracked so chords and slides work.
/// `marks` tints keys, e.g. the target or a wrong key. `bottomInset` is the part of the keys under the
/// home indicator: nothing is written there.
struct PianoKeyboard: View {
    let low: Int
    let high: Int
    let sounding: Set<Int>
    let onDown: (Int) -> Void
    let onUp: (Int) -> Void
    var marks: [Int: Color] = [:]
    var naming = NoteNaming.letter
    var glyphs: [Int: String] = [:]
    var bottomInset: CGFloat = 0
    @Environment(\.tokens) private var t

    var body: some View {
        let ivory = t.dark ? Color(hex: "CFC9BE") : .white
        let ebony = t.dark ? Color(hex: "111214") : Color(hex: "1F232A")
        Canvas { ctx, size in
            let keys = layoutKeys(low, high, size.width)
            let blackH = size.height * 0.62
            let showAll = (keys.first { !$0.black }?.width ?? 0) > 30
            let textBottom = size.height - bottomInset - 5
            for k in keys where !k.black {
                let fill = marks[k.midi] ?? (sounding.contains(k.midi) ? t.accent.opacity(0.55) : ivory)
                let r = Path(roundedRect: CGRect(x: k.left + 1, y: 0, width: k.width - 2, height: size.height), cornerRadius: 6)
                ctx.fill(r, with: .color(fill))
                ctx.stroke(r, with: .color(.black.opacity(0.2)), lineWidth: 1)
                let isC = k.midi % 12 == 0
                if isC || showAll {
                    let label = midiLabel(k.midi, naming, withOctave: isC)
                    ctx.draw(Text(label).font(.system(size: 11)).tinted(Color(hex: isC ? "222831" : "555B66")),
                             at: CGPoint(x: k.left + k.width / 2, y: textBottom), anchor: .bottom)
                }
                if let g = glyphs[k.midi] {
                    ctx.draw(Text(g).font(.system(size: 18, weight: .bold)).tinted(.white),
                             at: CGPoint(x: k.left + k.width / 2, y: blackH + (textBottom - blackH) / 2 - CGFloat(6)))
                }
            }
            for k in keys where k.black {
                let fill = marks[k.midi] ?? (sounding.contains(k.midi) ? t.accent : ebony)
                ctx.fill(Path(roundedRect: CGRect(x: k.left, y: 0, width: k.width, height: blackH), cornerRadius: 4), with: .color(fill))
                if let g = glyphs[k.midi] {
                    ctx.draw(Text(g).font(.system(size: 14, weight: .bold)).tinted(.white),
                             at: CGPoint(x: k.left + k.width / 2, y: blackH - 6), anchor: .bottom)
                }
            }
        }
        .accessibilityHidden(true)
        .overlay {
            TouchSurface(low: low, high: high, naming: naming, sounding: sounding, glyphs: glyphs, onDown: onDown, onUp: onUp)
        }
    }
}

/// SwiftUI gestures track one touch; a UIView sees every finger. It is also where the keys become
/// accessibility elements: one per key, with its note name and whether it is pressed, hinted or wrong.
private struct TouchSurface: UIViewRepresentable {
    let low: Int
    let high: Int
    let naming: NoteNaming
    let sounding: Set<Int>
    let glyphs: [Int: String]
    let onDown: (Int) -> Void
    let onUp: (Int) -> Void

    func makeUIView(context: Context) -> TouchView {
        let v = TouchView()
        v.isMultipleTouchEnabled = true
        v.backgroundColor = .clear
        v.accessibilityIdentifier = "keyboard"
        return v
    }

    func updateUIView(_ v: TouchView, context: Context) {
        v.onDown = onDown
        v.onUp = onUp
        v.configure(low: low, high: high, naming: naming, sounding: sounding, glyphs: glyphs)
    }

    final class KeyElement: UIAccessibilityElement {
        var midi = 0
        var play: (Int) -> Void = { _ in }
        /// The key's outline in the keyboard view: a white key is an L or T around its black neighbours.
        var shape = UIBezierPath()

        // Computed when asked for, so it follows the view wherever layout puts it.
        override var accessibilityPath: UIBezierPath? {
            get { (accessibilityContainer as? UIView).map { UIAccessibility.convertToScreenCoordinates(shape, in: $0) } }
            set {}
        }

        override var accessibilityFrame: CGRect {
            get { accessibilityPath?.bounds ?? .zero }
            set {}
        }

        // VoiceOver's double tap strikes the key.
        override func accessibilityActivate() -> Bool {
            play(midi)
            return true
        }
    }

    final class TouchView: UIView {
        var onDown: (Int) -> Void = { _ in }
        var onUp: (Int) -> Void = { _ in }
        private var low = 36
        private var high = 84
        private var naming = NoteNaming.letter
        private var sounding: Set<Int> = []
        private var glyphs: [Int: String] = [:]
        private var active: [ObjectIdentifier: Int] = [:]
        private var elements: [KeyElement] = []

        func configure(low: Int, high: Int, naming: NoteNaming, sounding: Set<Int>, glyphs: [Int: String]) {
            let rebuild = low != self.low || high != self.high || naming != self.naming || elements.isEmpty
            self.low = low
            self.high = high
            self.naming = naming
            self.sounding = sounding
            self.glyphs = glyphs
            if rebuild { buildElements() }
            refreshElements()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            refreshElements()
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            refreshElements()
        }

        private func buildElements() {
            elements = (low...high).map { midi in
                let e = KeyElement(accessibilityContainer: self)
                e.midi = midi
                e.accessibilityIdentifier = "key_\(midi)"
                e.accessibilityLabel = midiLabel(midi, naming)
                e.accessibilityTraits = .button
                e.play = { [weak self] m in
                    self?.onDown(m)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self?.onUp(m) }
                }
                return e
            }
            accessibilityElements = elements
        }

        private func refreshElements() {
            let blackH = bounds.height * 0.62
            // The part of the keys under the home indicator is left out: a touch there belongs to the system first.
            let bottom = bounds.height - safeAreaInsets.bottom
            let frames = Dictionary(uniqueKeysWithValues: layoutKeys(low, high, bounds.width).map { ($0.midi, $0) })
            for e in elements {
                guard let k = frames[e.midi] else { continue }
                if k.black {
                    e.shape = UIBezierPath(rect: CGRect(x: k.left, y: 0, width: k.width, height: blackH))
                } else {
                    // Full width below the black keys; above, what its black neighbours leave of it. The
                    // middle of the outline is always the key's own, so a tap there strikes it.
                    let right = k.left + k.width
                    let l = frames[e.midi - 1].flatMap { $0.black ? $0.left + $0.width : nil } ?? k.left
                    let r = frames[e.midi + 1].flatMap { $0.black ? $0.left : nil } ?? right
                    let p = UIBezierPath()
                    p.move(to: CGPoint(x: l, y: 0))
                    for (x, y) in [(r, 0), (r, blackH), (right, blackH), (right, bottom), (k.left, bottom), (k.left, blackH), (l, blackH)] {
                        p.addLine(to: CGPoint(x: x, y: y))
                    }
                    p.close()
                    e.shape = p
                }
                let state = [sounding.contains(e.midi) ? "按下" : nil, glyphs[e.midi] == "•" ? "提示" : nil, glyphs[e.midi] == "✗" ? "错音" : nil]
                e.accessibilityValue = state.compactMap { $0 }.joined(separator: " ")
            }
        }

        private func update(_ touches: Set<UITouch>, ended: Bool) {
            let keys = layoutKeys(low, high, bounds.width)
            for touch in touches {
                let id = ObjectIdentifier(touch)
                let key = ended ? nil : keyAt(touch.location(in: self), keys, bounds.size)
                let prev = active[id]
                guard key != prev else { continue }
                if let prev { onUp(prev) }
                if let key {
                    active[id] = key
                    onDown(key)
                } else {
                    active[id] = nil
                }
            }
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { update(touches, ended: false) }
        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) { update(touches, ended: false) }
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { update(touches, ended: true) }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { update(touches, ended: true) }
    }
}

/// The on-screen keyboard wired to the app's input. Hidden on a phone with a MIDI keyboard plugged in,
/// where the score needs the room more than the on-screen keys. The keys run to the bottom edge of the
/// screen, past the home indicator's inset.
struct Keyboard: View {
    @ObservedObject var state: AppState
    // Followed here, not by the page: a key press redraws the keys, not the page around them.
    @ObservedObject private var input: InputHub
    var low = 36
    var high = 84
    var marks: [Int: Color] = [:]
    var height: CGFloat = 132
    var glyphs: [Int: String] = [:]
    @Environment(\.compact) private var compact

    init(state: AppState, low: Int = 36, high: Int = 84, marks: [Int: Color] = [:], height: CGFloat = 132, glyphs: [Int: String] = [:]) {
        _state = ObservedObject(wrappedValue: state)
        _input = ObservedObject(wrappedValue: state.input)
        self.low = low
        self.high = high
        self.marks = marks
        self.height = height
        self.glyphs = glyphs
    }

    var body: some View {
        if !isKeyboardHidden(compact: compact, midiConnected: state.midi.state.connected != nil) {
            GeometryReader { geo in
                PianoKeyboard(
                    low: low, high: high, sounding: input.sounding, onDown: state.screenKeyDown, onUp: state.screenKeyUp,
                    marks: marks, naming: state.settings.naming, glyphs: glyphs, bottomInset: geo.safeAreaInsets.bottom,
                )
                .ignoresSafeArea(.container, edges: .bottom)
            }
            .frame(height: compact ? min(height, 80) : height)
            .padding(.horizontal, 8)
            .padding(.top, compact ? 2 : 6)
        }
    }
}

func isKeyboardHidden(compact: Bool, midiConnected: Bool) -> Bool { compact && midiConnected }

/// Calls `onEvent` for every key and pedal event while the view is on screen.
struct OnInput: ViewModifier {
    let hub: InputHub
    let onEvent: (InputEvent) -> Void
    @State private var subscription: InputSubscription?

    func body(content: Content) -> some View {
        content
            .onAppear { subscription = hub.subscribe { onEvent($0) } }
            .onDisappear {
                subscription?.cancel()
                subscription = nil
            }
    }
}

extension View {
    func onInput(_ hub: InputHub, _ f: @escaping (InputEvent) -> Void) -> some View { modifier(OnInput(hub: hub, onEvent: f)) }
}
