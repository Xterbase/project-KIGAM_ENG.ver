// web/assets/app.js — dashboard behaviour.
// The file layout comes embedded in the page (boot); curves, SAR, dose response and models come from api.php → R (run.R).
// R only returns data; the drawing happens here.
'use strict';

const B = JSON.parse(document.getElementById('boot').textContent);
const I = B.inspect;
const SG = I.single_grain;
const MODE = SG ? 'single_grain' : 'single_aliquot';   // the measurement mode is detected from the file (GRAIN numbers present or not); not switchable on screen

const css = n => getComputedStyle(document.documentElement).getPropertyValue(n).trim();
const C = {
  ink: css('--forest-ink'), pass: css('--pass'), fail: css('--fail'), fit: css('--muted-sage'), data: css('--emerald'),
  natural: css('--indigo-accent'), muted: css('--slate-smoke'), line: css('--lichen'), moss: css('--moss'), font: css('--font'),
};
// The default toolbar is hidden. Controls: drag = box zoom, double-click = reset; the only tools are the expand and save-PNG buttons at the chart box's top right.
const PC = { responsive: true, displaylogo: false, displayModeBar: false, doubleClick: 'reset', showTips: false };
const AX = { gridcolor: C.line, griddash: 'dot', zeroline: false, linecolor: C.ink, linewidth: 0.5 };
// Axis titles: 13px bold, 1px larger than the tick labels (12px), only 4px from the tick labels (chart area first).
// The left margin uses automargin so the y-axis title sits at the chart's left edge (title left + 1px); fixed in plot().
const ax = o => ({ ...AX, ...o, ...(typeof o.title === 'string' ? { title: { text: o.title, standoff: 4, font: { size: 13, weight: 'bold' } } } : {}) });
const BASE = {
  margin: { l: 1, r: 18, t: 40, b: 42 }, font: { family: C.font, size: 12, color: C.ink },
  paper_bgcolor: 'rgba(0,0,0,0)', plot_bgcolor: 'rgba(0,0,0,0)', legend: { orientation: 'h', y: -0.22 },
};
// The title sits on the tool-button row (top left). fitTitle() shrinks it when long.
const title = text => ({ text, font: { size: 14 }, x: 0, xanchor: 'left', y: 1, yref: 'container', yanchor: 'top', pad: { t: 4 } });

const SIGMAB = { single_grain: 0.20, single_aliquot: 0.15 };  // 0.20: literature-backed, 0.15: legacy default (unconfirmed)
const MODE_LABEL = { single_grain: 'Single grain', single_aliquot: 'Single aliquot' };

const fmt = (v, d = 1) => v == null ? '—' : Number(v).toFixed(d);
const arr = v => v == null ? [] : [].concat(v);
const $ = id => document.getElementById(id);
function el(tag, text, cls) { const e = document.createElement(tag); if (text != null) e.textContent = text; if (cls) e.className = cls; return e; }
const parseRange = s => { const m = /^\s*(\d+)\s*:\s*(\d+)\s*$/.exec(s || ''); return m ? [+m[1], +m[2]] : null; };

// ---- R calls. While a request is pending, the chip at the lower left says so.
let pending = 0;
function busy(d) { pending += d; $('chip').textContent = 'R computing'; $('chip').classList.toggle('show', pending > 0); }
async function api(action, args) {
  busy(1);
  try {
    const res = await fetch('api.php', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ id: B.id, action, args }) });
    let j;
    try { j = await res.json(); } catch { throw new Error(`Could not read the server response (HTTP ${res.status})`); }
    if (!j.ok) throw new Error(j.error || 'Unknown error');
    return j;
  } finally { busy(-1); }
}
// Curves and dose responses are identical for identical inputs, so each is fetched once (removed on failure so it can be retried).
const cache = new Map();
function cached(action, args) {
  const k = action + JSON.stringify(args);
  if (!cache.has(k)) cache.set(k, api(action, args).catch(e => { cache.delete(k); throw e; }));
  return cache.get(k);
}
function plotMessage(div, msg) {
  const d = $(div); if (window.Plotly) Plotly.purge(d);   // purge also removes event handlers, so the next plot() attaches them again
  d._events = false; hideAxes(d); d.replaceChildren(el('div', msg, 'empty'));
}

// ---- Charts, shared: every draw goes through plot(). A new draw resets the zoom, so the ranges at that moment are remembered as the 'full range'.
const ICON = {
  save: '<svg viewBox="0 0 24 24"><path d="M12 3v12M7 10l5 5 5-5M4 17v3h16v-3"/></svg>',   // ↓ save PNG
  exp: '<svg viewBox="0 0 24 24"><path d="M15 3h6v6M9 21H3v-6M21 3l-7 7M3 21l7-7"/></svg>',   // ↗↙ expand
  shr: '<svg viewBox="0 0 24 24"><path d="M4 14h6v6M20 10h-6V4M14 10l7-7M3 21l7-7"/></svg>',    // ↙↗ restore size
};
const gdOf = d => typeof d === 'string' ? $(d) : d;
// The legend goes below the x-axis title (46px from the axis). Plotly positions legends as a fraction of the plot height, so it is recomputed per height.
// showlegend: 'big' = legend only in the enlarged view (hidden in the small cell).
function legendLayout(gd) {
  const on = gd._legend === 'big' ? gd.parentElement.classList.contains('big') : gd._legend, b = on ? 96 : BASE.margin.b, h = Math.max(120, (gd.clientHeight || 380) - BASE.margin.t - b);
  return { showlegend: on, 'margin.b': b, 'legend.y': -46 / h, 'legend.yanchor': 'top' };
}
// Small dashboard cells get a square chart area (inside the axes): cell height = area width + top and bottom margins. Enlarged view and other charts keep their CSS height.
function squareH(gd, l = gd._fullLayout.margin.l) {
  const small = gd.parentElement.parentElement.classList.contains('dash') && !gd.parentElement.classList.contains('big');
  gd.style.height = small ? Math.round(gd.clientWidth - l - BASE.margin.r + BASE.margin.t + legendLayout(gd)['margin.b']) + 'px' : '';
}
function plot(div, data, layout) {
  const gd = gdOf(div);
  gd._legend = layout.showlegend ?? true;
  const L = legendLayout(gd);
  Plotly.react(gd, data, { ...layout, showlegend: L.showlegend, margin: { ...BASE.margin, b: L['margin.b'] },
    yaxis: { ...layout.yaxis, automargin: true }, legend: { ...BASE.legend, y: L['legend.y'], yanchor: 'top' } }, PC);
  // Measure and fix the left margin so the y-axis title sits 1px inside the title (the chart's left edge); automargin alone is off by ±1px.
  // Why fixed: tick label width changes on every zoom, which would shift the chart sideways.
  // getBoundingClientRect clips text that runs off-screen at 0, so the left edge is computed from the box before the -90° rotation (getBBox).
  const yt = gd.querySelector('.g-ytitle text'), dx = yt ? +yt.getAttribute('x') + yt.getBBox().y - +yt.getAttribute('y') : 1;
  const l = gd._fullLayout._size.l + 1 - dx;
  squareH(gd, l);
  const p = Plotly.relayout(gd, { 'margin.l': l, 'yaxis.automargin': false, autosize: true });
  gd._home = { x: [...gd._fullLayout.xaxis.range], y: [...gd._fullLayout.yaxis.range] };
  if (!gd._track) addTools(gd);
  if (!gd._events) {
    gd._events = true;
    gd.on('plotly_relayout', () => syncAxes(gd));
    // Double-click on the expanded chart: if it is zoomed, only the zoom is reset (Plotly default); otherwise back to one row of five.
    gd.on('plotly_doubleclick', () => { if (gd.parentElement.classList.contains('big') && !gd._wasZoomed) toggleBig(gd.parentElement); });
    gd.on('plotly_afterplot', () => { fitTitle(gd); syncAxes(gd); });   // re-measure tick and axis-title positions after a resize too
  }
  fitTitle(gd); syncAxes(gd);
  return p;
}
const rangeOf = (gd, a) => [...gd._fullLayout[a + 'axis'].range];
const isZoomed = (gd, a) => { if (gd._fullLayout[a + 'axis'].autorange) return false;   // autorange = not zoomed
  const h = gd._home[a], c = rangeOf(gd, a), e = (h[1] - h[0]) * 1e-3; return c[0] > h[0] + e || c[1] < h[1] - e; };

