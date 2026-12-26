// Bridge between OpenSheetMusicDisplay and the Kotlin side (window.Android).
// Kotlin owns the practice logic; this file only renders, moves the cursor and colors notes.
"use strict";

let osmd = null;
let gnotes = []; // graphical notes per cursor step
let stepMeasures = []; // 0-based measure index per cursor step
let visibleAt = []; // OSMD cursor index shown for each full step
let cur = 0;
let osmdCur = 0;
let teacherVisible = true;
// The title block (title, subtitle, composer, lyricist). The app hides it on a short (compact-height)
// screen, where the top bar already names the piece and the block would only push the music down or
// be half scrolled off when the page follows the cursor.
let titleShown = true;
const tags = new Map(); // "kind:step" -> element
const tagSpecs = new Map(); // "kind:step" -> { step, kind, text }, kept across re-renders
const colorMarks = []; // { step, midis, color } in call order, kept across re-renders
let INK = "#000000";
let CURSOR = { color: "#2f5bd3", alpha: 0.3 };
let down = null;
const MOVE_SLOP = 10;

function midiOf(note) {
  const p = note && note.Pitch;
  if (!p) return null;
  // OSMD octave 1 is MusicXML octave 4; FundamentalNote is in semitones (C = 0 … B = 11).
  return (p.Octave + 4) * 12 + p.FundamentalNote + Math.round(p.AccidentalHalfTones);
}

function report(e) {
  Android.onError(String((e && e.message) || e));
}

async function loadScore() {
  try {
    const xml = Android.pendingXml();
    const container = document.getElementById("osmd");
    if (!osmd) {
      osmd = new opensheetmusicdisplay.OpenSheetMusicDisplay(container, {
        autoResize: false,
        backend: "svg",
        autoBeam: true,
        drawPartNames: false,
        followCursor: false,
        cursorsOptions: [{ type: 0, color: CURSOR.color, alpha: CURSOR.alpha, follow: false }],
        defaultColorMusic: INK,
      });
    }
    clearMarks();
    await osmd.load(xml);
    wantZoom = Number(Android.zoom()) || 1.0;
    titleShown = Android.titleShown ? Android.titleShown() !== "0" : true;
    applyTitle();
    applyTeacherVisibility();
    renderFitted();
    osmd.cursor.show();
    Android.onLoaded(JSON.stringify(extract()));
  } catch (e) {
    report(e);
  }
}

function notePrinted(n) {
  if (!n) return false;
  if (n.PrintObject === false || n.printObject === false) return false;
  try {
    const none = opensheetmusicdisplay.NoteHeadShape && opensheetmusicdisplay.NoteHeadShape.NONE;
    if (n.Notehead && none != null && n.Notehead.Shape === none) return false;
  } catch (e) { /* older OSMD */ }
  return true;
}

function entryPrinted(ve) {
  if (!ve || !ve.Notes) return false;
  for (const n of ve.Notes) if (notePrinted(n)) return true;
  return false;
}

function timestampPrinted(it) {
  const entries = it.CurrentVoiceEntries || [];
  for (const ve of entries) if (entryPrinted(ve)) return true;
  return false;
}

function timestampShown(it) {
  const entries = it.CurrentVoiceEntries || [];
  for (const ve of entries) {
    if (ve.ParentVoice && ve.ParentVoice.Visible && entryPrinted(ve)) return true;
  }
  return false;
}

function graphicalNote(n) {
  try {
    const g = osmd.EngravingRules && osmd.EngravingRules.GNote(n);
    return g || null;
  } catch (e) {
    return null;
  }
}

