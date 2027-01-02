import test from 'tape';
import * as v from '../source/modules/polyploid-views.js';

const MAPPING = [
    { t: 100, event: 'start', stage: 'genotypes', label: 'Reading the genotypes' }, { t: 105, event: 'end', stage: 'genotypes', ok: true, seconds: 5 },
    { t: 105, event: 'start', stage: 'filters', label: 'Filtering markers and individuals' },
    { t: 110, event: 'groups', names: ['1', '2', '3', '4'], markers: [50, 50, 50, 50] },
    { t: 110, event: 'start', stage: 'map_1', label: 'Mapping 1 (50 markers)' }, { t: 130, event: 'end', stage: 'map_1', ok: true, seconds: 20 },
    { t: 130, event: 'start', stage: 'map_2', label: 'Mapping 2 (50 markers)' }, { t: 150, event: 'end', stage: 'map_2', ok: true, seconds: 20 },
    { t: 150, event: 'start', stage: 'map_3', label: 'Mapping 3 (50 markers)' }];

test('steps and time left of a running map', t => {
    const m = v.progressModel({ state: 'running', now: 160, started: 90, plan: { engine: 'qtlpoly' }, events: MAPPING, labels: MAPPING.filter(e => e.event === 'start').map(e => e.label) });
    t.equal(m.phases[m.current].id, 'map');
    t.deepEqual(m.phases.map(p => p.state), ['done', 'done', 'active', 'pending', 'pending', 'pending', 'pending']);
    t.deepEqual(m.groups.map(g => g.state), ['done', 'done', 'active', 'pending']);
    t.equal(m.elapsed, 70);
    t.equal(Math.round(m.left), 30, '2 groups of 20 s, 10 s already spent');
    t.end();
});

test('a run without events is read from its log', t => {
    const s = { state: 'running', now: 160, started: 90, plan: { engine: 'qtlpoly' }, labels: ['Reading the genotypes', 'Mapping 1 (49 markers)', 'Mapping 2 (49 markers)', 'Computing genotype probabilities'] };
    const m = v.progressModel(s);
    t.equal(m.phases[m.current].id, 'prob');
    t.deepEqual(m.groups.map(g => g.state), ['done', 'done']);
    t.equal(m.left, null, 'no estimate without times');
    t.deepEqual(v.progressModel({ state: 'running', plan: { stored_map: 1, engine: 'qtlpoly' }, labels: [] }).phases.map(p => p.id), ['read', 'pheno', 'qtl', 'sum'], 'a stored map has no mapping steps');
    t.ok(v.progressHtml(Object.assign({}, s, { state: 'queued', labels: [] })).includes('Waiting in the job queue'));
    t.end();
});

test('QTL reported during the search', t => {
    const r = v.searchFound(['REMIM for trait 1 \u2018dry matter\u2019 ', '  QTL was found on LG 5 at 31.2 cM (position number 300)', '  QTL was found on LG 2 at 8 cM (position number 90)',
        '  No more QTL were found. A putative QTL on LG 1 at 3 cM (position number 4) did not reach the threshold; its p-value was 0.02', '  Excluding non-significant QTL ... 90 ']);
    t.deepEqual(r.found, [{ trait: 'dry matter', lg: 5, cM: 31.2, no: 300 }]);
    t.end();
});

const RES = {
    map: { groups: [{ group: '1', n_markers: 3, length_cM: 20 }], markers: [0, 10, 20].map(c => ({ group: '1', marker: 'm' + c, cM: c, phase_P1: 'ac', phase_P2: '-' })) },
    qtl_settings: { optimization: true, sig_bwd: 1e-4, threshold: 'pointwise p-value' },
    qtl: { engine: 'qtlpoly', traits: ['t|X:1'], qtls: [{ trait: 't|X:1', LG: '1', Pos: 11, lower_cM: 8, upper_cM: 15, h2: 0.2, Pval: '1e-7' }],
        profile: [0, 5, 11, 20].map(c => ({ trait: 't|X:1', LG: '1', cM: c, LOP: c === 11 ? 7 : 1 })),
        allele_effects: 'abcdefgh'.split('').map((h, i) => ({ trait: 't|X:1', qtl: 1, homolog: h, parent: i < 4 ? 'P1' : 'P2', effect: [3, 1, 2, -6, 0, 5, -4, -1][i] })) }
};

test('QTL, threshold and best homologs', t => {
    const q = v.qtlList(RES)[0];
    t.equal(q.score, 7);
    t.equal(q.marker, 'm10');
    t.equal(v.thresholdOf(RES, 't|X:1').value, 4);
    const g = v.gametes(q.effects, 4);
    t.deepEqual([g.high.P1, g.high.P2, g.low.P1, g.low.P2], [['a', 'c'], ['e', 'f'], ['b', 'd'], ['g', 'h']]);
    t.end();
});

test('figures', t => {
    const svg = v.homologSvg(RES, v.qtlList(RES)[0], 4, ['<A>', 'B'], 900);
    t.equal((svg.match(/>Homolog [a-h]</g) || []).length, 8, 'one line per homolog');
    t.ok(svg.includes('&lt;A&gt;') && !svg.includes('<A>'), 'names are escaped');
    t.ok(v.scanSvg(RES, ['t|X:1'], 900, 'Q1').includes('data-q="Q1"'));
    t.equal(v.scanAt(RES, ['t|X:1'], 900, 500, 100).cM, 11, 'the profile point under the pointer');
    t.ok(v.mapSvg(RES, null, 900, null).includes('Q1'));
    [svg, v.scanSvg(RES, ['t|X:1'], 900), v.mapSvg(RES, null, 900)].forEach(s => t.notOk(/NaN|undefined|Infinity/.test(s)));
    t.end();
});