// Attach the tool buttons (expand on the five dashboard cells, save PNG on every chart) and the zoom guides for both axes to the chart box, once.
function addTools(gd) {
  const box = gd.parentElement, tools = el('div', null, 'ptools');
  const btn = (k, tip, fn) => { const b = el('button', null, k); b.type = 'button'; b.innerHTML = ICON[k]; b.title = tip; b.onclick = fn; tools.append(b); return b; };
  if (box.parentElement.classList.contains('dash')) {
    btn('exp', 'Expand', () => toggleBig(box));
    // Remember whether the chart was zoomed just before a double-click (by the double-click event Plotly has already reset the range). Used by plotly_doubleclick in plot().
    box.addEventListener('mousedown', () => { gd._wasZoomed = !!gd._home && (isZoomed(gd, 'x') || isZoomed(gd, 'y')); }, true);
  }
  btn('save', 'Save as PNG', () => savePng(gd));
  box.append(tools);
  gd._track = {};
  for (const a of ['x', 'y']) {
    const t = el('div', null, 'axtrack ' + a), th = el('div', null, 'axthumb'), tip = el('div', 'Drag to move', 'axtip');
    t.append(th); box.append(t, tip);
    gd._track[a] = { t, th, tip };
    dragThumb(gd, a);
  }
}
// If the title reaches the tool buttons at the top right (narrow cell), shrink its font to fit left of the buttons (min 10px).
function fitTitle(gd) {
  const t = gd.querySelector('.gtitle'), tools = gd.parentElement.querySelector('.ptools');
  if (!t || !tools) return;
  t.style.fontSize = '14px';
  const room = tools.getBoundingClientRect().left - 8 - t.getBoundingClientRect().left, w = t.getBoundingClientRect().width;
  if (w > room) t.style.fontSize = Math.max(10, 14 * room / w) + 'px';
}
function hideAxes(gd) { if (gd._track) Object.values(gd._track).forEach(({ t, tip }) => { t.classList.remove('show'); tip.classList.remove('show'); }); }

// Shows the guide (line + dot) only on a zoomed axis. Dot = the centre of the visible part within the full range.
// Line position = the middle of the gap between the axis title and the tick labels (measured from the drawn text).
function syncAxes(gd) {
  if (!gd._track) return;
  if (!gd._fullLayout || !gd._home || !gd.data) { hideAxes(gd); return; }
  const s = gd._fullLayout._size, ox = gd.offsetLeft, oy = gd.offsetTop, B = gd.parentElement.getBoundingClientRect();
  const rects = q => [...gd.querySelectorAll(q)].map(e => e.getBoundingClientRect()).filter(r => r.width);
  for (const a of ['x', 'y']) {
    // Autorange pads by the marker size in pixels, so it changes when the cell is resized. Before any zoom (autorange) the current range is the full range.
    if (gd._fullLayout[a + 'axis'].autorange) gd._home[a] = rangeOf(gd, a);
    const { t, th, tip } = gd._track[a], z = isZoomed(gd, a), was = t.classList.contains('show');
    t.classList.toggle('show', z);
    if (!z) { tip.classList.remove('show'); continue; }
    const h = gd._home[a], c = rangeOf(gd, a), span = h[1] - h[0];
    const mid = (Math.max(0, (c[0] - h[0]) / span) + Math.min(1, (c[1] - h[0]) / span)) / 2;
    if (a === 'y') {
      const ticks = rects('.ytick text'), ttl = rects('.g-ytitle text')[0];
      const tickL = ticks.length ? Math.min(...ticks.map(r => r.left)) - B.left : ox + s.l - 30;
      const cx = ((ttl ? ttl.right - B.left : tickL - 24) + tickL) / 2;
      Object.assign(t.style, { left: cx - 8 + 'px', top: oy + s.t + 'px', width: '16px', height: s.h + 'px' });
      Object.assign(th.style, { left: '8px', top: (1 - mid) * s.h + 'px' });
      Object.assign(tip.style, { left: cx + 14 + 'px', top: oy + s.t + (1 - mid) * s.h - 11 + 'px' });
    } else {
      const ticks = rects('.xtick text'), ttl = rects('.g-xtitle text')[0];
      const tickB = ticks.length ? Math.max(...ticks.map(r => r.bottom)) - B.top : oy + s.t + s.h + 22;
      const cy = (tickB + (ttl ? ttl.top - B.top : tickB + 24)) / 2;
      Object.assign(t.style, { left: ox + s.l + 'px', top: cy - 8 + 'px', width: s.w + 'px', height: '16px' });
      Object.assign(th.style, { left: mid * s.w + 'px', top: '8px' });
      Object.assign(tip.style, { left: ox + s.l + mid * s.w - 30 + 'px', top: cy - 36 + 'px' });
    }
    if (!was && !gd._tipShown) { gd._tipShown = true; tip.classList.add('show'); setTimeout(() => tip.classList.remove('show'), 2600); }   // only the first time
  }
}

// Dragging the dot shifts that axis's visible range at the same width. Clicking elsewhere on the line moves that spot to the centre.
function dragThumb(gd, a) {
  const { t, th } = gd._track[a];
  const len = () => a === 'y' ? t.clientHeight : t.clientWidth;
  const clampTo = (h, lo, w) => { lo = Math.min(Math.max(lo, h[0]), h[1] - w); return [lo, lo + w]; };
  let start = null, raf = 0;
  th.addEventListener('pointerdown', e => {
    e.preventDefault(); e.stopPropagation(); th.setPointerCapture(e.pointerId); th.classList.add('drag');
    start = { p: a === 'y' ? e.clientY : e.clientX, r: rangeOf(gd, a) };
  });
  th.addEventListener('pointermove', e => {
    if (!start) return;
    const h = gd._home[a], d = ((a === 'y' ? start.p - e.clientY : e.clientX - start.p) / len()) * (h[1] - h[0]);
    const next = clampTo(h, start.r[0] + d, start.r[1] - start.r[0]);
    cancelAnimationFrame(raf); raf = requestAnimationFrame(() => Plotly.relayout(gd, { [a + 'axis.range']: next }));
  });
  const end = () => { start = null; th.classList.remove('drag'); };
  th.addEventListener('pointerup', end); th.addEventListener('pointercancel', end);
  t.addEventListener('pointerdown', e => {
    if (e.target !== t) return;
    const r = t.getBoundingClientRect(), f = a === 'y' ? 1 - (e.clientY - r.top) / r.height : (e.clientX - r.left) / r.width;
    const h = gd._home[a], c = rangeOf(gd, a), w = c[1] - c[0];
    tween(gd, { [a]: clampTo(h, h[0] + f * (h[1] - h[0]) - w / 2, w) });
  });
}

// Changes ranges smoothly (ease-out, 280ms).
function tween(gd, to) {
  const from = {}; for (const a in to) from[a] = rangeOf(gd, a);
  const t0 = performance.now(), ease = k => 1 - (1 - k) ** 3;
  const step = now => {
    const k = ease(Math.min(1, (now - t0) / 280)), u = {};
    for (const a in to) u[a + 'axis.range'] = [0, 1].map(i => from[a][i] + (to[a][i] - from[a][i]) * k);
    Plotly.relayout(gd, u);
    if (k < 1) requestAnimationFrame(step);
  };
  requestAnimationFrame(step);
}

// Save PNG: the current range and size as shown, white background (transparent on screen), 2× resolution. File name = sample file_chart title.
function savePng(gd) {
  if (!gd.data) return;
  const name = (B.file.replace(/\.[^.]+$/, '') + '_' + (gd.layout.title?.text || gd.id)).replace(/<[^>]+>/g, '').replace(/[^\w가-힣.-]+/g, '_');
  Plotly.downloadImage({ data: gd.data, layout: { ...gd.layout, paper_bgcolor: '#fff', plot_bgcolor: '#fff' } },
    { format: 'png', width: gd.clientWidth, height: gd.clientHeight, scale: 2, filename: name });
}

// Expand: the other four in one row of four on top, the chosen chart full width below them. The rearrangement is animated with FLIP.
function toggleBig(box) {
  const dash = box.parentElement, boxes = [...dash.querySelectorAll(':scope > .plotbox')];
  const first = boxes.map(b => b.getBoundingClientRect()), on = !box.classList.contains('big');
  boxes.forEach(b => b.classList.toggle('big', on && b === box));
  dash.classList.toggle('expanded', on);
  boxes.forEach(b => {
    const e = b.querySelector('.ptools .exp'), big = b.classList.contains('big');
    if (e) { e.innerHTML = ICON[big ? 'shr' : 'exp']; e.title = big ? 'Restore size' : 'Expand'; }
    const gd = b.querySelector('.plot');
    if (gd.data) squareH(gd);
    if (gd.data) Plotly.Plots.resize(gd).then(() => Plotly.relayout(gd, legendLayout(gd)));   // place the legend only after drawing at the new height
  });
  if (run) drawRadial(U()[sel]);   // radial arcs are recomputed for the area size
  boxes.forEach((b, i) => {
    const l = b.getBoundingClientRect(), f = first[i], gd = b.querySelector('.plot');
    b.animate([{ transformOrigin: 'top left', transform: `translate(${f.left - l.left}px, ${f.top - l.top}px) scale(${f.width / l.width}, ${f.height / l.height})` },
               { transformOrigin: 'top left', transform: 'none' }], { duration: 480, easing: 'cubic-bezier(.34, 1.2, .64, 1)' });
    gd.animate([{ opacity: .35 }, { opacity: 1 }], { duration: 480, easing: 'ease-out' }).finished.then(() => {
      syncAxes(gd);   // positions measured mid-animation are wrong, so measure again once it ends
      if (on && b === box) box.scrollIntoView({ behavior: 'smooth', block: 'nearest' });   // scroll down a little so the expanded chart below is in view
    });
  });
}
document.addEventListener('keydown', e => { if (e.key === 'Escape') { const b = document.querySelector('.plotbox.big'); if (b) toggleBig(b); } });

