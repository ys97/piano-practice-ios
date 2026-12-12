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
/// `marks` tints keys, e.g. the target or a wrong key.
struct PianoKeyboard: View {
    let low: Int
    let high: Int
    let sounding: Set<Int>
    let onDown: (Int) -> Void
    let onUp: (Int) -> Void
    var marks: [Int: Color] = [:]
    var naming = NoteNaming.letter
    var glyphs: [Int: String] = [:]
    @Environment(\.tokens) private var t

    var body: some View {
        let ivory = t.dark ? Color(hex: "CFC9BE") : .white
        let ebony = t.dark ? Color(hex: "111214") : Color(hex: "1F232A")
        Canvas { ctx, size in
            let keys = layoutKeys(low, high, size.width)
            let blackH = size.height * 0.62
            let showAll = (keys.first { !$0.black }?.width ?? 0) > 30
            for k in keys where !k.black {
                let fill = marks[k.midi] ?? (sounding.contains(k.midi) ? t.accent.opacity(0.55) : ivory)
                let r = Path(roundedRect: CGRect(x: k.left + 1, y: 0, width: k.width - 2, height: size.height), cornerRadius: 6)
                ctx.fill(r, with: .color(fill))
                ctx.stroke(r, with: .color(.black.opacity(0.2)), lineWidth: 1)
                let isC = k.midi % 12 == 0
                if isC || showAll {
                    let label = midiLabel(k.midi, naming, withOctave: isC)
                    ctx.draw(Text(label).font(.system(size: 11)).foregroundStyle(Color(hex: isC ? "222831" : "555B66")),
                             at: CGPoint(x: k.left + k.width / 2, y: size.height - 6), anchor: .bottom)
                }
                if let g = glyphs[k.midi] {
                    ctx.draw(Text(g).font(.system(size: 18, weight: .bold)).foregroundStyle(.white),
                             at: CGPoint(x: k.left + k.width / 2, y: blackH + (size.height - blackH) / 2 - 8))
                }
            }
            for k in keys where k.black {
                let fill = marks[k.midi] ?? (sounding.contains(k.midi) ? t.accent : ebony)
                ctx.fill(Path(roundedRect: CGRect(x: k.left, y: 0, width: k.width, height: blackH), cornerRadius: 4), with: .color(fill))
                if let g = glyphs[k.midi] {
                    ctx.draw(Text(g).font(.system(size: 14, weight: .bold)).foregroundStyle(.white),
                             at: CGPoint(x: k.left + k.width / 2, y: blackH - 6), anchor: .bottom)
                }
            }
        }
        .overlay { TouchSurface(low: low, high: high, onDown: onDown, onUp: onUp) }
        .accessibilityElement()
        .accessibilityLabel("屏幕键盘")
        .accessibilityIdentifier("keyboard")
    }
}

/// SwiftUI gestures track one touch; a UIView sees every finger.
private struct TouchSurface: UIViewRepresentable {
    let low: Int
    let high: Int
    let onDown: (Int) -> Void
    let onUp: (Int) -> Void

    func makeUIView(context: Context) -> TouchView {
        let v = TouchView()
        v.isMultipleTouchEnabled = true
        v.backgroundColor = .clear
        return v
    }

    func updateUIView(_ v: TouchView, context: Context) {
        v.low = low
        v.high = high
        v.onDown = onDown
        v.onUp = onUp
    }

    final class TouchView: UIView {
        var low = 36
        var high = 84
        var onDown: (Int) -> Void = { _ in }
        var onUp: (Int) -> Void = { _ in }
        private var active: [ObjectIdentifier: Int] = [:]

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
/// where the score needs the room more than the on-screen keys.
struct Keyboard: View {
    let state: AppState
    var low = 36
    var high = 84
    var marks: [Int: Color] = [:]
    var height: CGFloat = 132
    var glyphs: [Int: String] = [:]
    @Environment(\.compact) private var compact

    var body: some View {
        if !isKeyboardHidden(compact: compact, midiConnected: state.midi.state.connected != nil) {
            PianoKeyboard(
                low: low, high: high, sounding: state.input.sounding, onDown: state.screenKeyDown, onUp: state.screenKeyUp,
                marks: marks, naming: state.settings.naming, glyphs: glyphs,
            )
            .frame(height: compact ? min(height, 84) : height)
            .padding(.horizontal, 8)
            .padding(.vertical, compact ? 2 : 6)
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