function extract() {
  // Own iterator: CurrentVoiceEntries keeps the teacher part even when it is hidden.
  const it = osmd.Sheet.MusicPartManager.getIterator();
  it.SkipInvisibleNotes = true;
  const steps = [];
  gnotes = [];
  stepMeasures = [];
  visibleAt = [];
  let end = 0;
  let vis = -1;
  let lastVis = 0;
  for (let guard = 0; !it.EndReached && guard < 50000; guard++) {
    if (!timestampPrinted(it)) {
      it.moveToNext();
      continue;
    }
    const time = it.CurrentEnrolledTimestamp.RealValue;
    const notes = [];
    const gns = [];
    for (const ve of it.CurrentVoiceEntries || []) {
      for (const n of ve.Notes || []) {
        const len = n.Length ? n.Length.RealValue : 0;
        end = Math.max(end, time + len);
        const g = graphicalNote(n);
        if (g) gns.push(g);
        if (n.isRest() || !n.Pitch) continue;
        // Grace notes are shown and played in the demo but never required.
        const grace = !!(n.ParentVoiceEntry && n.ParentVoiceEntry.IsGrace);
        const staff = n.ParentStaffEntry.ParentStaff;
        const instrument = staff.ParentInstrument;
        // The student is the first part; any later part (Beyer's "Teacher" secondo) is accompaniment.
        const part = osmd.Sheet.Instruments.indexOf(instrument);
        const index = instrument.Staves.indexOf(staff);
        const tie = n.NoteTie && n.NoteTie.StartNote !== n;
        const slur = !!(n.NoteSlurs && n.NoteSlurs.length > 0);
        const stac = !!(n.ParentVoiceEntry && n.ParentVoiceEntry.isStaccato && n.ParentVoiceEntry.isStaccato());
        notes.push({ midi: midiOf(n), hand: part >= 1 ? "T" : index >= 1 ? "L" : "R", tie: !!tie, grace, dur: soundingLength(n, len), fing: fingerOf(n), slur, stac });
      }
    }
    const shown = timestampShown(it);
    if (shown) {
      vis += 1;
      lastVis = vis;
    }
    visibleAt.push(shown ? vis : lastVis);
    steps.push({ measure: it.CurrentMeasureIndex, time, notes });
    stepMeasures.push(it.CurrentMeasureIndex);
    gnotes.push(gns);
    it.moveToNext();
  }
  osmd.cursor.reset();
  cur = 0;
  osmdCur = 0;
  const sm = osmd.Sheet.SourceMeasures;
  const ts = sm.length ? sm[0].ActiveTimeSignature : null;
  return {
    title: osmd.Sheet.TitleString || "",
    steps,
    end,
    measures: sm.length,
    // The number each measure prints, by index: the XML number, so a pickup bar is 0.
    nums: sm.map((m) => (m.getPrintedMeasureNumber ? m.getPrintedMeasureNumber() : m.MeasureNumber)),
    beats: ts ? ts.Numerator : 4,
    beatType: ts ? ts.Denominator : 4,
    bpm: osmd.Sheet.DefaultStartTempoInBpm || 0,
    parts: osmd.Sheet.Instruments.length,
    sigs: sm.map((m) => {
      const t = m.ActiveTimeSignature;
      return t ? [t.Numerator, t.Denominator] : [4, 4];
    }),
  };
}

// The printed finger (1-5), 0 when there is none; "3-1" (a substitution) gives the first.
function fingerOf(n) {
  const m = n.Fingering && /[1-5]/.exec(String(n.Fingering.value));
  return m ? Number(m[0]) : 0;
}

// A tie start sounds for the whole tied length.
function soundingLength(n, len) {
  try {
    if (n.NoteTie && n.NoteTie.StartNote === n && n.NoteTie.Duration) return n.NoteTie.Duration.RealValue;
  } catch (e) { /* older OSMD */ }
  return len;
}

function applyTeacherVisibility() {
  const parts = osmd.Sheet.Instruments;
  for (let i = 1; i < parts.length; i++) parts[i].Visible = teacherVisible;
  // Name the parts only when there is more than one, so "Teacher" is labelled.
  osmd.setOptions({ drawPartNames: parts.length > 1 && teacherVisible });
}

const TITLELESS_TOP = 1; // OSMD units above the first system when the title block is hidden
let pageTop = null; // OSMD's own top margin, for when the title block is drawn

function applyTitle() {
  osmd.setOptions({ drawTitle: titleShown, drawSubtitle: titleShown, drawComposer: titleShown, drawLyricist: titleShown });
  // Without the title, OSMD's 5-unit page margin would still leave an empty band above the first line.
  const rules = osmd.EngravingRules;
  if (pageTop === null) pageTop = rules.PageTopMargin;
  rules.PageTopMargin = titleShown ? pageTop : TITLELESS_TOP;
}

function setTitleShown(v) {
  if (titleShown === !!v) return;
  titleShown = !!v;
  if (!osmd || !osmd.Sheet) return;
  applyTitle();
  rerender();
}

function setTeacherVisible(v) {
  teacherVisible = !!v;
  if (!osmd || !osmd.Sheet) return;
  applyTeacherVisibility();
  rerender();
}

function setZoom(z) {
  const v = Number(z);
  if (!Number.isFinite(v) || !osmd) return;
  wantZoom = v;
  if (osmd.Sheet) rerender();
  else osmd.zoom = v;
}