// Chart how-to (between the header and the charts)
document.querySelectorAll('.howto').forEach(h => h.innerHTML =
  '<span><b>Drag</b> zoom into that region</span>' +
  '<span>While zoomed, drag the <span class="dotdemo"></span> dot between the axis title and the ticks to move</span>' +
  '<span><b>Double-click</b> reset</span>' +
  (h.nextElementSibling.classList.contains('dash') ? `<span>${ICON.exp} expand (the chosen chart opens large below · double-click or Esc to go back)</span>` : '') +
  `<span>${ICON.save} save as PNG</span>`);

// ---- Things available directly from the file layout
const byDisc = {};
I.grains.forEach(g => (byDisc[g.position] ??= []).push(g.grain));
// The record table is fetched one disc at a time via api.php (records) (a single-grain file has tens of thousands of rows, too many for the page).
// Small samples in the old format carry records in the page, which are used instead.
const discRecs = p => I.records ? Promise.resolve(I.records.filter(r => r.position == p))
  : cached('records', { position: +p }).then(j => arr(j.result));
const recsOf = async (p, g) => (await discRecs(p)).filter(r => r.grain == g);
const firstOsl = async (p, g) => (await recsOf(p, g)).find(r => r.ltype !== 'TL');   // SAR natural signal (first OSL/IRSL measurement)
const NCH = I.n_channels ?? Math.max(...I.records.filter(r => r.ltype !== 'TL').map(r => r.npoints));
const N_RECORDS = I.n_records ?? I.records.length;
const FIELDS = new Set(arr(I.record_fields ?? Object.keys(I.records[0])));

// Last De calculation: { mode, sig, bg, sar, dec, age, meta }. dec[i] = final verdict of unit i (true = Accept).
// Starts from the automatic QC verdict and is changed with the Accept/Reject buttons. Recalculating resets it to the new automatic verdict.
let run = null;
let sel = 0, selToken = 0;

// ---- Tabs: driven by the address #name (back button and shared links work). Sub-items (#file, #sigcurve …) open their tab, then scroll there.
const TABS = ['upload', 'calc', 'model'], OLD = { file: 'upload', dist: 'calc', signal: 'calc', dash: 'calc', sigrun: 'calc' };   // old addresses are still accepted
const tabItems = [...document.querySelectorAll('#tree > li[data-v]')];
let tab = null;
function go(id) {
  const target = id && !TABS.includes(id) && !OLD[id] ? document.getElementById(id) : null;
  const v = TABS.includes(id) ? id : OLD[id] || target?.closest('.view')?.id || 'upload';
  const i = TABS.indexOf(v);
  tabItems.forEach((li, k) => { li.classList.toggle('on', k === i); li.classList.toggle('done', k !== i && (k === 0 || (k === 1 && !!run))); });
  document.querySelectorAll('.view').forEach(s => s.classList.toggle('on', s.id === v));
  document.querySelectorAll('.sub a').forEach(a => a.classList.toggle('cur', a.getAttribute('href') === '#' + id));
  if (v !== tab) {
    tab = v;
    requestAnimationFrame(() => document.querySelectorAll('#' + v + ' .plot').forEach(p => { if (window.Plotly && p.data) Plotly.Plots.resize(p); }));
    if (v === 'calc' && run) select(sel);   // a run started on another tab drew these while hidden (width 0), so redraw at the visible size
  }
  placePill();
  // 'SAR analysis' (#dresult) is hidden until De is calculated, so go to the Calculate De button instead.
  if (target) { if (target.offsetParent) target.scrollIntoView({ behavior: 'smooth', block: 'start' }); else $('runRow').scrollIntoView({ behavior: 'smooth', block: 'center' }); }
}
// Selection box: match the position and width of the selected tab
function placePill() {
  const li = tabItems[TABS.indexOf(tab)] ?? tabItems.find(x => x.classList.contains('on'));
  if (!li) return;
  $('pill').style.transform = `translateX(${li.offsetLeft}px)`;
  $('pill').style.width = li.offsetWidth + 'px';
}
window.addEventListener('hashchange', () => go(location.hash.slice(1)));

// ---- Analysis settings card (pinned): opened and closed by the button or Esc. Small text on the button = run progress or 'changed' (visible on any tab)
function setDock(open) { $('dock').classList.toggle('open', open); $('dockBtn').setAttribute('aria-expanded', open); }
$('dockBtn').onclick = () => setDock(!$('dock').classList.contains('open'));
document.addEventListener('keydown', e => { if (e.key === 'Escape' && $('dock').classList.contains('open')) { setDock(false); $('dockBtn').focus(); } });

// ---- Analysis conditions at the top (always shows the conditions a result came from)
function renderContext() {
  const m = run ? run.meta : B.meta, box = $('context'); box.replaceChildren();
  [['Sample file', B.file], ['Measurement mode', MODE_LABEL[MODE]],
   ['Signal integral', run ? run.sig + ' (channels)' : '—'], ['Background integral', run ? run.bg + ' (channels)' : '—'],
   ['Fit', run ? run.opt.fit_method : '—'], ['De error', run ? DE_ERR_LABEL[run.opt.de_error] : '—'],
   ['sigmab', run ? SIGMAB[run.mode] : '—'], ['Run time', run ? run.secs + ' s' : '—'], ['Unit', 'seconds (s) · no dose rate entered'],
   ['Analysis package', `Luminescence ${m.luminescence_version} · R ${m.r_version}`]]
    .forEach(([k, v]) => { const s = el('span', k + ' '); s.append(el('b', v)); box.append(s); });
}

// ---- 01 File
function renderFile() {
  // 1 row × 7 columns
  const facts = [[B.file, 'File'], [SG ? 'single-grain' : 'single-aliquot', 'Measurement mode'], [NCH, 'Channels (OSL)'],
    [I.n_positions, 'Discs'], [SG ? I.grains.length : '—', 'Grains'], [N_RECORDS, 'Records'], [arr(I.record_types).join(', '), 'Record types']];
  facts.forEach(([v, k]) => { const d = el('div'); d.append(el('span', k), el('b', v)); $('facts').append(d); });
  $('reupBtn').onclick = () => { $('upForm').hidden = false; $('reupBtn').hidden = true; };   // show the drop zone again in its initial state
  if (arr(I.ignored_objects).length) $('facts').append(el('p', `Other objects in the RDA (${arr(I.ignored_objects).join(', ')}) are not used.`, 'note'));

  // Pick the columns to show in the box below and add them to the record table, as in Analyst. Fields missing from the file (older inspect.json) are left out of the list.
  const pick = $('cols'), on = new Set(['position', 'grain']);
  COLS.filter(([k]) => FIELDS.has(k) && (SG || k !== 'grain')).forEach(([k, name]) => {
    const c = el('input'), l = el('label'); c.type = 'checkbox'; c.checked = on.has(k); c.dataset.k = k;
    c.onchange = () => { c.checked ? on.add(k) : on.delete(k); drawRecs(); };
    l.append(c, name); pick.append(l);
  });
  $('colsNone').onclick = () => { on.clear(); pick.querySelectorAll('input').forEach(c => { c.checked = false; }); drawRecs(); };
  // Draw only the chosen disc's records (one single-grain disc = ~1,200 rows). Rec.# is the order within that disc.
  arr(I.positions).forEach(p => $('recPos').append(new Option(p, p)));
  let recToken = 0;
  async function drawRecs() {
    const token = ++recToken, p = $('recPos').value, t = $('discs');
    let recs;
    try { recs = await discRecs(p); } catch (e) { if (token === recToken) $('recNote').textContent = 'Could not load the records: ' + e.message; return; }
    if (token !== recToken) return;
    const cols = [['position', 'Position'], ...COLS.filter(([k]) => on.has(k) && k !== 'position')], h = el('tr');
    h.append(el('th', 'Rec.#')); cols.forEach(([, name]) => h.append(el('th', name))); t.replaceChildren(h);
    recs.forEach((rec, i) => { const r = el('tr'); r.append(el('td', i + 1)); cols.forEach(([k]) => r.append(el('td', rec[k] ?? '—'))); t.append(r); });
    $('recNote').textContent = `${recs.length.toLocaleString()} records on disc ${p} · ${N_RECORDS.toLocaleString()} in total`;
  }
  $('recPos').onchange = drawRecs;
  drawRecs();
}
// Columns that can be added to the table: same names and order as Analyst's Display Information list. Values are the inspect records' BIN fields (read_BIN2R) as is.
// Integral 1–4 are missing because read_BIN2R does not read them. Fields absent in the file's version are dropped from the list in renderFile().
const COLS = [['position', 'Position'], ['grain', 'Grain number'], ['run', 'Run Number'], ['set', 'Set Number'], ['dtype', 'Data Type'],
  ['irr_time', 'Irrad. Time'], ['npoints', 'Num. Points'], ['ltype', 'Lumin. Type'], ['low', 'Low'], ['high', 'High'], ['rate', 'Rate'],
  ['temperature', 'Temperature'], ['xcoord', 'X Coordinate'], ['ycoord', 'Y Coordinate'], ['toldelay', 'Chn. Delay'], ['tolon', 'Chn. On'],
  ['toloff', 'Chn. off'], ['sample', 'Sample'], ['comment', 'Comment'], ['lightsource', 'Light Source'], ['lpower', 'Light Power'],
  ['version', 'Version'], ['length', 'Length'], ['previous', 'Previous'], ['time', 'Time'], ['date', 'Date'], ['sequence', 'Sequence'],
  ['user', 'User'], ['systemid', 'System ID'], ['irr_type', 'Irrad. Type'], ['irr_doserate', 'Irrad. Dose Rate'], ['bl_time', 'Bleach Time'],
  ['bl_unit', 'Bleach Unit'], ['an_temp', 'Anneal Temp'], ['an_time', 'Anneal Time'], ['norm1', 'Normal. 1'], ['norm2', 'Normal. 2'],
  ['norm3', 'Normal. 3'], ['bg', 'Background'], ['shift', 'Shift'], ['curveno', 'Curve No'], ['timetick', 'TimeTick'], ['ontime', 'On time'],
  ['stimperiod', 'Stimulation Period'], ['gate_start', 'Gating start'], ['gate_stop', 'Gating end'], ['ptenabled', 'Photon Timer enabled'],
  ['gate_enabled', 'PMT gating enabled'], ['timesinceirr', 'Time since Irr.'], ['deadtime', 'PMT dead time'],
  ['maxlpower', 'Max. absolute stim. light power'], ['xrf_acqtime', 'XRF acquisition time'], ['xrf_hv', 'XRF X-ray high voltage'],
  ['xrf_curr', 'XRF X-ray current'], ['xrf_deadtimef', 'XRF dead time fraction'], ['dtenabled', 'Dead time correction enabled'],
  ['irr_doserateerr', 'Irrad. Dose Rate error'], ['detector_id', 'Detection unit'], ['lowerfilter_id', 'Filter 1'], ['upperfilter_id', 'Filter 2'],
  ['enoisefactor', 'Excess noise factor'], ['markpos_x1', 'Marker 1 X'], ['markpos_y1', 'Marker 1 Y'], ['markpos_x2', 'Marker 2 X'],
  ['markpos_y2', 'Marker 2 Y'], ['markpos_x3', 'Marker 3 X'], ['markpos_y3', 'Marker 3 Y'], ['rectype', 'Record type'],
  ['extr_start', 'Extraction start'], ['extr_end', 'Extraction end']];

