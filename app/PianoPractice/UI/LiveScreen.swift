import SwiftUI

struct LiveScreen: View {
    @ObservedObject var state: AppState
    // The notes sounding and the pedal: this page shows both, so it follows every key.
    @ObservedObject private var input: InputHub
    // The last few notes or chords, grouped by onset so legato and resting fingers stay separate.
    @State private var onsets = Onsets()
    @Environment(\.tokens) private var t
    @Environment(\.compact) private var compact

    init(state: AppState) {
        _state = ObservedObject(wrappedValue: state)
        _input = ObservedObject(wrappedValue: state.input)
    }

    var body: some View {
        let s = state.settings
        let sounding = input.sounding
        let shown = onsets.latest
        let live = !shown.isDisjoint(with: sounding)
        let notes = shown.sorted().map { SpelledNote.fromMidi($0, preferFlat: s.preferFlat) }
        let names = notes.map { $0.label(s.naming) }.joined(separator: "  ")
        let chord = nameChord(shown, naming: s.naming, preferFlat: s.preferFlat)
        let position = notes.count == 1 ? StaffLayout.describe(notes[0].diatonicStep, StaffLayout.autoClef(midi: notes[0].midi)) : nil
        var chords: [StaffChord] = []
        for (i, keys) in onsets.groups.dropLast().suffix(3).enumerated() {
            chords.append(StaffChord(notes: keys.sorted().map { SpelledNote.fromMidi($0, preferFlat: s.preferFlat) }, x: 0.08 + Double(i) * 0.2, kind: .queue))
        }
        if !notes.isEmpty { chords.append(StaffChord(notes: notes, x: 0.78, kind: live ? .live : .target)) }

        return VStack(spacing: 0) {
            HStack(spacing: 24) {
                Title(names.isEmpty ? "--" : names, size: compact ? 36 : 56, color: live ? t.ink : t.secondary)
                    .accessibilityLabel(names.isEmpty ? "还没弹" : names)
                    .accessibilityIdentifier("live_note_title")
                VStack(alignment: .leading) {
                    Text(chord ?? position ?? (shown.isEmpty ? "弹 MIDI 键盘，或点下面的屏幕琴键" : ""))
                        .font(size: compact ? 18 : 24, weight: .semibold)
                        .foregroundStyle(chord != nil ? t.accent : t.text)
                        .accessibilityIdentifier("live_detail")
                    if chord != nil && position == nil {
                        Text("\(shown.count) 个音").font(size: 15).foregroundStyle(t.secondary)
                    }
                }
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, compact ? 2 : 8)
            GrandStaff(chords: chords, showLandmarks: s.showLandmarks).padding(.horizontal, 12)
            Keyboard(state: state)
        }
        .onInput(state.input) { onsets = onsets.on($0) }
        .apply { withToolbar($0) }
    }

    // The bar, by the system's version: the items are the same; iOS 26 adds how the bar treats them.
    @ViewBuilder
    private func withToolbar(_ page: some View) -> some View {
        if #available(iOS 26, *) {
            page.toolbar {
                pedalItem
                    // A status, not a button: no glass under it.
                    .sharedBackgroundVisibility(.hidden)
                SharedToolbar(state: state)
            }
        } else {
            page.toolbar {
                pedalItem
                SharedToolbarItems(state: state)
            }
        }
    }

    private var pedalItem: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            // Lit while the sustain pedal is down; a filled dot, not just a colour change.
            let pedal = input.pedal
            Text(pedal ? "● 延音踏板" : "○ 延音踏板")
                .font(.headline)
                .foregroundStyle(pedal ? t.accent : t.tertiary)
                .fixedSize()
                .padding(.horizontal, 8)
                .accessibilityLabel("延音踏板")
                .accessibilityValue(pedal ? "踩下" : "松开")
                .accessibilityIdentifier("live_pedal")
        }
    }
}