// Fitting the score's height. A landscape phone shows a strip of score not much taller than one
// grand staff: at a large zoom the bass staff, or the fingering over the treble staff, would sit
// outside it, and the student could not see what to play. So the score is drawn only as large as
// lets its tallest system (every staff drawn, the teacher's too when it is shown, with everything
// printed above and below them) fit the page's height, down to FIT_FLOOR; a taller page (an iPad)
// or a single-staff piece keeps more of the zoom asked for, up to all of it.
const FIT_PAD = 4; // CSS px kept clear above and below a system
const FIT_FLOOR = 0.4; // never drawn smaller than this, fitting or not (a shown Beyer teacher part makes four staves)
const UNIT_PX = 10; // CSS px per OSMD unit at zoom 1 (a staff is 4 units tall)
let wantZoom = 1.0; // the zoom the settings ask for
let fitMemo = null; // { w, h, want, zoom }: where the last fit ended, to start the next one there

// The zoom to draw at: `want`, or less when a system `units` tall would not fit `viewport` px with
// `pad` px above and below it; in 0.05 steps, and not below `floor` (nor above `want`).
function fitZoom(want, units, viewport, pad, floor) {
  if (!(want > 0)) return want;
  if (!(units > 0) || !(viewport > 0)) return want;
  const fit = Math.floor(((viewport - 2 * pad) / (units * UNIT_PX)) * 20 + 1e-9) / 20;
  return Math.round(Math.min(want, Math.max(floor, fit)) * 100) / 100;
}

// Top and bottom, in OSMD units from the top of the page, of each system's staves, with the sky
// and bottom lines OSMD keeps for what is printed above and below them (fingering, measure numbers,
// tempo marks, ledger lines, slurs). A hidden teacher part has no staves drawn, so only a shown one
// counts.
function systemSpans() {
  const out = [];
  const gs = osmd && osmd.GraphicSheet;
  if (!gs || !osmd.Sheet) return out;
  for (const page of gs.MusicPages || []) {
    for (const sys of page.MusicSystems || []) {
      let top = Infinity;
      let bottom = -Infinity;
      for (const line of sys.StaffLines || []) {
        try {
          const y = line.PositionAndShape.AbsolutePosition.y;
          const calc = line.SkyBottomLineCalculator;
          const height = line.StaffHeight || 4;
          const sky = calc ? calc.getSkyLineMin() : 0;
          const ground = calc ? calc.getBottomLineMax() : height;
          top = Math.min(top, y + Math.min(0, Number.isFinite(sky) ? sky : 0));
          bottom = Math.max(bottom, y + Math.max(height, Number.isFinite(ground) ? ground : height));
        } catch (e) { /* a staff line OSMD did not lay out */ }
      }
      if (top < bottom) out.push({ top, bottom });
    }
  }
  return out;
}

function tallestSpan() {
  let units = 0;
  for (const s of systemSpans()) units = Math.max(units, s.bottom - s.top);
  return units;
}

function viewportHeight() {
  return window.innerHeight || document.documentElement.clientHeight || 0;
}

// Renders at the largest zoom up to wantZoom whose tallest system fits the page's height. Starts
// where the last fit for this page size ended, so a re-render usually draws once.
function renderFitted() {
  const w = window.innerWidth || 0;
  const h = viewportHeight();
  const want = wantZoom;
  let z = fitMemo && fitMemo.w === w && fitMemo.h === h && fitMemo.want === want ? fitMemo.zoom : want;
  let grown = false;
  for (let i = 0; i < 6; i++) {
    osmd.zoom = z;
    osmd.render();
    const next = fitZoom(want, tallestSpan(), h, FIT_PAD, FIT_FLOOR);
    if (next < z - 0.001) {
      z = next; // too tall: smaller (fewer measures a line may make it taller again, so check)
    } else if (next > z + 0.001 && !grown) {
      grown = true; // room to spare (another piece, a taller page): try once, then only shrink
      z = next;
    } else {
      break;
    }
  }
  fitMemo = { w, h, want, zoom: osmd.zoom };
  if (Android.onZoom) Android.onZoom(osmd.zoom);
}

function rerender() {
  const keep = cur;
  clearTags();
  renderFitted();
  osmd.cursor.show();
  extract();
  repaintMarks();
  gotoStep(keep);
}

// A re-render drops colours and tags; put back what the pass had marked so far.
function repaintMarks() {
  for (const op of colorMarks) paint(op.step, op.midis, op.color);
  for (const spec of tagSpecs.values()) showTag(spec);
}