// ---- Shared: draw a curve (signal integral as a moss-green band, background as a grey band)
function drawCurve(div, c, text, sig, bg) {
  const x = c.x, dx = x.length > 1 ? (x[1] - x[0]) / 2 : 0.5, shapes = [], annotations = [];
  // The top of the signal band is where the decay curve peaks, so a label there sits on the curve. Put the signal label just outside the band's right edge (where the curve has dropped).
  const band = (r, color, name, outside) => {
    if (!r || r[0] < 1 || r[1] > x.length || r[0] > r[1]) return;
    const x0 = x[r[0] - 1] - dx, x1 = x[r[1] - 1] + dx, font = { size: 11, color: C.ink };
    shapes.push({ type: 'rect', xref: 'x', yref: 'paper', x0, x1, y0: 0, y1: 1, fillcolor: color, opacity: 0.3, line: { width: 0 },
      ...(outside ? {} : { label: { text: name, textposition: 'top right', font } }) });   // aligned to the band's right end so a band narrower than the text is not clipped at the chart edge
    if (outside) annotations.push({ xref: 'x', yref: 'paper', x: x1, y: 1, xanchor: 'left', yanchor: 'top', xshift: 4, text: name, showarrow: false, font });
  };
  band(sig, C.moss, 'Signal', true); band(bg, C.muted, 'Background');
  const tl = /^TL/.test(c.record_type);
  plot(div, [{ x, y: c.y, customdata: x.map((_, i) => i + 1), mode: 'lines', line: { color: C.ink, width: 1.5 },
    hovertemplate: `Channel %{customdata} · %{x:.2f} ${tl ? '°C' : 's'}<br>%{y} counts<extra></extra>` }],
  { ...BASE, title: title(text), xaxis: ax({ title: tl ? 'Temperature (°C)' : 'Stimulation time (s)' }), yaxis: ax({ title: 'Counts' }), shapes, annotations, showlegend: false }, PC);
}

// ---- 02 Signal: viewing record curves
const selPos = $('selPos'), selGrain = $('selGrain'), selRec = $('selRec');
let sigCurve = null, sigToken = 0;
Object.keys(byDisc).forEach(p => selPos.append(new Option(p, p)));
$('grainLabel').hidden = !SG;
function fillGrains() { selGrain.replaceChildren(); byDisc[selPos.value].forEach(g => selGrain.append(new Option(g, g))); fillRecs(); }
let fillToken = 0;
async function fillRecs() {
  const token = ++fillToken, p = selPos.value, g = selGrain.value;
  let recs;
  try { recs = await recsOf(p, g); } catch (e) { if (token === fillToken) plotMessage('curvePlot', 'Could not load the records: ' + e.message); return; }
  if (token !== fillToken) return;
  selRec.replaceChildren();
  recs.forEach(r => selRec.append(new Option(`#${r.record_index} ${r.ltype} · ${r.dtype} · dose ${r.irr_time} s`, r.record_index)));
  const f = recs.find(r => r.ltype !== 'TL'); if (f) selRec.value = f.record_index;
  showSignal();
}
async function showSignal() {
  const token = ++sigToken, p = +selPos.value, g = +selGrain.value, i = +selRec.value;
  try {
    const rec = (await recsOf(p, g)).find(r => r.record_index === i);
    const c = (await cached('curve', { position: p, record_index: i, ...(SG ? { grain: g } : {}) })).result;
    if (token !== sigToken) return;
    sigCurve = { c, text: `Disc ${p}` + (SG ? ` · Grain ${g}` : '') + ` · #${i} ${rec.ltype}` };
    drawSignal();
    $('curveInfo').textContent = `Measurement temperature ${rec.temperature}°C · regeneration dose ${rec.irr_time} s · ${c.x.length} channels. Hover over the curve to see channel numbers.`;
  } catch (e) { if (token === sigToken) plotMessage('curvePlot', 'Could not load the curve: ' + e.message); }
}
// Show the integrals being typed as coloured bands on the curve right away.
// Integrals are entered as two numbers (start · end). R still receives the "start:end" string.
const rangeVal = id => $(id + '1').value + ':' + $(id + '2').value;
function drawSignal() { if (sigCurve) drawCurve('curvePlot', sigCurve.c, sigCurve.text, parseRange(rangeVal('sig')), parseRange(rangeVal('bg'))); }
// If the integrals change while results are shown, say that the results below use the previous integrals.
function markStale() {
  const rangeStale = !!run && (rangeVal('sig') !== run.sig || rangeVal('bg') !== run.bg);
  const optStale = !!run && JSON.stringify(readOpts()) !== JSON.stringify(run.opt);
  $('staleNote').hidden = !(rangeStale || optStale);
  if (!$('runBtn').disabled) $('dockNote').textContent = rangeStale || optStale ? 'Changed · recalculate' : '';
  if (rangeStale) $('staleNote').textContent = `Integrals changed · results below use the previous integrals (signal ${run.sig}, background ${run.bg}) · press Calculate De again to update`;
  else if (optStale) $('staleNote').textContent = 'SAR settings (fit, criteria, error) changed · results below use the previous settings · press Calculate De again to update';
}

// ---- SAR settings (Analyst's Curve Fitting menu + Parameters · Error Calculations · Acceptance Criteria)
// Passed as is to R (.SAR_OPTION_DEFAULTS in 03_sar.R). A criterion turned off is null (= NA in R, not applied).
const OPT_DEFAULT = { fit_method: 'EXP', fit_weighting: 'luminescence', force_origin: false, include_repeated: true, use_prev_bg: false,
  measurement_error: 0, de_error: 'mc', n_mc: 100, fit_error: true, consider_uncertainties: false,
  recycling_ratio: 10, testdose_error: 10, palaeodose_error: 10, recuperation_rate: 10, recuperation_reference: 'natural',
  exceed_max_regpoint: true, tn_3sigma: false };
// criterion = [on checkbox, value input]
const CRIT = { recycling_ratio: ['onRecycling', 'optRecycling'], testdose_error: ['onTestdose', 'optTestdose'],
  palaeodose_error: ['onPalaeo', 'optPalaeo'], recuperation_rate: ['onRecup', 'optRecup'] };
const FLAGS = { force_origin: 'optOrigin', include_repeated: 'optRepeated', use_prev_bg: 'optPrevBg', fit_error: 'optFitErr',
  consider_uncertainties: 'optUseErr', tn_3sigma: 'optTn3', exceed_max_regpoint: 'optExceed' };
