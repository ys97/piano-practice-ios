# 钢琴练习 for iOS

A native Swift / SwiftUI port of the Android app [nimrc/piano-practice](https://github.com/nimrc/piano-practice), for iPhone and iPad.
It reads a MIDI keyboard through CoreMIDI, or takes the on-screen keys, and covers live note display,
sight-reading, score following with the Beyer and Thompson courses, intervals and a metronome.

- **Ported from:** piano-practice `f2aa88654077e090698c5ea3b312829a8788299a`
  ("Turn the web 识谱 drill into 弹奏显谱…", #40). The `web/` folder of that repo is not part of this port.
- **Deployment target:** iOS 27.2, the latest the Xcode 27.2 SDK supports. No older iOS is supported, and there are no `#available` checks.
- **Bundle ID:** `com.nimrc.piano` (the Android applicationId). Version 0.5.0 (5), the same as Android.
- **UI:** the system's own Liquid Glass. Nothing of the Android glass (COUI, blur stacks, shaders) is ported. See [Liquid Glass](#liquid-glass).

## Build and run

Requirements: Xcode 27.2 and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).
The generated `app/PianoPractice.xcodeproj` is not checked in.

```sh
cd app
xcodegen
# Tests on a simulator
xcodebuild test -project PianoPractice.xcodeproj -scheme PianoPractice \
  -destination 'platform=iOS Simulator,name=<an iOS 27.2 simulator>' CODE_SIGNING_ALLOWED=NO
```

### On your iPhone or iPad

1. Connect the device by USB (or pair it in Xcode's Devices window), unlock it, and turn on Developer Mode
   (Settings → Privacy & Security → Developer Mode) if iOS asks.
2. `cd app && xcodegen && open PianoPractice.xcodeproj`
3. Select the **PianoPractice** target → **Signing & Capabilities** → tick *Automatically manage signing* and pick
   your **Team**. With a free Apple ID, also change the bundle identifier to something unique, e.g. `com.<you>.piano`.
4. Pick your device in the toolbar's run destination and press **Run** (⌘R).
5. With a free Apple ID, trust the developer on first launch: Settings → General → VPN & Device Management.

From the command line instead:

```sh
cd app && xcodegen
xcodebuild -project PianoPractice.xcodeproj -scheme PianoPractice -destination 'id=<device udid>' \
  -derivedDataPath build DEVELOPMENT_TEAM=<team id> -allowProvisioningUpdates build
xcrun devicectl device install app --device <device udid> build/Build/Products/Debug-iphoneos/PianoPractice.app
```

Plug a class-compliant USB MIDI keyboard in with a USB-C (or Lightning camera) adapter. The app connects on its
own, and reconnects when the keyboard is plugged back in. For a Bluetooth MIDI keyboard, use 设置 → the MIDI status
→ 扫描蓝牙 MIDI 键盘.

## Layout

| Path | What |
| --- | --- |
| `app/project.yml` | XcodeGen spec: app and unit-test targets, iOS 27.2, ZIPFoundation via SwiftPM |
| `app/PianoPractice/Music` | notes, spelling, intervals, chord names, staff geometry |
| `app/PianoPractice/MIDI` | CoreMIDI controller (hot-plug, auto-connect), UMP → bytes → `MidiParser`, input hub, onsets |
| `app/PianoPractice/Audio` | AVAudioEngine source node (sampled piano, synth fallback, metronome on exact frames), player, loopback guard |
| `app/PianoPractice/Practice` | followers (等待/弹性/按速度), scoring, accompaniment, recording + .mid export, quizzes, practice store |
| `app/PianoPractice/Course` | course index, progress, pass criteria, course-pack zips |
| `app/PianoPractice/Score` | MusicXML / .mxl decoding, the OSMD score page and robot-hands page bridges |
| `app/PianoPractice/UI`, `App` | SwiftUI screens and sheets, app state and settings |
| `app/Resources` | bundled scores, piano samples, and the OSMD and robot-hands web pages (unchanged from Android) |
| `app/PianoPracticeTests` | Swift Testing ports of the Android unit tests, plus MIDI input and web-page tests |

## Parity checklist

✅ ported · ⚠️ ported with a difference · ❌ not ported

### Shell

| Feature | | Notes |
| --- | --- | --- |
| Six pages: 实时 识谱 跟弹 教程 音程 节拍器 | ⚠️ | A rail of system glass buttons on the leading edge, as on Android, instead of `TabView`. The iPhone tab bar holds five tabs and would move two into 更多 behind a second navigation bar. On iPad, the top tab bar or sidebar takes the navigation bar's room from the page controls. The rail shows icons on a phone and icons with labels on iPad. |
| Top bar with page controls, MIDI status, settings | ✅ | A native navigation bar. Page titles are dropped except on 实时: the rail names the page. |
| MIDI status ●◌✗○, devices sheet | ✅ | |
| Toasts "已连接 X" / "X 已断开，插回后会自动重连" | ✅ | A glass capsule (`glassEffect`). |
| Landscape only, screen kept on, system bars hidden | ⚠️ | iPhone is landscape only. iPadOS 26+ ignores orientation locks for resizable apps, so iPad also runs in portrait, and the layouts adapt. |
| On-screen keyboard hidden on a phone with MIDI connected | ✅ | |
| Dark (default) and light colour tokens from DESIGN.md | ✅ | Used for content: staff, keys, feedback, cards, score paper. |

### Input and sound

| Feature | | Notes |
| --- | --- | --- |
| USB MIDI keyboards, auto-connect, hot-plug and unplug | ✅ | CoreMIDI notifications. USB is preferred over Bluetooth, then virtual; "Network Session 1" is skipped. |
| Bluetooth MIDI scan and connect | ⚠️ | The system's `CABTMIDICentralViewController`, not a custom scanner. Paired keyboards then appear in the device list. |
| Running status, real-time bytes, SysEx, velocity-0 note-off, sustain pedal | ✅ | |
| On-screen multi-touch keyboard, chords and slides | ✅ | |
| Event timestamps on one clock with the audio output | ✅ | Host time (`mach_absolute_time`) for CoreMIDI, render timestamps and the metronome. |
| Sampled upright piano (2 velocity layers), synth fallback, metronome clicks | ⚠️ | Same samples, re-encoded from Ogg Vorbis to AAC (`.m4a`, 96 kbit/s) because iOS cannot decode Ogg Vorbis. |
| App playback on the keyboard (MIDI channel 2) with loopback guard | ✅ | |
| App 跟随 MIDI 输入发声 | ✅ | |
| Debug adb broadcast to inject MIDI | ❌ | Android debugging aid. The tests feed UMP words through the controller's own input path instead. |

### 实时

| Feature | | Notes |
| --- | --- | --- |
| Note and chord names, staff position, onsets grouped by 50 ms, last four groups on the grand staff | ✅ | |
| Pedal indicator, anchor lines | ✅ | |

### 识谱

| Feature | | Notes |
| --- | --- | --- |
| 单音 / 双音 / 三和弦, clefs 高音 / 低音 / 大谱表, key signatures C G D A F B♭ E♭, accidentals, range | ✅ | Range uses two native sliders. |
| 显示音名 hint, 听目标音, 跳过, stats, prefs saved | ✅ | |

### 跟弹

| Feature | | Notes |
| --- | --- | --- |
| Built-in pieces, imported library (rename/delete), MusicXML / .mxl picker | ✅ | `fileImporter`. Rename has no UI on Android either; the store supports it. |
| OSMD score rendering, cursor, colouring and tags, theme, zoom 80–140 % | ✅ | The bundled `score.html`/`score.js` run unchanged in `WKWebView`, served by a URL scheme handler, with a `window.Android` shim. |
| Modes 等待 / 弹性 / 按速度, count-in, tolerance 宽松/标准/严格, hold check | ✅ | |
| Hands 左/双/右, one-hand pieces | ✅ | |
| Loop by switch / slider / tap / long-press on measures, 练难点 | ✅ | |
| 琴键提示, 看当前手型, robot hands window (drag, tuck into edge, 指法规划中…) | ✅ | The bundled hands page (module + worker) runs unchanged in `WKWebView`. |
| Teacher part show/hide and volume, other-hand volume | ✅ | |
| Speed control (TempoScale, 慢速 ↔ 原速), ladder auto speed-up | ✅ | |
| Heat map, result figures, 回放, 练习记录 sheet, .mid export | ✅ | Export through `fileExporter`. |
| 下一首 chip, previous / next course piece, last opened piece restored | ✅ | |

### 教程

| Feature | | Notes |
| --- | --- | --- |
| Beyer (200 entries) and Thompson 1 (29 entries) with all their scores | ✅ | |
| Hero card, ruler, groups, 目录 jump sheet, 已学到 sheet, progress lines, stats | ✅ | |
| Course packs: zip import (zip-slip checks, 64 MB cap), list, delete | ✅ | ZIPFoundation. |

### 音程 · 节拍器

| Feature | | Notes |
| --- | --- | --- |
| Interval modes 弹出第二个音 / 识别谱上音程 / 听辨音程, directions, harmonic, interval set, prefs | ✅ | |
| Metronome 30–240, presets, ±1/±5, Tap, 2/4 3/4 4/4 6/8, 1–12 beats, unit, accent, beat lights | ✅ | |
| Rhythm detection 每拍 / 半拍 / 1/4 拍, deviation strip | ✅ | |

### Settings and saved state

| Feature | | Notes |
| --- | --- | --- |
| 外观, 音名, 谱面大小, 降号拼写, 锚点辅助线, 机器手, MIDI 发声, 起始速度, 提速分数, 判定松紧度, 长音时值检测, 过关标准, 练琴统计 | ✅ | `UserDefaults`, with Android's preference keys. |
| Practice records, course state, imports, last piece | ✅ | JSON files under Application Support, in the Android format. |
| 关于: version | ✅ | |
| 关于: 检查更新 and APK download | ❌ | Downloads Android APKs from GitHub releases; iOS apps update through the App Store or TestFlight. |

## Liquid Glass

Only system APIs, checked against the iOS 27.2 SDK:

| Where | API |
| --- | --- |
| Navigation bar on every page (piece, speed, start/stop, demo, options, MIDI status, settings) | `NavigationStack` toolbar items, which the system draws as glass; `ToolbarSpacer` groups them |
| Page rail | `GlassEffectContainer` with `.buttonStyle(.glass)` / `.glassProminent` |
| Primary actions (继续练习, 开始/停止, 从头开始, 下一题, Tap) | `.buttonStyle(.glassProminent)` |
| Secondary actions (presets, chips, 回放, .mid, robot-hands buttons) | `.buttonStyle(.glass)` |
| Connection toasts | `.glassEffect(.regular, in: .capsule)` |
| Settings, devices, options, 曲目, 课程包, 目录, 已学到, 练习记录 | native `.sheet` with a `Form` |
| Segmented choices, sliders, steppers, toggles | `Picker(.segmented)`, `Slider`, `Stepper`, `Toggle` |

The score itself stays sharp: no glass is drawn over it.

## Tests

`app/PianoPracticeTests` holds Swift Testing ports of the Android unit tests (MidiParser, Onsets, Interval, StaffLayout,
Accompaniment, PracticeStore, Quiz, Recording, RepeatsAndMeter, Rhythm, Scoring, TempoFollower, WaitFollower,
CourseScores, Entertainer, HandsWeb, MusicXml, ScoreWebParse, Course, PianoSamples). They add:

- **MIDI input:** UMP words fed through `MidiController`'s receive path into `AppState` and the input hub; the loopback guard; screen keys.
- **Samples:** every bundled sample decodes on iOS with its full length.
- **Web pages:** OSMD and the robot-hands page in a real `WKWebView`, held in the app's window as the app holds them.
  WebKit suspends the helper processes of a page whose web view is in no window, IndexedDB included.

UpdateManifestTest is not ported because the update checker is not.

CI (`.github/workflows/ci.yml`) runs the suite on a self-hosted Mac, on a simulator it creates for the job,
so every run is a first boot. It deletes that simulator and its derived data afterwards.
