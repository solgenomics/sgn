/**
 * Tools for polyploids: the pictures of a run (js/source/entries/polyploid_tools.js).
 *
 * - progressModel() / progressHtml(): the steps of a running analysis, from the
 *   events of the run (<run>.progress.jsonl) or, without them, from its log
 * - timeBarHtml(): where the time of a finished run went
 * - scanSvg(), mapSvg(), homologSvg(): the QTL scan, the linkage map with the
 *   QTL, and the phased parental homologs around one QTL with their effects
 *
 * Every function returns a string and reads no page state.
 *
 * @author Chris Simoes <ccs263@cornell.edu>
 */

const NS = 'http://www.w3.org/2000/svg';
const INK = '#111827', MUTED = '#6b7280', GRID = '#e5e7eb';
const LINE = '#2b7a4b', QTL = '#f47230';
// diverging pair of the allele effects: a homolog raises or lowers the trait
const RAISE = [35, 112, 205], LOWER = [214, 60, 60], ZERO = [214, 218, 224];

function esc(s) {
    return String(s === undefined || s === null ? '' : s).replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
}
function list(x) { return x === null || x === undefined ? [] : Array.isArray(x) ? x : [x]; }
function isNum(x) { return typeof x === 'number' && isFinite(x); }
export function bare(t) { return String(t || '').replace(/\|.*$/, ''); }
function n1(x, d) { return isNum(x) ? x.toFixed(d === undefined ? 1 : d) : ''; }

/** 75 -> '1 min 15 s' */
export function duration(s) {
    if (!isNum(s) || s < 0) return '';
    if (s < 60) return (s < 10 && s % 1 ? s.toFixed(1) : Math.round(s)) + ' s';
    s = Math.round(s);
    const h = Math.floor(s / 3600), m = Math.floor((s % 3600) / 60);
    return h ? h + ' h ' + m + ' min' : m + ' min' + (s % 60 ? ' ' + (s % 60) + ' s' : '');
}
export function clock(s) {
    s = Math.max(0, Math.round(s || 0));
    const p = x => String(x).padStart(2, '0');
    return (s >= 3600 ? Math.floor(s / 3600) + ':' : '') + p(Math.floor((s % 3600) / 60)) + ':' + p(s % 60);
}

// ---------------------------------------------------------------------------
// steps of a linkage and QTL run
// ---------------------------------------------------------------------------

// the first pattern that fits the label of a stage gives its step
const PHASES = [
    { id: 'read', label: 'Genotypes', re: /^(Reading the (read counts|genotypes|stored)|Genotypes:|Read counts|Calling dosages|Checking the progeny)/ },
    { id: 'prep', label: 'Filter markers', re: /^(Building the MAPpoly|Filtering|Placing the markers|Grouping markers)/ },
    { id: 'map', label: 'Phase & map', re: /^Mapping / },
    { id: 'prob', label: 'Haplotype probabilities', re: /^Computing genotype probabilities/ },
    { id: 'pheno', label: 'Phenotypes', re: /^(Reading the phenotypes|Broad-sense|QTLpoly: preparing)/ },
    { id: 'qtl', label: 'QTL search', re: /^(QTLpoly: (\d+ permutations|null|forward|QTL opt|profiling|random)|QTL interval)/ },
    { id: 'sum', label: 'Effects & regions', re: /^(QTLpoly: (fitting|allele)|Summarising|QTL regions)/ }
];

export function phaseOf(label) {
    const p = PHASES.find(x => x.re.test(String(label || '')));
    return p ? p.id : null;
}

function phasesFor(plan) {
    const pl = plan || {};
    return PHASES.filter(p => !(pl.stored_map && ['prep', 'map', 'prob'].includes(p.id)) && !(pl.engine === 'none' && ['pheno', 'qtl', 'sum'].includes(p.id)));
}