const numOr = (id, d) => { const v = parseFloat($(id).value); return Number.isFinite(v) ? v : d; };
function readOpts() {
  const o = { fit_method: $('optFit').value, fit_weighting: $('optWeight').value, measurement_error: numOr('optMeasErr', 0),
    de_error: document.querySelector('input[name=optDeErr]:checked').value, n_mc: Math.round(numOr('optNmc', 100)),
    recuperation_reference: $('optRecupRef').value };
  Object.entries(FLAGS).forEach(([k, id]) => { o[k] = $(id).checked; });
  Object.entries(CRIT).forEach(([k, [on, id]]) => { o[k] = $(on).checked ? numOr(id, OPT_DEFAULT[k]) : null; });
  return o;
}
function writeOpts(o) {
  $('optFit').value = o.fit_method; $('optWeight').value = o.fit_weighting; $('optMeasErr').value = o.measurement_error; $('optNmc').value = o.n_mc;
  $('optRecupRef').value = o.recuperation_reference;
  document.querySelectorAll('input[name=optDeErr]').forEach(r => { r.checked = r.value === o.de_error; });
  Object.entries(FLAGS).forEach(([k, id]) => { $(id).checked = o[k]; });
  Object.entries(CRIT).forEach(([k, [on, id]]) => { $(on).checked = o[k] != null; if (o[k] != null) $(id).value = o[k]; });
  syncOpts();
}
// Dim the value box of a criterion that is off, the run count when not Monte Carlo, and the fit-error option under Monte Carlo
function syncOpts() {
  Object.values(CRIT).forEach(([on, id]) => { $(id).disabled = !$(on).checked; });
  $('optRecupRef').disabled = !$('onRecup').checked;
  const mc = document.querySelector('input[name=optDeErr]:checked').value === 'mc';
  $('optNmc').disabled = !mc; $('optFitErr').disabled = mc;
}
const DE_ERR_LABEL = { mc: 'Monte Carlo', interpolate: 'Ln/Tn ± error interpolation' };
const RECUP_LABEL = { natural: '% of N', largest: '% of largest R' };
// The settings used for a result, in one line (kept below the result)
function optSummary(o) {
  const crit = [['Recycling', o.recycling_ratio], ['Test dose error', o.testdose_error], ['Palaeodose error', o.palaeodose_error],
    [`Recup. (${RECUP_LABEL[o.recuperation_reference]})`, o.recuperation_rate]]
    .map(([k, v]) => `${k} ${v == null ? 'off' : v + '%'}`);
  return [`Fit ${o.fit_method}` + (o.fit_weighting === 'analyst' ? ' (1/σ²)' : '') + (o.force_origin ? ' (through origin)' : '') + (o.include_repeated ? '' : ' · repeated points excluded') + (o.use_prev_bg ? ' · Prev. BG' : ''),
    `De error ${DE_ERR_LABEL[o.de_error]}` + (o.de_error === 'mc' ? ` ${o.n_mc} runs` : (o.fit_error ? ' + fit error' : '')),
    `Measurement error ${o.measurement_error}%`, ...crit,
    o.consider_uncertainties ? 'Use errors on' : 'Use errors off', o.tn_3sigma ? 'Tn 3σ on' : 'Tn 3σ off',
    o.exceed_max_regpoint ? 'De > largest regen. dose rejected' : 'De > largest regen. dose allowed'].join(' · ');
}
document.querySelectorAll('#sarset input, #sarset select').forEach(e => e.addEventListener('change', () => { syncOpts(); markStale(); }));
$('optReset').onclick = () => { writeOpts(OPT_DEFAULT); markStale(); $('runStatus').textContent = 'SAR settings reset to defaults (integrals unchanged).'; };
syncOpts();
selPos.onchange = fillGrains; selGrain.onchange = fillRecs; selRec.onchange = showSignal;
['sig1', 'sig2', 'bg1', 'bg2'].forEach((id, k, ids) => {
  const inp = $(id); inp.max = NCH; inp.oninput = () => { drawSignal(); markStale(); };
  // Typing ':' (or space) out of habit moves to the end field
  if (k % 2 === 0) inp.onkeydown = e => { if (e.key === ':' || e.key === ' ') { e.preventDefault(); $(ids[k + 1]).focus(); } };
});

// ---- 02 Analysis settings: integrals → SAR (De calculation) → age model
$('modeVal').textContent = MODE_LABEL[MODE] + ' · detected from the file';
$('runHint').textContent = `Channels 1–${NCH}. Enter only the start and end channel numbers (e.g. 6 : 10). Typed values show as coloured bands on the signal curve. `
  + (SG ? 'One De per grain.' : 'One De per disc.');

// Age model: uses only De whose final verdict is Accept. Per-unit automatic and final verdicts are sent too and kept in the result file (age_model.json).
async function ageModel() {
  const units = U(), acc = units.filter((_, i) => run.dec[i]);
  const selection = units.map((u, i) => ({ position: u.position, grain: u.grain ?? null,
    auto: AUTO(u) ? 'accept' : 'reject', final: run.dec[i] ? 'accept' : 'reject' }));
  try {
    return { ok: true, ...(await api('age_model', { de: acc.map(u => u.de), de_error: acc.map(u => u.de_error), sigmab: SIGMAB[run.mode], selection })).result };
  } catch (err) { return { ok: false, error: err.message }; }
}
// Calling on every change would start R many times during rapid clicking, so recalculate once, 0.6 s after the last change.
let ageTimer = 0, ageToken = 0;
function refreshAge() {
  clearTimeout(ageTimer);
  const token = ++ageToken;
  ageTimer = setTimeout(async () => {
    const age = await ageModel();
    if (token !== ageToken) return;
    run.age = age; renderModel(); drawRadial(U()[sel]);
  }, 600);
}

// With an empty or out-of-range field the browser's message would be inside the closed card, so open the card first, then point at the field.
$('runBtn').onclick = e => {
  if ($('runForm').checkValidity()) return;
  e.preventDefault(); setDock(true);
  $('runStatus').textContent = 'Check the values in Analysis settings.';
  setTimeout(() => $('runForm').reportValidity(), 480);
};
$('runForm').onsubmit = async e => {
  e.preventDefault();
  const sig = rangeVal('sig'), bg = rangeVal('bg'), mode = MODE, opt = readOpts();
  const bad = [parseRange(sig), parseRange(bg)].some(r => !r || r[0] < 1 || r[1] > NCH || r[0] > r[1]);
  if (bad) { setDock(true); $('runStatus').textContent = `Integrals must lie within 1–${NCH}, with start not greater than end.`; return; }

  setDock(false);   // progress shows next to Calculate De and on the card button
  $('runBtn').disabled = true;
  clearTimeout(ageTimer); ageToken++;   // drop model calculations still pending from verdict changes on the previous result
  const t0 = Date.now(), prog = { done: 0, total: null };
  const tick = setInterval(() => {
    const secs = Math.round((Date.now() - t0) / 1000);
    $('runStatus').textContent = prog.total ? `Calculating De · ${prog.done.toLocaleString()} / ${prog.total.toLocaleString()} units · ${secs} s`
      : `Calculating De · ${secs} s`;
    $('runProg').value = prog.total ? prog.done / prog.total : 0;
    $('dockNote').textContent = prog.total ? `Calculating ${Math.floor(100 * prog.done / prog.total)}%` : 'Calculating';
  }, 500);
  $('runProg').hidden = false;
  try {
    const s = await runSar({ positions: arr(I.positions), signal_integral: sig, background_integral: bg, mode, options: opt }, prog);
    const dec = s.result.units.map(AUTO);
    run = { mode, sig, bg, opt, sar: s.result, dec, age: null, meta: s.meta };
    run.age = await ageModel();
    // Run time: from the button press until the SAR + age-model responses arrive (includes R start-up on the server; the time the user waited)
    run.secs = ((Date.now() - t0) / 1000).toFixed(1);
    $('runStatus').textContent = `Done · ${s.result.n_success}/${s.result.n_requested} analysed, ${dec.filter(Boolean).length} passed QC · ${run.secs} s`;
    renderRun();
    // If the user moved to another tab meanwhile, stay there.
    if (tab === 'calc') $('dresult').scrollIntoView({ behavior: 'smooth', block: 'start' });
  } catch (err) {
    $('runStatus').textContent = 'De calculation failed: ' + err.message;
  } finally { clearInterval(tick); $('runBtn').disabled = false; $('runProg').hidden = true; markStale(); }
};

// The full SAR runs in the background on the server (api.php sar_start). Every 2 s sar_status gives progress (prog.done/total); when done, the run.R output is returned.
// A failed progress check or two (a network blip) does not stop the server-side calculation, so only three failures in a row stop it.
async function runSar(args, prog) {
  await api('sar_start', args);
  for (let miss = 0; ;) {
    await new Promise(r => setTimeout(r, 2000));
    let j;
    try { j = await api('sar_status', {}); miss = 0; } catch (e) { if (++miss >= 3 || /without a result/.test(e.message)) throw e; continue; }
    if (j.state === 'done') { if (!j.run.ok) throw new Error(j.run.error || 'SAR failed'); return j.run; }
    if (j.state === 'none') throw new Error('Calculation job not found');
    prog.done = j.done ?? 0; prog.total = j.total ?? null;
  }
}

