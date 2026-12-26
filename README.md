# 钢琴练习 for iOS

A native Swift / SwiftUI port of the Android app [nimrc/piano-practice](https://github.com/nimrc/piano-practice), for iPhone and iPad.
It reads a MIDI keyboard through CoreMIDI, or takes the on-screen keys, and covers live note display,
sight-reading, score following with the Beyer and Thompson courses, intervals and a metronome.

- **Ported from:** piano-practice `ef50aa9d945aece8b5c5c43f6432e1b86755d850`
  ("Add the v0.6–v1.0 piano practice roadmap and acceptance criteria", #38). The `web/` folder of that repo is not part of this port.
  The port was made from `f2aa886`, which is no longer on that repository's `main`; the Android app (`app/`) is identical at both commits.
- **Deployment target:** iOS 27.2, the latest the Xcode 27.2 SDK supports. No older iOS is supported, and there are no `#available` checks.
- **Bundle ID:** `com.nimrc.piano` (the Android applicationId). Version 0.5.0 (5), the same as Android.
- **UI:** the system's own Liquid Glass. Nothing of the Android glass (COUI, blur stacks, shaders) is ported. See [Liquid Glass](#liquid-glass).

## Build and run

Requirements: Xcode 27.2 and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).
The generated `app/PianoPractice.xcodeproj` is not checked in.

```sh
cd app
xcodegen
# Every test, unit and UI, on a simulator
xcodebuild test -project PianoPractice.xcodeproj -scheme PianoPractice \
  -destination 'platform=iOS Simulator,name=<an iOS 27.2 simulator>' CODE_SIGNING_ALLOWED=NO
# The unit tests alone
xcodebuild test -project PianoPractice.xcodeproj -scheme PianoPractice \
  -destination 'platform=iOS Simulator,name=<an iOS 27.2 simulator>' CODE_SIGNING_ALLOWED=NO \
  -only-testing:PianoPracticeTests
# The UI tests alone; add /SmokeTests for the short pass
xcodebuild test -project PianoPractice.xcodeproj -scheme PianoPractice \
  -destination 'platform=iOS Simulator,name=<an iOS 27.2 simulator>' CODE_SIGNING_ALLOWED=NO \
  -only-testing:PianoPracticeUITests
```

See [Tests](#tests) for what they cover.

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
| `app/project.yml` | XcodeGen spec: app, unit-test and UI-test targets, iOS 27.2, ZIPFoundation via SwiftPM |
| `app/AppIcon.icon` | the app icon, an Icon Composer file (琴键: four white and two black keys on steel blue); the system draws its dark, tinted and clear looks |
| `app/PianoPractice/Music` | notes, spelling, intervals, chord names, staff geometry |
| `app/PianoPractice/MIDI` | CoreMIDI controller (hot-plug, auto-connect), UMP → bytes → `MidiParser`, input hub, onsets |
| `app/PianoPractice/Audio` | AVAudioEngine source node (sampled piano, synth fallback, metronome on exact frames), player, loopback guard |
| `app/PianoPractice/Practice` | followers (等待/弹性/按速度), scoring, accompaniment, recording + .mid export, quizzes, practice store |
| `app/PianoPractice/Course` | course index, progress, pass criteria, course-pack zips |
| `app/PianoPractice/Score` | MusicXML / .mxl decoding, the OSMD score page and robot-hands page bridges |
| `app/PianoPractice/UI`, `App` | SwiftUI screens and sheets, app state and settings |
| `app/PianoPractice/Feedback` | AirFeedback: the 意见反馈 form (设置 → 关于) and crash reports, with App Attest proof; `AirCrashReports.swift` and `AirDeviceProof.swift` are unchanged copies of AirBuild's |
| `app/PianoPractice/PrivacyInfo.xcprivacy`, `PianoPractice.entitlements` | privacy manifest; the App Attest entitlement |
| `app/Resources` | bundled scores, piano samples, and the OSMD and robot-hands web pages (unchanged from Android) |
| `app/PianoPracticeTests` | Swift Testing ports of the Android unit tests, plus MIDI input and web-page tests |
| `app/PianoPracticeUITests` | XCUITest flows through every page, played on the on-screen keys |

Feedback sends what the person writes and up to four screenshots, with the app version and build, device model,
OS version and locale; a crash report (sent on a later launch) holds the crash's stacks, the same device details
and a random per-install id. Neither carries an account or contact details. Tests never send either.

## iPhone layout

The features are Android's; the layout is not. The iPhone app runs in landscape only and is laid out for it:

- **A rail on the leading edge names the six pages.** The system tab bar would cost height: on an iPhone 18 Pro
  (874 × 402 pt) a tab bar and a navigation bar leave 260 pt for the page, the rail and a navigation bar 324 pt.
  The tab bar also holds only five tabs on every iPhone but the Pro Max. The rail spends width, which landscape has.
- **One system navigation bar per page, laid out the same way everywhere.** Leading: the control that sets the
  page's context (clef, piece and tempo, book, drill, time signature). Trailing: secondary actions, then the page's
  main action, named and prominent (开始 / 停止, 从头开始, 下一题), then 选项, which opens a sheet. Far trailing on
  every page: MIDI status and 设置. The bar shows no page title, because the rail does.
- **The bar adapts to its width.** On an iPhone Pro Max and on iPad, choices sit side by side and secondary actions
  are named. On smaller iPhones the longer choices (clef, drill) become menus and secondary actions become icons,
  so that nothing is pushed into the system's 更多 menu. Where a bar is narrower still (an iPhone Duo's cover
  display, a narrow iPad window), the system moves items into 更多 by `visibilityPriority`: secondary actions go
  first, and the page's main action and its context control stay.
- **Height goes to the music.** The on-screen keys run to the bottom edge, under the home indicator, and the page
  defers the system's bottom-edge gesture. The staff is drawn narrower rather than smaller on a phone.
- **Pages keep their state.** Switching pages keeps the drill's question and score, the place in the 教程 list
  and the practice options.
- **Text follows Dynamic Type** up to xx-Large in the pages (sheets are not limited). Each key of the on-screen
  keyboard is its own VoiceOver element, shaped like the key.

iPad uses the same navigation and bars; its layouts are otherwise unchanged.

## Parity checklist

✅ ported · ⚠️ ported with a difference · ❌ not ported · ➕ iOS only

### Shell

| Feature | | Notes |
| --- | --- | --- |
| Six pages: 实时 识谱 跟弹 教程 音程 节拍器 | ⚠️ | A rail on the leading edge, as on Android, but one glass panel with an icon and a name per page; see [iPhone layout](#iphone-layout). Pages keep their state when you switch. |
| Top bar with page controls, MIDI status, settings | ⚠️ | A native navigation bar, arranged for iPhone; see [iPhone layout](#iphone-layout). |
| MIDI status ●◌✗○, devices sheet | ✅ | The glyph with "MIDI" next to it on a phone, the device's name on iPad. |
| Toasts "已连接 X" / "X 已断开，插回后会自动重连" | ✅ | A glass capsule (`glassEffect`). |
| Landscape only, screen kept on, system bars hidden | ⚠️ | iPhone is landscape only. iPad declares every orientation, as the App Store requires, and iPadOS 26+ resizes the app anyway; the layouts adapt. |
| On-screen keyboard hidden on a phone with MIDI connected | ✅ | |
| Dark (default) and light colour tokens from DESIGN.md | ✅ | Used for content: staff, keys, feedback, cards, score paper. Text on the accent is dark in the dark theme, for contrast. |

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
| OSMD score rendering, cursor, colouring and tags, theme, zoom 80–180 % | ✅ | The bundled `score.html`/`score.js` run unchanged in `WKWebView`, served by a URL scheme handler, with a `window.Android` shim. The page draws a zoom only as large as lets the tallest system (every staff drawn, the teacher part's too when it is shown, fingering and marks included) fit its height, down to 40 %; on a landscape phone 谱面大小 says when it does. On a compact-height screen (a landscape phone) the score's title block (title, composer) is not drawn: the top bar already names the piece, and the first line starts at the top of the page. |
| Modes 等待 / 弹性 / 按速度, count-in, tolerance 宽松/标准/严格, hold check | ✅ | In 等待 the status line also says which measure the cursor is in. |
| Hands 左/双/右, one-hand pieces | ✅ | |
| Loop by switch / slider / tap on measures, 练难点 | ✅ | |
| 琴键提示, 看当前手型, robot hands window (drag, tuck into edge, 指法规划中…) | ✅ | The bundled hands page (module + worker) runs unchanged in `WKWebView`. |
| Teacher part show/hide and volume, other-hand volume | ✅ | 练习选项 has a 老师声部 section (显示, 声音, volume) when the piece has a teacher part. Both toggles default off. |
| Speed control (TempoScale, 慢速 ↔ 原速), ladder auto speed-up | ✅ | |
| Heat map, result figures, 回放, 练习记录 sheet, .mid export | ✅ | Export through `fileExporter`. |
| 下一首 chip, previous / next course piece, last opened piece restored | ✅ | |

### 教程

| Feature | | Notes |
| --- | --- | --- |
| Beyer (200 entries), Thompson 1 (29 entries) and Thompson 2 (91 entries) with all their scores | ✅ | |
| Hero card, ruler, groups, 目录 jump sheet, 已学到 sheet, progress lines, stats | ✅ | The ruler's key counts the pieces in each state. |
| Course packs: zip import (zip-slip checks, 64 MB cap), list, delete | ✅ | ZIPFoundation. |

### 音程 · 节拍器

| Feature | | Notes |
| --- | --- | --- |
| Interval modes 弹出第二个音 / 识别谱上音程 / 听辨音程, directions, harmonic, interval set, prefs | ✅ | |
| Metronome 30–240, presets, ±1/±5, 打拍测速 (tap tempo), 2/4 3/4 4/4 6/8, 1–12 beats, unit, accent, beat lights | ✅ | The time signatures are one segmented picker; ±1/±5 sit on either side of the slider. |
| Rhythm detection 每拍 / 半拍 / 1/4 拍, deviation strip | ✅ | |

### Settings and saved state

| Feature | | Notes |
| --- | --- | --- |
| 外观, 音名, 谱面大小, 降号拼写, 锚点辅助线, 机器手, MIDI 发声, 起始速度, 提速分数, 判定松紧度, 按足拍数, 过关标准, 练琴统计 | ✅ | `UserDefaults`. 按足拍数 uses a new key and defaults on. |
| Practice records, course state, imports, last piece | ✅ | JSON files under Application Support, in the Android format. |
| 关于: version | ✅ | |
| 关于: 意见反馈 | ➕ | Not in the Android app. AirFeedback's form, with up to four screenshots; crashes are reported too. |
| 关于: 检查更新 and APK download | ❌ | Downloads Android APKs from GitHub releases; iOS apps update through the App Store or TestFlight. |

## Liquid Glass

Only system APIs, checked against the iOS 27.2 SDK:

| Where | API |
| --- | --- |
| Navigation bar on every page (piece, speed, start/stop, demo, options, MIDI status, settings) | `NavigationStack` toolbar items, which the system draws as glass; `ToolbarSpacer` groups them |
| Page rail | `.glassEffect(.regular, in: .rect(cornerRadius:))` on the panel |
| Primary actions (继续练习, 开始/停止, 从头开始, 下一题, 打拍测速) | `.buttonStyle(.glassProminent)` |
| Secondary actions (presets, chips, 回放, 导出 MIDI, robot-hands buttons) | `.buttonStyle(.glass)` |
| Connection toasts | `.glassEffect(.regular, in: .capsule)` |
| Settings, devices, options, 曲目, 教程, 目录, 已学到, 练习记录 | native `.sheet` with a `Form` |
| Segmented choices, sliders, steppers, toggles | `Picker(.segmented)`, `Slider`, `Stepper`, `Toggle` |

The score itself stays sharp: no glass is drawn over it.

## Tests

`app/PianoPracticeTests` holds Swift Testing ports of the Android unit tests (MidiParser, Onsets, Interval, StaffLayout,
Accompaniment, PracticeStore, Quiz, Recording, RepeatsAndMeter, Rhythm, Scoring, TempoFollower, WaitFollower,
CourseScores, Entertainer, ChristmasSongs, HandsWeb, MusicXml, ScoreWebParse, Course, PianoSamples). They add:

- **MIDI input:** UMP words fed through `MidiController`'s receive path into `AppState` and the input hub; the loopback guard; screen keys.
- **Samples:** every bundled sample decodes on iOS with its full length.
- **Web pages:** OSMD and the robot-hands page in a real `WKWebView`, held in the app's window as the app holds them.
  WebKit suspends the helper processes of a page whose web view is in no window, IndexedDB included.
  跟弹 keeps a score that finishes loading after the page has gone, and shows it when the page comes back.
  With the teacher part hidden, extract still lists teacher notes and the cursor stays on the student's steps.
  In 等待, a chord that is not struck together, or whose keys are not all still held, counts one timing mistake and the cursor stays until a fresh simultaneous press. A note let go early still counts a mistake and moves on. With 按足拍数 on, a step whose keys landed together and are still down is held for its beats. 弹性 is unchanged.
  The measure counter, loop pill and heat map show the numbers printed on the score: a pickup bar reads 弱起 and is not counted
  (拜厄 第67条 is 弱起, then 1–17, so the printed 3 reads 第 3 / 17 小节); a score without a pickup reads as before.
- **Feedback:** AirFeedback's endpoints are HTTPS and its keys are set; crash reporting stays off while the tests run.

UpdateManifestTest is not ported because the update checker is not.

### UI tests

`app/PianoPracticeUITests` (XCUITest) drives the app as a user does, in landscape, with notes played on the
on-screen keys:

| Test | Flow |
| --- | --- |
| `SmokeTests` | Every page opens from the rail and its bar holds all its items; 实时 reads its empty "--" as 还没弹; VoiceOver can name every control (the system's accessibility audit); the MIDI devices and 设置 sheets open. |
| `FlowTests.testSightReading…` | 识谱: turn on 显示音名, play the hinted key, see the answer counted; change the clef; open the options. |
| `FlowTests.testFollowABuiltInPiece` | 跟弹: pick 欢乐颂 from 曲目, choose 右手, start from the top, hold each hinted key until the cursor is in measure 2. |
| `FlowTests.testScoreLoadsAfterLeavingWhileItLoads` | 跟弹: leave for 教程 while the score is still loading, come back after 5 s, find it loaded (第 1 小节) and its music drawn on the page. |
| `FlowTests.testScoreIsDrawnWhenThePageComesBack` | 跟弹: leave a loaded score for 教程 and come back to its music drawn, not a blank page under the cursor. |
| `FlowTests.testCourseOpensALesson` | 教程: switch the book to 小汤1 and 小汤2 with a tap on each segment, open a 小汤2 lesson, switch back to 拜厄, the lesson list, the 目录 sheet, a lesson opening in 跟弹. |
| `FlowTests.testIntervalRound` | 音程: read the question, play its answer, see it counted, ask for the next one. |
| `FlowTests.testMetronome` | 节拍器: the 打拍测速 button, tempo by step and by preset, time signature, start and stop. |
| `FlowTests.testSettingsSurviveARelaunch` | 设置: switch to do-re-mi names, relaunch, find the setting and the keys' names kept. |
| `FeedbackTests` | 设置 → 意见反馈: the form opens with its message field, 发送 off while it is empty, and 取消 closes it. Nothing is sent. |

"Drawn" is checked on the pixels: the `score_web` element must be loaded (its value 共 N 小节) and more than 1 % of its
screenshot must be far lighter or darker than the paper, which the cursor alone is not.

The tests launch the app in **test mode**, set by launch arguments, so a run does not depend on what ran before
or on the machine:

- `-uitest` keeps settings and practice data in a store of the tests' own (never the real one), draws the
  drills' questions from a fixed seed, plays no sound, and ignores MIDI devices plugged into the machine.
- `-uitest-reset` empties that store first. The relaunch test leaves it out for its second launch.
- `-tab <page>` opens a page directly: `live`, `sight`, `score`, `course`, `interval`, `metronome`.

### CI

`.github/workflows/ci.yml` runs on a self-hosted Mac. It runs every unit and UI test on an iPhone simulator, then
`SmokeTests` on an iPad simulator. It creates both simulators for the job, so every run is a first boot, and
deletes them, the derived data and the test results afterwards, also when a test fails. A failed run keeps its
result bundles, with screenshots, as an artifact for a week.