/** QTL reported by QTLpoly while it searches: [{trait, lg (index), cM, no}] */
export function searchFound(lines) {
    let trait = '', out = [], note = '';
    list(lines).forEach(l => {
        const t = l.match(/for trait \d+ [\u2018'"`]?(.*?)[\u2019'"`]?\s*(;.*)?$/);
        if (t) {
            // the step-by-step search reports each trait again at every stage
            if (/^(REMIM|Forward)/.test(l) && t[1] !== trait) out = out.filter(q => q.trait !== t[1]);
            trait = t[1]; note = '';
            return;
        }
        const q = l.match(/QTL was found on LG (\d+) at ([\d.]+) cM \(position number (\d+)\)/);
        if (q) { out.push({ trait: trait, lg: Number(q[1]), cM: Number(q[2]), no: Number(q[3]) }); note = 'Looking for more QTL'; return; }
        if (/Excluding non-significant/.test(l)) {
            const gone = (l.match(/\d+/g) || []).map(Number);
            out = out.filter(x => x.trait !== trait || !gone.includes(x.no));
            note = 'Dropping QTL that do not hold in the joint model';
        } else if (/Refining/.test(l)) note = 'Refining the positions';
        else if (/Profiling/.test(l)) note = 'Profiling: support intervals';
        else if (/No (more )?QTL/.test(l)) note = 'Forward search finished';
    });
    return { found: out, trait: trait, note: note };
}

/** what a run is doing, from /ajax/polyploid/status */
export function progressModel(s) {
    const events = list(s.events), labels = list(s.labels);
    const phases = phasesFor(s.plan).map(p => ({ id: p.id, label: p.label, state: 'pending', seconds: null, start: null }));
    const byId = {};
    phases.forEach(p => { byId[p.id] = p; });
    const running = s.state === 'queued' || s.state === 'running';
    const now = running ? s.now : (s.ended || s.now);
    let cur = -1, stage = '';
    const reach = (label, t) => {
        const id = phaseOf(label);
        if (!id || !byId[id]) return;
        const i = phases.indexOf(byId[id]);
        stage = label;
        if (i > cur) {
            if (cur >= 0 && t && phases[cur].start) phases[cur].seconds = t - phases[cur].start;
            cur = i;
            phases[i].start = t || null;
        }
    };
    if (labels.length && phases[0]) { reach(labels[0], s.started); }
    const starts = events.filter(e => e.event === 'start');
    if (starts.length) starts.forEach(e => reach(e.label, e.t));
    else labels.forEach(l => reach(l));
    if (cur >= 0 && phases[cur].start && now) phases[cur].seconds = Math.max(0, now - phases[cur].start);
    phases.forEach((p, i) => {
        p.state = s.state === 'finished' ? 'done' : i < cur ? 'done' : i === cur ? (s.state === 'failed' || s.state === 'stopped' ? 'failed' : 'active') : 'pending';
    });

    // linkage groups: planned by the run, or as they appear in the log
    const plan = events.find(e => e.event === 'groups');
    const ended = {};
    events.filter(e => e.event === 'end').forEach(e => { ended[e.stage] = e; });
    const seen = labels.map(l => l.match(/^Mapping (.+) \((\d+) markers\)/)).filter(x => x).map(x => ({ name: x[1], markers: Number(x[2]) }));
    const groups = plan ? list(plan.names).map((n, i) => ({ name: String(n), markers: list(plan.markers)[i] })) : seen;
    const mapped = cur > phases.findIndex(p => p.id === 'map');
    groups.forEach(g => {
        const e = ended['map_' + g.name];
        const i = seen.findIndex(x => x.name === g.name);
        g.seconds = e ? e.seconds : null;
        g.state = e ? (e.ok ? 'done' : 'failed') : i < 0 ? 'pending' : (i < seen.length - 1 || mapped) ? 'done' : s.state === 'failed' || s.state === 'stopped' ? 'failed' : 'active';
    });

    // time left: only while mapping, from the speed of the groups already mapped
    let left = null;
    if (running && cur >= 0 && phases[cur].id === 'map' && plan) {
        const done = groups.filter(g => isNum(g.seconds) && g.markers);
        const todo = groups.filter(g => g.state !== 'done' && g.state !== 'failed');
        if (done.length >= 2) {
            const rate = done.reduce((a, g) => a + g.seconds, 0) / done.reduce((a, g) => a + g.markers, 0);
            const act = starts.length ? now - starts[starts.length - 1].t : 0;
            left = Math.max(0, rate * todo.reduce((a, g) => a + g.markers, 0) - act);
        }
    }
    const mev = events.find(e => e.event === 'maps');
    const search = searchFound(s.search);
    return {
        state: s.state, running: running, phases: phases, current: cur, stage: stage, groups: groups, left: left,
        elapsed: s.started && now ? Math.max(0, now - s.started) : null,
        maps: mev ? list(mev.names).map((n, i) => ({ group: String(n), length_cM: list(mev.length_cM)[i] })) : [],
        search: search
    };
}

/** strip of the genome with the QTL found so far (LG = position in the map list) */
function foundStrip(m) {
    const f = m.search.found;
    if (!m.maps.length) return '';
    const total = m.maps.reduce((a, g) => a + g.length_cM, 0) || 1;
    return '<div class="ppv-strip">' + m.maps.map((g, i) => '<div class="ppv-strip-g" style="flex:' + (g.length_cM / total).toFixed(4) + ' 1 0"><div class="ppv-strip-b">'
        + f.filter(q => q.lg === i + 1).map(q => '<i style="left:' + Math.min(100, 100 * q.cM / (g.length_cM || 1)).toFixed(1) + '%" title="' + esc(bare(q.trait) + ': LG ' + g.group + ', ' + q.cM + ' cM') + '"></i>').join('')
        + '</div><span>' + esc(g.group) + '</span></div>').join('') + '</div>';
}

/** the steps, the current stage and what was found so far */
export function progressHtml(s) {
    const m = progressModel(s);
    const act = m.phases[m.current];
    const stage = String(m.stage || '').replace(/^QTLpoly: /, '');
    const title = m.stage ? stage.charAt(0).toUpperCase() + stage.slice(1) : '';
    let h = '<div class="ppv-track" role="list">' + m.phases.map((p, i) => {
        let fill = p.state === 'done' ? 100 : 0;
        const gd = m.groups.filter(g => g.state === 'done').length;
        const counted = p.id === 'map' && p.state === 'active' && m.groups.length && list(s.events).some(e => e.event === 'groups');
        if (counted) fill = 100 * gd / m.groups.length;
        return '<div class="ppv-ph ppv-' + p.state + '" role="listitem"' + (p.state === 'active' ? ' aria-current="step"' : '') + '><div class="ppv-bar"><b style="width:' + fill.toFixed(0) + '%"></b>'
            + (p.state === 'active' ? '<em></em>' : '') + '</div><div class="ppv-l"><span class="ppv-n">' + (p.state === 'done' ? '&#10003;' : p.state === 'failed' ? '!' : i + 1) + '</span>' + esc(p.label) + '</div><div class="ppv-t">'
            + (p.seconds !== null && p.state !== 'pending' ? duration(p.state === 'active' ? Math.round(p.seconds) : p.seconds) : p.state === 'active' ? 'running' : '') + '</div></div>';
    }).join('') + '</div>';
    if (!m.running) return h;
    if (s.state === 'queued' || !act) return h + '<div class="ppv-now"><b>Waiting in the job queue</b><span>The analysis starts as soon as the server has a free slot.</span></div>';
    let sub = '';
    if (act.id === 'map') {
        const i = m.groups.findIndex(g => g.state === 'active');
        sub = (i >= 0 ? 'Linkage group ' + (i + 1) + (list(s.events).some(e => e.event === 'groups') ? ' of ' + m.groups.length : '') + '. ' : '') + 'MAPpoly estimates the phase of every marker on the homologs of both parents.'
            + (m.left !== null ? ' <b>About ' + duration(Math.max(5, m.left)) + ' left in this step</b>, at the speed so far.' : '');
    } else if (act.id === 'qtl') {
        const n = m.search.found.length;
        sub = (m.search.note ? esc(m.search.note) + '. ' : '') + (n ? '<b>' + n + ' QTL found so far</b> (they can still move or be dropped). ' : '')
            + 'The search tests every position of the genome again after each QTL, so its length depends on how many there are.';
    }
    h += '<div class="ppv-now"><b>' + esc(title) + '</b><span>' + sub + '</span></div>';
    if (act.id === 'map' && m.groups.length) {
        h += '<div class="ppv-groups">' + m.groups.map(g => '<span class="ppv-g ppv-' + g.state + '" title="' + esc(g.markers + ' markers' + (g.seconds ? ', ' + duration(g.seconds) : '')) + '">' + esc(g.name) + '</span>').join('') + '</div>';
    }
    if (act.id === 'qtl') h += foundStrip(m);
    return h;
}

/** where the time went: one bar, a part per step (from the diagnostics) */
export function timeBarHtml(diagnostics) {
    const d = list(diagnostics);
    const parts = PHASES.map(p => ({ label: p.label, s: d.filter(x => phaseOf(x.label) === p.id).reduce((a, x) => a + (x.seconds || 0), 0) })).filter(p => p.s > 0);
    const total = parts.reduce((a, p) => a + p.s, 0);
    if (parts.length < 2) return '';
    const shade = ['#c3dfcd', '#9cc9ac', '#74b18b', '#4c9a6a', '#2b7a4b', '#1f5f3a', '#163f28'];
    parts.forEach((p, i) => { p.c = shade[Math.round(i * (shade.length - 1) / (parts.length - 1))]; });
    return '<div class="ppv-time"><div class="ppv-time-b">' + parts.map(p => '<i style="flex:' + (p.s / total).toFixed(4) + ' 1 0;background:' + p.c + '" title="' + esc(p.label + ': ' + duration(p.s)) + '"></i>').join('') + '</div>'
        + '<div class="ppv-time-l">' + parts.map(p => '<span><i style="background:' + p.c + '"></i>' + esc(p.label) + ' <b>' + duration(p.s) + '</b></span>').join('') + '</div></div>';
}

// ---------------------------------------------------------------------------
// QTL of a run, whatever the engine
// ---------------------------------------------------------------------------

/** the profile column and its name */
export function scoreOf(res) {
    const p = list((res.qtl || {}).profile);
    return p.length && p[0].LOP !== undefined ? { key: 'LOP', label: '\u2212log10(p)' } : { key: 'LOD', label: 'LOD' };
}

/** the level a QTL has to reach, per trait: {value, text} */
export function thresholdOf(res, trait) {
    const q = res.qtl || {};
    const t = list(q.thresholds).find(x => x.trait === trait);
    const set = res.qtl_settings || {};
    if (t && isNum(t.value)) return { value: t.value, text: q.engine === 'polyqtlR' ? 'permutation threshold' : set.threshold && /permut/.test(set.threshold) ? 'genome-wide threshold' : 'p = ' + Number(t.p).toPrecision(1) };
    const own = list(q.qtls).find(x => x.trait === trait && isNum(x.threshold));
    if (own) return { value: own.threshold, text: 'permutation threshold' };
    if (q.engine !== 'polyqtlR' && set.optimization && isNum(set.sig_bwd) && !/permut/.test(set.threshold || '')) return { value: -Math.log10(set.sig_bwd), text: 'p = ' + set.sig_bwd };
    return null;
}

/** [{id, trait, n (within the trait), group, pos, lo, hi, score, p, h2, marker, region, effects}] */
export function qtlList(res) {
    const q = res.qtl || {};
    const key = scoreOf(res).key;
    const prof = list(q.profile), markers = list((res.map || {}).markers), regions = list(res.regions), eff = list(q.allele_effects);
    const count = {};
    return list(q.qtls).map((x, i) => {
        const n = count[x.trait] = (count[x.trait] || 0) + 1;
        const g = String(x.LG), id = 'Q' + (i + 1);
        const near = (a, k) => a.reduce((b, y) => (b === null || Math.abs(y[k] - x.Pos) < Math.abs(b[k] - x.Pos) ? y : b), null);
        const pt = near(prof.filter(y => y.trait === x.trait && String(y.LG) === g), 'cM');
        const mk = near(markers.filter(y => String(y.group) === g), 'cM');
        return {
            id: id, trait: x.trait, n: n, group: g, pos: x.Pos,
            lo: isNum(x.lower_cM) ? x.lower_cM : null, hi: isNum(x.upper_cM) ? x.upper_cM : null,
            score: isNum(x.LOD) ? x.LOD : pt ? pt[key] : null, p: x.Pval, h2: isNum(x.h2) ? x.h2 : null,
            marker: mk ? mk.marker : '', region: regions.find(r => r.region === id && r.trait === x.trait) || null,
            effects: eff.filter(e => e.trait === x.trait && Number(e.qtl) === n)
        };
    });
}

/** parental homologs that raise and that lower a trait the most (one gamete per parent) */
export function gametes(effects, ploidy) {
    const pick = (par, dir) => effects.filter(e => e.parent === par).sort((a, b) => dir * (b.effect - a.effect)).slice(0, ploidy / 2);
    if (!effects.length) return null;
    const side = dir => { const a = pick('P1', dir), b = pick('P2', dir); return { P1: a.map(e => e.homolog).sort(), P2: b.map(e => e.homolog).sort(), sum: a.concat(b).reduce((x, e) => x + e.effect, 0) }; };
    return { high: side(1), low: side(-1) };
}

// ---------------------------------------------------------------------------
// drawings
// ---------------------------------------------------------------------------

function svg(w, h, label, body) {
    return '<svg xmlns="' + NS + '" width="' + w + '" height="' + h + '" viewBox="0 0 ' + w + ' ' + h + '" role="img" aria-label="' + esc(label) + '" font-family="Helvetica, Arial, sans-serif" font-size="11">' + body + '</svg>';
}
function text(x, y, t, o) {
    o = o || {};
    return '<text x="' + x.toFixed(1) + '" y="' + y.toFixed(1) + '" fill="' + (o.fill || MUTED) + '"' + (o.anchor ? ' text-anchor="' + o.anchor + '"' : '') + (o.size ? ' font-size="' + o.size + '"' : '')
        + (o.bold ? ' font-weight="600"' : '') + (o.rotate ? ' transform="rotate(-90 ' + x.toFixed(1) + ' ' + y.toFixed(1) + ')"' : '') + '>' + esc(t) + '</text>';
}
function ln(x1, y1, x2, y2, c, w, dash) {
    return '<line x1="' + x1.toFixed(1) + '" y1="' + y1.toFixed(1) + '" x2="' + x2.toFixed(1) + '" y2="' + y2.toFixed(1) + '" stroke="' + c + '" stroke-width="' + (w || 1) + '"' + (dash ? ' stroke-dasharray="' + dash + '"' : '') + '/>';
}
/** round tick step: about n ticks up to max */
export function tickStep(max, n) {
    const raw = (max || 1) / n, p = Math.pow(10, Math.floor(Math.log10(raw)));
    return [1, 2, 5, 10].map(k => k * p).find(s => s >= raw - 1e-12);
}

/** x scale of the genome: groups side by side, by their length in cM */
export function genomeScale(groups, L, W) {
    const gap = 5, inner = W - L - 12 - gap * (groups.length - 1);
    const total = groups.reduce((a, g) => a + g.length_cM, 0) || 1;
    let x = L;
    const at = {};
    groups.forEach(g => { const w = inner * g.length_cM / total; at[g.group] = { x0: x, x1: x + w, len: g.length_cM }; x += w + gap; });
    return { at: at, x: (g, cM) => { const a = at[String(g)]; return a ? a.x0 + (a.x1 - a.x0) * Math.min(1, cM / (a.len || 1)) : null; } };
}

/** groups of the scan with their length: the map, or the profile itself */
export function scanGroups(res) {
    const prof = list((res.qtl || {}).profile);
    const out = [];
    prof.forEach(p => {
        const g = String(p.LG);
        let e = out.find(x => x.group === g);
        if (!e) { e = { group: g, length_cM: 0 }; out.push(e); }
        e.length_cM = Math.max(e.length_cM, p.cM);
    });
    return out;
}

/** genome scan, one row per trait: profile, threshold, QTL peaks and support intervals */
export function scanSvg(res, traits, W, chosen) {
    const prof = list((res.qtl || {}).profile), sc = scoreOf(res), qs = qtlList(res);
    const groups = scanGroups(res);
    const L = 52, rowH = traits.length > 1 ? 150 : 250, head = traits.length > 1 ? 58 : 34, bottom = 40;
    const X = genomeScale(groups, L, W);
    const H = traits.length * (rowH + head) + bottom;
    let b = '<rect width="' + W + '" height="' + H + '" fill="#fff"/>';
    traits.forEach((t, ti) => {
        const T = head + ti * (rowH + head), B = T + rowH;
        const pts = prof.filter(p => p.trait === t && isNum(p[sc.key])), thr = thresholdOf(res, t);
        const top = Math.max(1, thr ? thr.value * 1.15 : 0, pts.reduce((a, p) => Math.max(a, p[sc.key]), 0) * 1.08);
        const st = tickStep(top, traits.length > 1 ? 3 : 5), ymax = Math.ceil(top / st - 1e-9) * st;
        const Y = v => B - rowH * Math.max(0, v) / ymax;
        if (traits.length > 1) b += text(L, T - 30, bare(t), { fill: INK, bold: 1, size: 12.5 });
        groups.forEach((g, i) => { const a = X.at[g.group]; if (i % 2 === 0) b += '<rect x="' + a.x0.toFixed(1) + '" y="' + T + '" width="' + (a.x1 - a.x0).toFixed(1) + '" height="' + rowH + '" fill="#f6f8f7"/>'; });
        for (let v = 0; v <= ymax + 1e-9; v += st) { b += ln(L, Y(v), W - 12, Y(v), GRID) + text(L - 7, Y(v) + 4, +v.toFixed(4), { anchor: 'end' }); }
        const mine = qs.filter(q => q.trait === t);
        mine.forEach(q => {
            if (q.lo === null) return;
            const x0 = X.x(q.group, q.lo), x1 = Math.max(x0 + 2, X.x(q.group, q.hi));
            b += '<rect x="' + x0.toFixed(1) + '" y="' + T + '" width="' + (x1 - x0).toFixed(1) + '" height="' + rowH + '" fill="' + QTL + '" fill-opacity="' + (chosen === q.id ? 0.24 : 0.12) + '"/>';
        });
        if (thr) b += ln(L, Y(thr.value), W - 12, Y(thr.value), MUTED, 1.5, '6 4');
        groups.forEach(g => {
            const p = pts.filter(x => String(x.LG) === g.group).sort((x, y) => x.cM - y.cM).map(x => X.x(g.group, x.cM).toFixed(1) + ',' + Y(x[sc.key]).toFixed(1));
            if (!p.length) return;
            b += '<path d="M' + p[0].split(',')[0] + ',' + B + 'L' + p.join('L') + 'L' + p[p.length - 1].split(',')[0] + ',' + B + 'Z" fill="' + LINE + '" fill-opacity="0.1"/>'
                + '<polyline points="' + p.join(' ') + '" fill="none" stroke="' + LINE + '" stroke-width="2" stroke-linejoin="round" stroke-linecap="round"/>';
        });
        // the name of the threshold sits on white, above its line at the right
        if (thr) { const s = thr.text + ' (' + n1(thr.value) + ')', w = s.length * 5.7 + 8; b += '<rect x="' + (W - 14 - w).toFixed(1) + '" y="' + (Y(thr.value) - 17).toFixed(1) + '" width="' + w.toFixed(1) + '" height="14" fill="#fff" fill-opacity="0.85"/>' + text(W - 18, Y(thr.value) - 6, s, { anchor: 'end' }); }
        let lastX = -99, up = 0;
        mine.map(q => ({ q: q, x: X.x(q.group, q.pos) })).sort((a, c) => a.x - c.x).forEach(o => {
            up = o.x - lastX < 26 ? (up + 1) % 2 : 0;
            lastX = o.x;
            const y = T - 4 - up * 13, on = chosen === o.q.id;
            b += '<g class="ppv-peak" data-q="' + o.q.id + '" tabindex="0" role="button" aria-label="' + esc(o.q.id + ', ' + bare(o.q.trait) + ', linkage group ' + o.q.group + ', ' + n1(o.q.pos) + ' cM') + '" style="cursor:pointer">'
                + '<rect x="' + (o.x - 14).toFixed(1) + '" y="' + (y - 14) + '" width="28" height="' + (T + 14 - y) + '" fill="#fff" fill-opacity="0"/>'
                + ln(o.x, y + 3, o.x, Y(o.q.score || 0), QTL, on ? 2 : 1)
                + '<path d="M' + (o.x - 5).toFixed(1) + ',' + (y - 1) + 'h10l-5,8z" fill="' + QTL + '" stroke="#fff"/>' + text(o.x, y - 4, o.q.id, { anchor: 'middle', fill: INK, bold: 1, size: on ? 13 : 11 }) + '</g>';
        });
        b += ln(L, B, W - 12, B, '#9ca3af') + text(14, T + rowH / 2, sc.label, { anchor: 'middle', rotate: 1 });
    });
    const y = H - bottom;
    groups.forEach(g => { const a = X.at[g.group]; b += text((a.x0 + a.x1) / 2, y + 16, g.group, { anchor: 'middle', fill: INK }); });
    b += text((L + W) / 2, y + 33, 'Linkage group (width = length in cM)', { anchor: 'middle' });
    return svg(W, H, 'QTL scan of ' + traits.map(bare).join(', '), b);
}

/** the point of the scan under the pointer: {trait, group, cM, value} */
export function scanAt(res, traits, W, px, py) {
    const sc = scoreOf(res), groups = scanGroups(res), X = genomeScale(groups, 52, W);
    const head = traits.length > 1 ? 58 : 34, rowH = traits.length > 1 ? 150 : 250;
    const ti = Math.max(0, Math.min(traits.length - 1, Math.floor(py / (rowH + head))));
    const g = groups.find(x => px >= X.at[x.group].x0 - 3 && px <= X.at[x.group].x1 + 3);
    if (!g) return null;
    const a = X.at[g.group], cM = g.length_cM * (px - a.x0) / ((a.x1 - a.x0) || 1);
    const p = list(res.qtl.profile).filter(x => x.trait === traits[ti] && String(x.LG) === g.group && isNum(x[sc.key]))
        .reduce((b, x) => (!b || Math.abs(x.cM - cM) < Math.abs(b.cM - cM) ? x : b), null);
    return p ? { trait: p.trait, group: g.group, cM: p.cM, value: p[sc.key], x: X.x(g.group, p.cM), top: ti * (rowH + head) + head, height: rowH } : null;
}

/** linkage groups drawn to scale, every marker a band, QTL support intervals beside them */
export function mapSvg(res, traits, W, chosen) {
    const m = res.map || {}, markers = list(m.markers), groups = list(m.groups);
    const qs = qtlList(res).filter(q => !traits || traits.includes(q.trait));
    const L = 48, T = 34, H = 440, B = H - 34;
    const lanes = {};
    // intervals that overlap go side by side
    groups.forEach(g => {
        const ends = [];
        qs.filter(q => q.group === String(g.group)).sort((a, b) => (a.lo === null ? a.pos : a.lo) - (b.lo === null ? b.pos : b.lo)).forEach(q => {
            const lo = q.lo === null ? q.pos : q.lo, hi = q.hi === null ? q.pos : q.hi;
            let k = ends.findIndex(e => e < lo);
            if (k < 0) k = ends.length;
            ends[k] = hi + 6;
            lanes[q.id] = k;
        });
    });
    const col = Math.max(62, (W - L - 10) / groups.length), WW = Math.max(W, L + 10 + col * groups.length);
    const max = groups.reduce((a, g) => Math.max(a, g.length_cM || 0), 0) || 1, st = tickStep(max, 6);
    const Y = v => T + (B - T) * v / max;
    let b = '<rect width="' + WW + '" height="' + H + '" fill="#fff"/>';
    for (let v = 0; v <= max + 1e-9; v += st) b += ln(L, Y(v), WW - 10, Y(v), '#eef0f3') + text(L - 7, Y(v) + 4, +v.toFixed(3), { anchor: 'end' });
    b += text(13, (T + B) / 2, 'Position (cM)', { anchor: 'middle', rotate: 1 });
    groups.forEach((g, i) => {
        const x = L + col * i + col * 0.38, y0 = Y(0), y1 = Math.max(y0 + 4, Y(g.length_cM));
        const mk = markers.filter(k => String(k.group) === String(g.group));
        b += '<rect x="' + (x - 8).toFixed(1) + '" y="' + (y0 - 5).toFixed(1) + '" width="16" height="' + (y1 - y0 + 10).toFixed(1) + '" rx="8" fill="#e3efe7"/>'
            + mk.map(k => '<rect x="' + (x - 8).toFixed(1) + '" y="' + (Y(k.cM) - 0.6).toFixed(1) + '" width="16" height="1.2" fill="' + LINE + '" fill-opacity="0.75"/>').join('')
            + text(x, T - 16, g.group, { anchor: 'middle', fill: INK, bold: 1, size: 12.5 }) + text(x, B + 22, g.n_markers + ' mk', { anchor: 'middle', size: 10 })
            + '<rect class="ppv-hit" data-group="' + esc(g.group) + '" x="' + (x - 12).toFixed(1) + '" y="' + (y0 - 6).toFixed(1) + '" width="24" height="' + (y1 - y0 + 12).toFixed(1) + '" fill="#fff" fill-opacity="0"/>';
        qs.filter(q => q.group === String(g.group)).forEach(q => {
            const xx = x + 14 + lanes[q.id] * 13, on = chosen === q.id;
            const lo = q.lo === null ? q.pos : q.lo, hi = q.hi === null ? q.pos : q.hi;
            b += '<g class="ppv-peak" data-q="' + q.id + '" tabindex="0" role="button" aria-label="' + esc(q.id + ' ' + bare(q.trait)) + '" style="cursor:pointer">'
                + '<rect x="' + (xx - 3).toFixed(1) + '" y="' + Y(lo).toFixed(1) + '" width="6" height="' + Math.max(4, Y(hi) - Y(lo)).toFixed(1) + '" rx="3" fill="' + QTL + '" fill-opacity="' + (on ? 1 : 0.55) + '"/>'
                + '<circle cx="' + xx.toFixed(1) + '" cy="' + Y(q.pos).toFixed(1) + '" r="5" fill="' + QTL + '" stroke="#fff" stroke-width="2"/>'
                + text(xx + 8, Y(q.pos) + 4, q.id, { fill: INK, bold: 1 }) + '</g>';
        });
    });
    return svg(WW, H, 'Linkage map: ' + groups.length + ' groups', b);
}

function mix(a, b, f) { return 'rgb(' + a.map((v, i) => Math.round(v + (b[i] - v) * f)).join(',') + ')'; }
/** colour of a homolog by its effect: grey at zero */
export function effectColor(e, max) { return !isNum(e) || !max ? mix(ZERO, ZERO, 0) : mix(ZERO, e >= 0 ? RAISE : LOWER, Math.min(1, Math.abs(e) / max)); }

/**
 * The phased homologs of both parents around a QTL: each line is one homolog,
 * filled dots carry the ALT allele, the colour and the bar are its additive
 * effect on the trait.
 */
export function homologSvg(res, q, ploidy, parents, W) {
    const mk = list((res.map || {}).markers).filter(m => String(m.group) === q.group).sort((a, b) => a.cM - b.cM);
    if (!mk.length) return '';
    const end = mk[mk.length - 1].cM;
    const lo = q.lo === null ? q.pos - 5 : q.lo, hi = q.hi === null ? q.pos + 5 : q.hi;
    const pad = Math.max(4, (hi - lo) * 0.25);
    const a0 = Math.max(0, lo - pad), a1 = Math.max(a0 + 1, Math.min(end, hi + pad));
    const has = q.effects.length > 0, eff = {};
    q.effects.forEach(e => { eff[e.homolog] = e.effect; });
    const max = q.effects.reduce((a, e) => Math.max(a, Math.abs(e.effect)), 0);
    const L = 74, barW = has ? Math.min(230, W * 0.28) : 0, R = W - barW - (has ? 30 : 14), rowH = Math.max(20, Math.min(26, 230 / ploidy)), head = 26, T = 24;
    const X = c => L + 8 + (R - L - 16) * (c - a0) / (a1 - a0);
    // as many markers as fit, the closest to the peak first
    const shown = [];
    mk.filter(m => m.cM >= a0 && m.cM <= a1).sort((a, b) => Math.abs(a.cM - q.pos) - Math.abs(b.cM - q.pos)).forEach(m => { if (shown.every(s => Math.abs(X(s.cM) - X(m.cM)) >= 10)) shown.push(m); });
    const inWin = mk.filter(m => m.cM >= a0 && m.cM <= a1).length;
    const block = head + ploidy * rowH, H = T + 2 * block + 44, bot = T + 2 * block;
    let b = '<rect width="' + W + '" height="' + H + '" fill="#fff"/>'
        + '<rect x="' + X(Math.max(a0, lo)).toFixed(1) + '" y="' + T + '" width="' + Math.max(2, X(Math.min(a1, hi)) - X(Math.max(a0, lo))).toFixed(1) + '" height="' + (bot - T) + '" fill="' + QTL + '" fill-opacity="0.1"/>'
        + ln(X(q.pos), T, X(q.pos), bot, QTL, 1.5) + text(X(q.pos), T - 8, q.id + ' peak, ' + n1(q.pos) + ' cM', { anchor: X(q.pos) < L + 60 ? 'start' : X(q.pos) > R - 60 ? 'end' : 'middle', fill: INK, bold: 1 });
    const zero = R + 30 + barW / 2 - 8, half = barW / 2 - 46;
    if (has) b += text(zero, T - 8, 'Additive effect', { anchor: 'middle', fill: INK, bold: 1 }) + ln(zero, T + head - 6, zero, bot, '#9ca3af');
    ['P1', 'P2'].forEach((par, pi) => {
        const top = T + pi * block;
        b += text(6, top + 17, (parents[pi] || par), { fill: INK, bold: 1, size: 12.5 });
        for (let h = 0; h < ploidy; h++) {
            const name = String.fromCharCode(97 + h + pi * ploidy), y = top + head + rowH * (h + 0.5), e = eff[name], c = has ? effectColor(e, max) : '#b9c0c9';
            b += text(L - 8, y + 4, 'Homolog ' + name, { anchor: 'end' })
                + '<rect x="' + L + '" y="' + (y - 3).toFixed(1) + '" width="' + (R - L).toFixed(1) + '" height="6" rx="3" fill="' + c + '"/>'
                // the phases use a, b, ... within each parent
                + shown.map(m => { const alt = String(pi ? m.phase_P2 : m.phase_P1).includes(String.fromCharCode(97 + h)); return '<circle cx="' + X(m.cM).toFixed(1) + '" cy="' + y.toFixed(1) + '" r="4" fill="' + (alt ? '#1f2937' : '#fff') + '" stroke="' + (alt ? '#fff' : '#6b7280') + '" stroke-width="1.2" data-tip="' + esc(m.marker + ', ' + n1(m.cM) + ' cM: homolog ' + name + ' has ' + (alt ? 'ALT' : 'REF')) + '"/>'; }).join('');
            if (has && isNum(e)) {
                const w = max ? Math.max(1, half * Math.abs(e) / max) : 1;
                b += '<rect x="' + (e >= 0 ? zero : zero - w).toFixed(1) + '" y="' + (y - 6).toFixed(1) + '" width="' + w.toFixed(1) + '" height="12" rx="2" fill="' + (e >= 0 ? mix(RAISE, RAISE, 0) : mix(LOWER, LOWER, 0)) + '"/>'
                    + text(e >= 0 ? zero + w + 5 : zero - w - 5, y + 4, (e > 0 ? '+' : e < 0 ? '\u2212' : '') + Number(Math.abs(e).toPrecision(2)), { anchor: e >= 0 ? 'start' : 'end', fill: INK });
            }
        }
    });
    const st = tickStep(a1 - a0, 6);
    for (let v = Math.ceil(a0 / st) * st; v <= a1 + 1e-9; v += st) b += ln(X(v), bot, X(v), bot + 4, '#9ca3af') + text(X(v), bot + 17, +v.toFixed(3), { anchor: 'middle' });
    b += text((L + R) / 2, bot + 34, 'Linkage group ' + q.group + ' (cM)' + (shown.length < inWin ? '; ' + shown.length + ' of ' + inWin + ' markers drawn' : ''), { anchor: 'middle' });
    return svg(W, H, 'Parental homologs at ' + q.id, b);
}

/** markers kept at each filter */
export function funnelHtml(f) {
    const st = [['In the protocol', f.markers_input], ['Both parents called', f.markers_with_parents], ['Informative in this cross', f.markers_informative],
        ['After missing data', f.markers_after_missing], ['After the segregation test', f.markers_after_segregation]].filter(x => isNum(x[1]));
    if (f.placed !== undefined && f.placed !== null) st.push(['On the reference map', f.placed]);
    if (isNum(f.mapped)) st.push(['Phased and mapped', f.mapped]);
    const max = st.reduce((a, x) => Math.max(a, x[1]), 0) || 1;
    return st.length < 2 ? '' : '<div class="ppv-funnel">' + st.map(x => '<div><span>' + esc(x[0]) + '</span><div><i style="width:' + (100 * x[1] / max).toFixed(1) + '%"></i></div><b>' + x[1].toLocaleString('en-US') + '</b></div>').join('') + '</div>';
}