// ---- De distribution: choosing one unit updates the five charts, the map and the table together
const U = () => run.sar.units;
const unitLabel = u => run.mode === 'single_grain' ? `Disc ${u.position} · grain ${u.grain}` : `Disc ${u.position}`;
const DEC = ok => ok ? ['● Accept', 'ok'] : ['✕ Reject', 'no'];
const AUTO = u => u.rc_status === 'OK' && u.de != null;   // automatic verdict: passed QC and has a De

function renderRun() {
  renderContext(); markStale();
  $('distBody').hidden = false;
  go(tab);   // refresh the done marks in the tab list
  const md = $('mapDisc'); md.replaceChildren();
  if (run.mode === 'single_grain') [...new Set(U().map(u => u.position))].forEach(p => md.append(new Option('Disc ' + p, p)));
  md.hidden = run.mode !== 'single_grain';
  const f = arr(run.sar.failed);
  $('failedNote').textContent = f.length ? `${f.length} failed to analyse (not in the table): ` + f.map(x => (run.mode === 'single_grain' ? `disc ${x.position} grain ${x.grain}` : `disc ${x.position}`) + ` — ${x.reason}`).join(' / ') : '';
  $('optNote').textContent = 'SAR settings applied: ' + optSummary(run.opt);
  renderModel();
  const first = run.dec.indexOf(true);
  sel = first >= 0 ? first : 0;
  renderTable();
  select(sel);
}

function select(i) {
  const units = U(); if (!units.length) return;
  sel = Math.max(0, Math.min(units.length - 1, i));
  const u = units[sel], pass = AUTO(u), ok = run.dec[sel], token = ++selToken;
  $('selTitle').textContent = unitLabel(u);
  $('selDetail').replaceChildren(el('span', `De ${fmt(u.de)} ± ${fmt(u.de_error)} s · `), el('span', ...DEC(ok)),
    el('span', (ok === pass ? ' · as automatic verdict' : ` · changed by hand (automatic verdict ${pass ? 'Accept' : 'Reject'})`)
      + ` · Recycling ${fmt(u.recycling_ratio, 3)}` + (u.warning ? ' · has warning' : '')));
  $('prevBtn').disabled = sel === 0;
  $('nextBtn').disabled = sel === units.length - 1;
  $('accBtn').disabled = u.de == null;
  $('accBtn').title = u.de == null ? 'No De calculated, so Accept is unavailable' : 'Accept (A) · moves to the next unit';
  document.querySelectorAll('#units tr.pick').forEach(r => r.classList.toggle('sel', +r.dataset.i === sel));
  renderMap(); renderQC(u); drawHist(u); drawWHist(u); drawRadial(u);
  drawUnitCurve(u, token); drawDR(u, token);
}

async function drawUnitCurve(u, token) {
  const sgMode = run.mode === 'single_grain', g = sgMode ? u.grain : byDisc[u.position][0];
  try {
    const rec = await firstOsl(u.position, g);
    const args = sgMode ? { position: u.position, record_index: rec.record_index, grain: u.grain }
                        : { position: u.position, record_index: rec.record_index, mode: 'single_aliquot' };
    const c = (await cached('curve', args)).result;
    if (token !== selToken) return;
    drawCurve('dCurve', c, 'Natural decay curve' + (!sgMode && SG ? ' · disc sum' : ''), parseRange(run.sig), parseRange(run.bg));
  } catch (e) { if (token === selToken) plotMessage('dCurve', 'Could not load the curve: ' + e.message); }
}

async function drawDR(u, token) {
  const args = { position: u.position, signal_integral: run.sig, background_integral: run.bg, mode: run.mode, options: run.opt,
    ...(run.mode === 'single_grain' ? { grain: u.grain } : {}) };
  let d;
  try { d = (await cached('dose_response', args)).result; } catch (e) {
    if (token === selToken) { plotMessage('dDR', 'Could not load the dose-response curve: ' + e.message); renderSarDetail(null, e.message); }
    return;
  }
  if (token !== selToken) return;
  renderSarDetail(d);
  const P = d.points;
  const regen = P.filter(p => p.name !== 'Natural' && !p.repeated && p.dose > 0), rep = P.filter(p => p.repeated),
        zero = P.filter(p => p.name !== 'Natural' && p.dose === 0), nat = P.find(p => p.name === 'Natural');
  const pts = (a, name, marker) => ({ x: a.map(p => p.dose), y: a.map(p => p.lxtx), mode: 'markers', name, marker: { size: 8, ...marker },
    error_y: { type: 'data', array: a.map(p => p.lxtx_error), color: marker.line?.color || marker.color, thickness: 1 },
    hovertemplate: 'Dose %{x} s<br>Lx/Tx %{y:.3f}<extra>' + name + '</extra>' });
  const traces = [{ x: arr(d.curve_x), y: arr(d.curve_y), mode: 'lines', name: 'Fitted curve', line: { color: C.fit, width: 2 }, hoverinfo: 'skip' },
    pts(regen, 'Regeneration dose', { color: C.data }),
    pts(rep, 'Repeat', { symbol: 'diamond-open', color: C.ink, line: { color: C.ink, width: 1 } }),
    pts(zero, 'Zero dose', { symbol: 'square-open', color: C.muted, line: { color: C.muted, width: 1 } })];
  const shapes = [];
  if (nat && d.de != null) {
    traces.push({ x: [d.de], y: [nat.lxtx], mode: 'markers', name: 'Natural signal → De', marker: { color: C.natural, size: 13, symbol: 'star' },
      error_y: { type: 'data', array: [nat.lxtx_error], color: C.natural }, hovertemplate: `De ${fmt(d.de)} s<extra></extra>` });
    shapes.push({ type: 'line', x0: 0, x1: d.de, y0: nat.lxtx, y1: nat.lxtx, line: { color: C.natural, dash: 'dot', width: 1 } },
                { type: 'line', x0: d.de, x1: d.de, y0: 0, y1: nat.lxtx, line: { color: C.natural, dash: 'dot', width: 1 } });
  }
  plot('dDR', traces, { ...BASE, shapes, title: title('Dose-response curve' + (d.de == null ? ' · no De' : '')),
    xaxis: ax({ title: 'Regeneration dose (s)', rangemode: 'tozero' }), yaxis: ax({ title: 'Lx/Tx', rangemode: 'tozero' }), showlegend: 'big' }, PC);
}

// Analyst screen ③ (Lx/Tx table) and ④ (curve fit result). d = dose_response result (same options and seed, so De matches the table).
// As in Analyst, Signal and Test Signal are signal-integral sums; BG and Test BG are backgrounds scaled to the signal channel count.
const FIT_EQ = {
  LIN: 'y = a + b·x', QDR: 'y = a + b·x + c·x²', EXP: 'y = a·(1 − exp(−(x + c)/b))',
  'EXP+LIN': 'y = a·(1 − exp(−(x + c)/b) + g·x)', 'EXP+EXP': 'y = a1·(1 − exp(−x/b1)) + a2·(1 − exp(−x/b2))' };