// The cursor's system, in CSS px from the top of the document.
function cursorSpan(r) {
  const host = document.getElementById("osmd");
  if (!host || !osmd) return null;
  const origin = host.getBoundingClientRect().top + window.scrollY;
  const px = UNIT_PX * osmd.zoom;
  const at = window.scrollY + r.top + Math.min(2, r.height / 2);
  let best = null;
  let bestDist = Infinity;
  for (const s of systemSpans()) {
    const top = origin + s.top * px;
    const bottom = origin + s.bottom * px;
    const d = at < top ? top - at : at > bottom ? at - bottom : 0;
    if (d < bestDist) { bestDist = d; best = { top, bottom }; }
  }
  return best;
}

function ensureCursorVisible() {
  const el = osmd && osmd.cursor && osmd.cursor.cursorElement;
  if (!el) return;
  const r = el.getBoundingClientRect();
  if (r.height === 0 && r.width === 0) return;
  const vh = viewportHeight();
  if (!vh) return;
  let targetY = null;
  if (r.bottom > vh * 0.62 || r.top < 24) targetY = Math.max(0, window.scrollY + r.top - vh * 0.28);
  // Where the cursor's whole system fits, keep all of it in view: what is printed over its top
  // staff as well as its bottom staff.
  const span = cursorSpan(r);
  if (span && span.bottom - span.top <= vh - 2 * FIT_PAD) {
    let y = targetY == null ? window.scrollY : targetY;
    y = Math.min(y, span.top - FIT_PAD);
    targetY = Math.max(0, y, span.bottom + FIT_PAD - vh);
  }
  // Jump rather than glide: while a smooth scroll is still running the page moves under
  // the next finger, so that tap is seen as a drag and dropped by the pointer handlers.
  if (targetY != null && Math.abs(targetY - window.scrollY) > 1) window.scrollTo(0, targetY);
}

function moveOsmdCursor(visIndex) {
  const c = osmd.cursor;
  const target = Math.max(0, visIndex | 0);
  if (target === osmdCur) return;
  if (target === osmdCur + 1) {
    c.next();
  } else {
    c.reset();
    osmdCur = 0;
    for (let k = 0; k < target; k++) c.next();
  }
  osmdCur = target;
}

function gotoStep(i) {
  if (!osmd) return;
  const vis = visibleAt[i] != null ? visibleAt[i] : i;
  moveOsmdCursor(vis);
  cur = i;
  ensureCursorVisible();
}

function isStudent(note) {
  try {
    return osmd.Sheet.Instruments.indexOf(note.ParentStaffEntry.ParentStaff.ParentInstrument) === 0;
  } catch (e) {
    return true;
  }
}

function paint(step, midis, color) {
  for (const g of gnotes[step] || []) {
    // An empty list resets every note; otherwise only the student's part is marked.
    if (!g || !g.sourceNote) continue;
    if (midis.length === 0 || (midis.includes(midiOf(g.sourceNote)) && isStudent(g.sourceNote))) {
      try { g.setColor(color, { applyToNoteheads: true, applyToStem: true, applyToModifiers: true }); } catch (e) { /* rest, hidden, or unsupported */ }
    }
  }
}

function colorNotes(step, midis, color) {
  colorMarks.push({ step, midis: [...midis], color });
  paint(step, midis, color);
}

// Top and bottom of a step's notes (or of one note, when midi is given), relative to the wrapper.
function anchor(step, midi) {
  const wrap = document.getElementById("wrap").getBoundingClientRect();
  function bounds(list) {
    let top = null;
    let bottom = null;
    for (const g of list) {
      if (!g || !g.sourceNote || !isStudent(g.sourceNote)) continue;
      const el = g.getSVGGElement && g.getSVGGElement();
      if (!el) continue;
      const r = el.getBoundingClientRect();
      if (!top || r.top < top.top) top = r;
      if (!bottom || r.bottom > bottom.bottom) bottom = r;
    }
    return top ? { top, bottom } : null;
  }
  let b = null;
  if (midi != null) b = bounds((gnotes[step] || []).filter((g) => g && g.sourceNote && midiOf(g.sourceNote) === midi));
  if (!b) b = bounds(gnotes[step] || []);
  if (!b && step === cur && osmd.cursor.cursorElement) {
    const r = osmd.cursor.cursorElement.getBoundingClientRect();
    return { x: r.left - wrap.left + r.width / 2, top: r.top - wrap.top, bottom: r.bottom - wrap.top };
  }
  if (!b) return null;
  return { x: b.top.left - wrap.left + b.top.width / 2, top: b.top.top - wrap.top, bottom: b.bottom.bottom - wrap.top };
}

