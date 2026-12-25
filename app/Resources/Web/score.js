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
        drawTitle: true,
        drawComposer: true,
        drawPartNames: false,
        followCursor: false,
        cursorsOptions: [{ type: 0, color: CURSOR.color, alpha: CURSOR.alpha, follow: false }],
        defaultColorMusic: INK,
      });
    }
    clearMarks();
    await osmd.load(xml);
    osmd.zoom = Number(Android.zoom()) || 1.0;
    applyTeacherVisibility();
    osmd.render();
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

function setTeacherVisible(v) {
  teacherVisible = !!v;
  if (!osmd || !osmd.Sheet) return;
  applyTeacherVisibility();
  rerender();
}

function setZoom(z) {
  const v = Number(z);
  if (!Number.isFinite(v) || !osmd) return;
  osmd.zoom = v;
  if (osmd.Sheet) rerender();
}

function rerender() {
  const keep = cur;
  clearTags();
  osmd.render();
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

function ensureCursorVisible() {
  const el = osmd && osmd.cursor && osmd.cursor.cursorElement;
  if (!el) return;
  const r = el.getBoundingClientRect();
  if (r.height === 0 && r.width === 0) return;
  const vh = window.innerHeight || document.documentElement.clientHeight;
  if (!vh) return;
  if (r.bottom > vh * 0.62 || r.top < 24) {
    const targetY = Math.max(0, window.scrollY + r.top - vh * 0.28);
    // Jump rather than glide: while a smooth scroll is still running the page moves under
    // the next finger, so that tap is seen as a drag and dropped by the pointer handlers.
    window.scrollTo(0, targetY);
  }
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

// Top and bottom of a step's notes, relative to the wrapper.
function anchor(step) {
  const wrap = document.getElementById("wrap").getBoundingClientRect();
  let top = null;
  let bottom = null;
  for (const g of gnotes[step] || []) {
    if (!g || !g.sourceNote || !isStudent(g.sourceNote)) continue;
    const el = g.getSVGGElement && g.getSVGGElement();
    if (!el) continue;
    const r = el.getBoundingClientRect();
    if (!top || r.top < top.top) top = r;
    if (!bottom || r.bottom > bottom.bottom) bottom = r;
  }
  if (!top && step === cur && osmd.cursor.cursorElement) top = bottom = osmd.cursor.cursorElement.getBoundingClientRect();
  if (!top) return null;
  return { x: top.left - wrap.left + top.width / 2, top: top.top - wrap.top, bottom: bottom.bottom - wrap.top };
}

// Adds text above a step; repeated calls for the same step and kind append.
function tag(step, kind, text) {
  const key = kind + ":" + step;
  let spec = tagSpecs.get(key);
  if (!spec) {
    spec = { step, kind, text };
    tagSpecs.set(key, spec);
  } else if (!spec.text.split(" ").includes(text)) {
    spec.text += " " + text;
  }
  showTag(spec);
}

function showTag(spec) {
  const key = spec.kind + ":" + spec.step;
  let el = tags.get(key);
  if (!el) {
    const a = anchor(spec.step);
    if (!a) return;
    el = document.createElement("div");
    el.className = "tag " + spec.kind;
    el.style.left = a.x + "px";
    // Wrong keys above the notes, missed ones below, so they do not overlap.
    el.style.top = (spec.kind === "missed" ? a.bottom + 4 : Math.max(0, a.top - 22)) + "px";
    document.getElementById("wrap").appendChild(el);
    tags.set(key, el);
  }
  el.textContent = spec.text;
}

function clearTags() {
  for (const el of tags.values()) el.remove();
  tags.clear();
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