const sig3 = v => v == null ? '—' : Math.abs(v) >= 1e4 || (Math.abs(v) < 1e-2 && v !== 0) ? Number(v).toExponential(2) : Number(v).toPrecision(4);
function renderSarDetail(d, err) {
  const t = $('lxtx'), box = $('fitBox'); t.replaceChildren(); box.replaceChildren();
  if (!d) { $('lxtxNote').textContent = ''; box.append(el('p', 'Could not calculate: ' + (err || ''), 'note')); return; }
  const h = el('tr'); ['', 'Dose (s)', 'Signal', 'BG', 'Test Signal', 'Test BG', 'Lx/Tx', 'Lx/Tx Err', 'Fit'].forEach(x => h.append(el('th', x))); t.append(h);
  d.points.forEach(p => {
    const r = el('tr', null, p.used === false && p.name !== 'Natural' ? 'off' : '');
    const name = p.name === 'Natural' ? 'N' : p.name + (p.repeated ? ' (repeat)' : '');
    r.append(el('td', name), el('td', p.name === 'Natural' ? 'Natural' : fmt(p.dose, 0), 'num'), el('td', fmt(p.signal, 0), 'num'), el('td', fmt(p.bg, 1), 'num'),
      el('td', fmt(p.test_signal, 0), 'num'), el('td', fmt(p.test_bg, 1), 'num'), el('td', fmt(p.lxtx, 3), 'num'), el('td', fmt(p.lxtx_error, 3), 'num'),
      el('td', p.name === 'Natural' ? '—' : p.used == null ? '' : p.used ? 'used' : 'excluded'));
    t.append(r);
  });
  $('lxtxNote').textContent = '· Lx/Tx = (Signal − BG) / (Test Signal − Test BG)';

  const o = d.options, F = d.fit_detail;
  box.append(el('p', `Curve fitting: ${d.fit}` + (o.fit_weighting === 'analyst' ? ' · 1/σ² weighted' : ' · Luminescence weighting') + (o.force_origin ? ' · through origin' : ''), 'axis'), el('p', FIT_EQ[d.fit] || d.formula || '', 'eq'));
  const dl = el('dl');
  const row = (k, v) => dl.append(el('dt', k), el('dd', v));
  if (F) {
    F.params.forEach(p => row(p.name, `${sig3(p.estimate)} ± ${sig3(p.std_error)}`));
    row('Average deviation', sig3(F.avg_dev) + ' (Lx/Tx)');
    row('Reduced χ²', fmt(F.reduced_chi2, 2));
  } else row('Coefficients', 'no fit object');
  box.append(dl);
  const res = el('dl');
  const row2 = (k, v) => res.append(el('dt', k), el('dd', v));
  row2('De (s)', d.de == null ? 'not computable' : `${fmt(d.de, 2)} ± ${fmt(d.de_error, 2)}`);
  if (o.de_error === 'interpolate') row2('De range', `${fmt(d.de_error_lower, 2)} – ${fmt(d.de_error_upper, 2)} (Ln/Tn ± error interpolation` + (o.fit_error ? ' + average deviation)' : ')'));
  else row2('Error method', `Monte Carlo ${o.n_mc} runs`);
  row2('Recycling', arr(d.recycling).length ? arr(d.recycling).map(r => `${fmt(r.ratio, 2)} ± ${fmt(r.error, 2)} (${r.label})`).join(', ') : 'no repeated point');
  row2('Recuperation', arr(d.recuperation).length ? arr(d.recuperation).map(r => `${fmt(r.percent, 1)} ± ${fmt(r.error, 1)}% (${r.label})`).join(', ') : 'no zero-dose point');
  box.append(el('p', 'Result', 'axis'), res);
  box.append(el('p', 'Average deviation = √(Σ(predicted − measured)²/n), Duller 2007 eq. 7. May differ from Analyst\'s Average error in fit (formula being checked).', 'note'),
    el('p', 'Reduced χ² = Σ((measured − predicted)/error)²/(n − number of coefficients). Grey rows = points left out of the fit. Coefficient errors are not inflated by residuals (with 1/σ² weighting).', 'note'));
}

function drawHist(u) {
  // Count the bins by hand (Plotly's automatic histogram sometimes left the last value outside the visible range).
  const units = U(), all = units.filter(x => x.de != null).map(x => x.de);
  if (!all.length) { plotMessage('dHist', 'No unit has a computed De'); return; }
  const lo = Math.min(...all), hi = Math.max(...all);
  const NB = 15, size = (hi - lo) / NB || 1, edges = [...Array(NB)].map((_, k) => lo + k * size);
  const count = a => { const c = Array(NB).fill(0); a.forEach(x => c[Math.min(NB - 1, Math.floor((x.de - lo) / size))]++); return c; };
  const ok = units.filter((x, i) => x.de != null && run.dec[i]), no = units.filter((x, i) => x.de != null && !run.dec[i]);
  const noDe = units.length - all.length;
  const bar = (a, name, color) => ({ type: 'bar', name, x: edges.map(e => e + size / 2), y: count(a), width: size,
    marker: { color, line: { color: '#fff', width: 1 } }, customdata: edges.map(e => `${e.toFixed(0)}–${(e + size).toFixed(0)}`),
    hovertemplate: '%{customdata} s: %{y}<extra>' + name + '</extra>' });
  const shapes = u.de == null ? [] : [{ type: 'line', x0: u.de, x1: u.de, y0: 0, y1: 1, yref: 'paper', line: { color: C.ink, width: 1.5, dash: 'dash' } }];
  plot('dHist', [bar(no, `Reject (${no.length})` + (noDe ? ` · ${noDe} without De excluded` : ''), C.fail), bar(ok, `Accept (${ok.length})`, C.pass)],
    { ...BASE, barmode: 'stack', shapes, title: title('Histogram'), xaxis: ax({ title: 'De (s)' }), yaxis: ax({ title: 'Count' }), showlegend: 'big' }, PC);
}

// Weighted histogram (Analyst's Weighted histogram): one unit-area Gaussian per accepted De (width = its De error), summed.
// Precise values show as narrow and tall, uncertain ones as low and wide. Total area = number of accepted De.
function drawWHist(u) {
  const P = U().filter((x, i) => run.dec[i] && x.de != null && x.de_error > 0);
  if (!P.length) { plotMessage('dWHist', 'No accepted De'); return; }
  if (!$('dWHist').data) $('dWHist').replaceChildren();
  const lo = Math.min(...P.map(p => p.de - 3 * p.de_error)), hi = Math.max(...P.map(p => p.de + 3 * p.de_error));
  const x = [...Array(301)].map((_, k) => lo + (hi - lo) * k / 300);
  const y = x.map(v => P.reduce((t, p) => t + Math.exp(-0.5 * ((v - p.de) / p.de_error) ** 2) / (p.de_error * Math.sqrt(2 * Math.PI)), 0));
  const shapes = u.de == null ? [] : [{ type: 'line', x0: u.de, x1: u.de, y0: 0, y1: 1, yref: 'paper', line: { color: C.ink, width: 1.5, dash: 'dash' } }];
  plot('dWHist', [{ x, y, mode: 'lines', fill: 'tozeroy', fillcolor: 'rgba(0,158,115,0.15)', line: { color: C.pass, width: 1.5 },
    name: `Accept (${P.length})`, hovertemplate: '%{x:.0f} s: %{y:.3g}<extra></extra>' }],
    { ...BASE, shapes, title: title('Weighted histogram'), xaxis: ax({ title: 'De (s)' }), yaxis: ax({ title: 'Density (1/s)', rangemode: 'tozero' }), showlegend: 'big' });
}

// Radial plot. Each line from the origin is one De value (slope = log De − log central value).
// The two axes have different units, so the arc must be a circle in screen pixels (R draws it that way too). Draw once, measure the area, then redraw.
function drawRadial(u) {
  const A = run.age, gd = $('dRadial');
  if (!A.ok) { plotMessage('dRadial', 'Cannot draw the radial plot: ' + A.error); return; }
  if (!gd.data) gd.replaceChildren();
  const P = A.distribution.points, z0 = Math.log(A.distribution.central_de), des = P.map(p => p.de);
  const X = Math.max(...P.map(p => p.radial_x)) * 1.3;
  const lo = Math.min(...des), hi = Math.max(...des);
  const raw = (hi - lo) / 4 || lo / 4, mag = 10 ** Math.floor(Math.log10(raw)), step = [1, 2, 2.5, 5, 10].map(m => m * mag).find(m => m >= raw);
  const ticks = []; for (let v = Math.max(step, Math.floor(lo / step) * step); v <= Math.ceil(hi / step) * step + 1e-9; v += step) ticks.push(v);
  const selPt = run.dec[sel] ? P.findIndex(p => Math.abs(p.de - u.de) < 1e-6) : -1;
  const layout = Y => ({ ...BASE, title: title('Radial plot'),
    xaxis: ax({ title: 'Precision (1/relative error)', range: [0, X] }), yaxis: ax({ title: 'Standardized distance', range: [-Y, Y] }), showlegend: 'big' });
  const pts = { x: P.map(p => p.radial_x), y: P.map(p => p.radial_y), mode: 'markers', name: 'Accepted De', marker: { color: C.pass, size: 9 },
    text: P.map(p => `De ${fmt(p.de)} ± ${fmt(p.de_error)} s`), hovertemplate: '%{text}<extra></extra>' };
  let Y = Math.max(3, ...P.map(p => Math.abs(p.radial_y))) * 1.15;
  plot(gd, [pts], layout(Y));
  const W = gd._fullLayout._size.w, H = gd._fullLayout._size.h, r = W * 0.78;
  const arcPt = (s, rad, Yv) => { const m = s * (H / (2 * Yv)) / (W / X), px = rad / Math.sqrt(1 + m * m); return [px * X / W, m * px * 2 * Yv / H]; };
  const sOf = v => Math.log(v) - z0, sMax = Math.max(...ticks.map(v => Math.abs(sOf(v))));
  for (let i = 0; i < 40 && Math.abs(arcPt(sMax, r * 1.1, Y)[1]) > Y * 0.95; i++) Y *= 1.1;
  const sLo = sOf(ticks[0]), sHi = sOf(ticks[ticks.length - 1]);
  const arc = [...Array(81)].map((_, i) => arcPt(sLo + (sHi - sLo) * i / 80, r, Y));
  const seg = f => ({ x: ticks.flatMap(v => [...f(v).map(q => q[0]), null]), y: ticks.flatMap(v => [...f(v).map(q => q[1]), null]) });
  const grey = { color: C.muted, width: 1 }, end0 = arcPt(0, r, Y)[0];
  const traces = [
    { x: [0, end0, end0, 0], y: [2, 2, -2, -2], mode: 'lines', fill: 'toself', fillcolor: 'rgba(108,122,121,0.15)', line: { width: 0 }, hoverinfo: 'skip', name: '±2' },
    { ...seg(v => [[0, 0], arcPt(sOf(v), r, Y)]), mode: 'lines', line: { color: C.line, width: 1 }, hoverinfo: 'skip', showlegend: false },
    { x: [0, end0], y: [0, 0], mode: 'lines', line: { color: C.fit, dash: 'dash' }, name: `Central value ${fmt(A.distribution.central_de)} s`, hoverinfo: 'skip' },
    { x: arc.map(a => a[0]), y: arc.map(a => a[1]), mode: 'lines', line: grey, hoverinfo: 'skip', showlegend: false },
    { ...seg(v => [arcPt(sOf(v), r, Y), arcPt(sOf(v), r * 1.025, Y)]), mode: 'lines', line: grey, hoverinfo: 'skip', showlegend: false },
    { x: ticks.map(v => arcPt(sOf(v), r * 1.045, Y)[0]), y: ticks.map(v => arcPt(sOf(v), r * 1.045, Y)[1]), mode: 'text', text: ticks.map(String),
      textposition: 'middle right', textfont: { size: 11, color: C.muted }, hoverinfo: 'skip', showlegend: false },
    pts];
  if (selPt >= 0) traces.push({ x: [P[selPt].radial_x], y: [P[selPt].radial_y], mode: 'markers', name: 'Selected', hoverinfo: 'skip',
    marker: { size: 18, color: 'rgba(0,0,0,0)', line: { color: C.ink, width: 1.5 } } });
  plot(gd, traces, layout(Y));
}