// Adds a tag at a step; when midi is given it sits on that note. A repeat at the same
// place replaces the old text (the latest mistake), it does not pile up.
function tag(step, kind, text, midi) {
  const m = midi == null ? null : midi;
  const spec = { step, kind, text, midi: m };
  tagSpecs.set(tagKey(spec), spec);
  showTag(spec);
}

function tagKey(spec) {
  return spec.kind + ":" + spec.step + (spec.midi == null ? "" : ":" + spec.midi);
}

function showTag(spec) {
  const key = tagKey(spec);
  let el = tags.get(key);
  if (!el) {
    const a = anchor(spec.step, spec.midi);
    if (!a) return;
    el = document.createElement("div");
    el.className = "tag " + spec.kind;
    const x = a.x;
    let y = spec.kind === "missed" ? a.bottom + 4 : Math.max(0, a.top - 22);
    // Lift a tag clear of one already sitting at the same note.
    if (spec.kind !== "missed") {
      for (const other of tags.values()) {
        const ox = parseFloat(other.style.left) || 0;
        const oy = parseFloat(other.style.top) || 0;
        if (Math.abs(ox - x) < 36 && Math.abs(oy - y) < 18) y = Math.max(0, oy - 22);
      }
    }
    el.style.left = x + "px";
    el.style.top = y + "px";
    document.getElementById("wrap").appendChild(el);
    tags.set(key, el);
  }
  el.textContent = spec.text;
}

function clearTags() {
  for (const el of tags.values()) el.remove();
  tags.clear();
}

// Removes one tag kind from a step (or from one note when midi is given).
function untag(step, kind, midi) {
  const key = kind + ":" + step + (midi == null ? "" : ":" + midi);
  tagSpecs.delete(key);
  const el = tags.get(key);
  if (el) {
    el.remove();
    tags.delete(key);
  }
}

function clearMarks() {
  clearTags();
  tagSpecs.clear();
  colorMarks.length = 0;
  gnotes.forEach((_, i) => paint(i, [], INK));
}

// Paper, music ink and cursor from the app theme; re-renders a loaded score, which drops marks.
function setTheme(t) {
  const root = document.documentElement.style;
  root.setProperty("--paper", t.paper);
  root.setProperty("--wrong", t.wrong);
  root.setProperty("--missed", t.missed);
  root.setProperty("--tag-bg", t.tagBg);
  const changed = INK !== t.ink || CURSOR.color !== t.cursor;
  INK = t.ink;
  CURSOR = { color: t.cursor, alpha: t.cursorAlpha };
  if (!osmd || !changed) return;
  osmd.setOptions({ defaultColorMusic: INK, cursorsOptions: [{ type: 0, color: CURSOR.color, alpha: CURSOR.alpha, follow: false }] });
  if (osmd.Sheet) rerender();
}

// OSMD measure groups are g.vf-measure#osmd-m<index>-<staff>. Extra graphical
// measures (when OSMD draws them) use osmd-m<index>x-<staff>. Printed numbers
// sit on the SVG root, and a pickup score prints the XML number, so the label
// is looked up on SourceMeasures rather than treated as index + 1.
function measureIndexFromId(id) {
  const hit = /^osmd-m(\d+)x?-/.exec(id || "");
  return hit ? Number(hit[1]) : -1;
}

function measureIndexForPrinted(printed, clientX, clientY) {
  if (!Number.isFinite(printed) || !osmd || !osmd.Sheet) return -1;
  const measures = osmd.Sheet.SourceMeasures || [];
  const hits = [];
  for (let i = 0; i < measures.length; i++) {
    const src = measures[i];
    const n = src.getPrintedMeasureNumber ? src.getPrintedMeasureNumber() : src.MeasureNumber;
    if (n === printed) hits.push(i);
  }
  if (hits.length === 1) return hits[0];
  if (!hits.length) return -1;
  let best = hits[0];
  let bestDist = Infinity;
  for (const i of hits) {
    for (const g of document.querySelectorAll('g.vf-measure[id^="osmd-m' + i + '"]')) {
      if (measureIndexFromId(g.getAttribute("id") || "") !== i) continue;
      const r = g.getBoundingClientRect();
      const dx = clientX < r.left ? r.left - clientX : clientX > r.right ? clientX - r.right : 0;
      const dy = clientY < r.top ? r.top - clientY : clientY > r.bottom ? clientY - r.bottom : 0;
      const d = Math.hypot(dx, dy);
      if (d < bestDist) { bestDist = d; best = i; }
    }
  }
  return best;
}