// Disc map. A: the 10×10 holes of the selected disc (numbering assumed row by row from the top left). B: all discs.
function renderMap() {
  const units = U(), u = units[sel], map = $('map'); map.replaceChildren();
  const cell = (label, k) => {
    const c = el('div', label, 'cell');
    if (k >= 0) {
      const x = units[k];
      c.classList.add(run.dec[k] ? 'pass' : 'fail');
      c.title = `${unitLabel(x)} · De ${fmt(x.de)} s`; c.onclick = () => select(k);
      if (k === sel) c.classList.add('cur');
    }
    map.append(c);
  };
  if (run.mode === 'single_grain') {
    map.className = 'map';
    $('mapDisc').value = u.position;
    $('mapTitle').textContent = 'Disc map';
    $('mapNote').textContent = 'Holes are numbered row by row from the top left (to be confirmed against the real disc layout).';
    for (let g = 1; g <= 100; g++) cell(g, units.findIndex(x => x.position === u.position && x.grain === g));
  } else {
    map.className = 'map discs';
    $('mapTitle').textContent = 'All discs';
    $('mapNote').textContent = 'In mode B one disc is one analysis unit.';
    units.forEach((x, k) => cell(x.position, k));
  }
}
$('mapDisc').onchange = e => { const k = U().findIndex(x => x.position == e.target.value); if (k >= 0) select(k); };

// Per-criterion QC values of the selected unit (why it passed or failed)
function renderQC(u) {
  const t = $('qc'); t.replaceChildren();
  const h = el('tr'); ['Criterion', 'Value', 'Threshold', 'Verdict'].forEach(x => h.append(el('th', x))); t.append(h);
  arr(run.sar.qc).filter(q => q.position === u.position && (run.mode !== 'single_grain' || q.grain === u.grain)).forEach(q => {
    const r = el('tr'), ok = q.status === 'OK';
    r.append(el('td', q.criteria), el('td', fmt(q.value, 3), 'num'), el('td', q.threshold == null ? '—' : q.threshold, 'num'), el('td', ok ? '● Pass' : '✕ Fail', ok ? 'ok' : 'no'));
    t.append(r);
  });
}

function renderTable() {
  const t = $('units'), only = $('onlyPass').checked; t.replaceChildren();
  const sgMode = run.mode === 'single_grain';
  const h = el('tr'); [...(sgMode ? ['Disc', 'Grain'] : ['Disc']), 'De (s)', 'Automatic', 'Final', 'Recycling', 'Fit', 'Warning'].forEach(x => h.append(el('th', x))); t.append(h);
  let n = 0;
  U().forEach((u, i) => {
    const ok = run.dec[i]; if (only && !ok) return; n++;
    const r = el('tr', null, 'pick'); r.dataset.i = i;
    (sgMode ? [u.position, u.grain] : [u.position]).forEach(x => r.append(el('td', x, 'num')));
    const w = el('td', u.warning ? 'yes' : ''); if (u.warning) w.title = u.warning;
    const [txt, cls] = DEC(ok);
    r.append(el('td', `${fmt(u.de)} ± ${fmt(u.de_error)}`, 'num'), el('td', AUTO(u) ? 'Accept' : 'Reject'),
             el('td', txt + (ok === AUTO(u) ? '' : ' (manual)'), cls),
             el('td', fmt(u.recycling_ratio, 3), 'num'), el('td', u.fit ?? ''), w);
    if (i === sel) r.classList.add('sel');
    r.onclick = () => select(i); t.append(r);
  });
  $('tableCount').textContent = `${n} shown / ${U().length} total`;
}
// As in Analyst, a verdict moves to the next unit. A unit without De cannot be accepted (no value to feed the model).
function decide(ok) {
  if (ok && U()[sel].de == null) return;
  const b = $(ok ? 'accBtn' : 'rejBtn');   // a brief black border on the pressed button, also when pressed with the keyboard (A/R)
  b.classList.remove('hit'); void b.offsetWidth; b.classList.add('hit');
  if (run.dec[sel] !== ok) { run.dec[sel] = ok; renderTable(); refreshAge(); }
  select(sel + 1);
}
$('accBtn').onclick = () => decide(true);
$('rejBtn').onclick = () => decide(false);
$('onlyPass').onchange = renderTable;
$('prevBtn').onclick = () => select(sel - 1);
$('nextBtn').onclick = () => select(sel + 1);
document.addEventListener('keydown', e => {
  if (!run || tab !== 'calc' || $('dock').classList.contains('open') || e.metaKey || e.ctrlKey || e.altKey || /INPUT|SELECT/.test(document.activeElement.tagName)) return;
  if (e.key === 'ArrowLeft') select(sel - 1); else if (e.key === 'ArrowRight') select(sel + 1);
  else if (e.key === 'a' || e.key === 'A') decide(true); else if (e.key === 'r' || e.key === 'R') decide(false);
});

// ---- 03 Model
function renderModel() {
  const A = run.age, box = $('modelBox'); box.replaceChildren();
  if (!A.ok) { box.append(el('p', 'Cannot compute: ' + A.error)); return; }
  const R = A.result, rec = A.recommendation;
  box.append(el('p', MODE_LABEL[run.mode] + ' · ' + (A.model_source === 'rule' ? 'rule recommendation' : 'user choice'), 'axis'),
             el('div', `Recommended model: ${rec.model}`, 'big'));
  const ul = el('ul'); arr(rec.reasons).forEach(x => ul.append(el('li', x))); box.append(ul);
  if (R.model === 'FMM') {
    const tt = el('table'), h = el('tr'); ['Component', 'Dose (s)', 'Proportion'].forEach(x => h.append(el('th', x))); tt.append(h);
    arr(R.components).forEach((c, k) => { const r = el('tr'); [k + 1, `${fmt(c.dose)} ± ${fmt(c.dose_error)}`, `${fmt(100 * c.proportion, 0)}%`].forEach(x => r.append(el('td', x, 'num'))); tt.append(r); });
    box.append(el('p', 'FMM does not choose which component dates the event (researcher judgment).'), tt);
  } else {
    box.append(el('p', `Representative dose: ${fmt(R.dose)} ± ${fmt(R.dose_error)} s`, 'big'));
  }
  const changed = U().filter((u, i) => run.dec[i] !== AUTO(u)).length;
  box.append(el('p', `De used: ${R.n} (Accept) · changed by hand: ${changed} · overdispersion ${fmt(A.distribution.od_rel)}% · sigmab ${R.sigmab == null ? 'not used' : R.sigmab}. Minimum-count threshold awaits the researchers.`, 'note'),
             el('p', `${R.package} ${R.package_version} · R ${run.meta.r_version}`, 'note'));
}

// ---- Start
if (!window.Plotly) document.querySelectorAll('.plot').forEach(p => p.replaceChildren(el('div', 'Could not load the chart library. Tables and text are still shown.', 'empty')));
renderContext();
renderFile();
fillGrains();
go(location.hash.slice(1));
document.fonts.ready.then(() => go(location.hash.slice(1)));   // the font swap changes tab and button widths, so realign
let rt; window.addEventListener('resize', () => { clearTimeout(rt); rt = setTimeout(() => {
  document.querySelectorAll('.plot').forEach(gd => { if (gd.data) { squareH(gd); Plotly.relayout(gd, { ...legendLayout(gd), autosize: true }); } });   // when the width changes, recompute the square height and the legend position
  if (run && tab === 'calc') drawRadial(U()[sel]);
  placePill();   // crossing the narrow-screen breakpoint changes the tab padding
}, 150); });