function measureAtPoint(clientX, clientY) {
  let el = document.elementFromPoint(clientX, clientY);
  while (el && el.tagName) {
    const cls = el.getAttribute && el.getAttribute("class") || "";
    const id = el.getAttribute && el.getAttribute("id") || "";
    if (cls.includes("osmd-measure-number")) {
      const n = parseInt((el.textContent || "").replace(/[^0-9]/g, ""), 10);
      const idx = measureIndexForPrinted(n, clientX, clientY);
      if (idx >= 0) return idx;
    }
    const fromId = measureIndexFromId(id);
    if (fromId >= 0) return fromId;
    el = el.parentElement;
  }
  // Tap in the white space between staves: closest rendered measure box.
  let best = -1;
  let bestDist = Infinity;
  for (const g of document.querySelectorAll('g.vf-measure[id^="osmd-m"]')) {
    const m = measureIndexFromId(g.getAttribute("id") || "");
    if (m < 0) continue;
    const r = g.getBoundingClientRect();
    if (r.width === 0 || r.height === 0) continue;
    if (clientX >= r.left && clientX <= r.right && clientY >= r.top && clientY <= r.bottom) return m;
    const dx = clientX < r.left ? r.left - clientX : clientX > r.right ? clientX - r.right : 0;
    const dy = clientY < r.top ? r.top - clientY : clientY > r.bottom ? clientY - r.bottom : 0;
    const d = Math.hypot(dx, dy);
    if (d < bestDist) { bestDist = d; best = m; }
  }
  if (bestDist <= 60) return best;
  // Last resort: a graphical note (e.g. a ledger line outside the measure box).
  let gnBest = -1;
  let gnDist = Infinity;
  for (let i = 0; i < gnotes.length; i++) {
    const m = stepMeasures[i];
    if (m == null) continue;
    for (const g of gnotes[i] || []) {
      const e = g.getSVGGElement && g.getSVGGElement();
      if (!e) continue;
      const r = e.getBoundingClientRect();
      const dx = clientX < r.left ? r.left - clientX : clientX > r.right ? clientX - r.right : 0;
      const dy = clientY < r.top ? r.top - clientY : clientY > r.bottom ? clientY - r.bottom : 0;
      const d = Math.hypot(dx, dy);
      if (d < gnDist) { gnDist = d; gnBest = m; }
    }
  }
  return gnDist <= 36 ? gnBest : -1;
}

(function attachPointerHandlers() {
  const wrap = document.getElementById("wrap");
  if (!wrap) return;
  wrap.addEventListener("pointerdown", (e) => {
    if (!e.isPrimary || e.button > 0) {
      down = null;
      return;
    }
    down = { id: e.pointerId, x: e.clientX, y: e.clientY, scrollY: window.scrollY, moved: false };
  }, { passive: true });

  wrap.addEventListener("pointermove", (e) => {
    if (!down || e.pointerId !== down.id) return;
    if (Math.hypot(e.clientX - down.x, e.clientY - down.y) > MOVE_SLOP || Math.abs(window.scrollY - down.scrollY) > 4) {
      down.moved = true;
    }
  }, { passive: true });

  wrap.addEventListener("pointerup", (e) => {
    if (!down || e.pointerId !== down.id) return;
    const state = down;
    down = null;
    if (state.moved) return;
    if (Math.abs(window.scrollY - state.scrollY) > 4) return;
    if (Math.hypot(e.clientX - state.x, e.clientY - state.y) > MOVE_SLOP) return;
    const m = measureAtPoint(e.clientX, e.clientY);
    if (m >= 0 && Android.onMeasureTap) Android.onMeasureTap(m);
  }, { passive: true });

  wrap.addEventListener("pointercancel", () => { down = null; }, { passive: true });
  window.addEventListener("scroll", () => {
    if (down && Math.abs(window.scrollY - down.scrollY) > 4) down.moved = true;
  }, { passive: true });
  wrap.addEventListener("contextmenu", (e) => e.preventDefault());
})();

let resizeTimer = null;
window.addEventListener("resize", () => {
  clearTimeout(resizeTimer);
  resizeTimer = setTimeout(() => {
    if (!osmd || !osmd.Sheet) return;
    rerender();
  }, 250);
});

Android.onReady();
