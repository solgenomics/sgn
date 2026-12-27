/**
 * Choices of the automatic training (/breeders/satellite/train, "Let Breedbase train it for
 * you"): which public statistics, states and region-seasons to learn from, and which items have
 * too few images. Pure functions: the page (entries/satellite_train.js) does the reading.
 *
 * A yield model learns from contrasts, so the regions are spread over states, seasons, years and
 * low / middle / high yields instead of taking the first of the list; within each of those groups
 * the regions where the crop covers most of the land come first (its fields are easy to find there
 * and the published yield is mostly theirs).
 */

export const AUTO = {
    maxRegions: 150,        // the most the server takes in one training
    perRegion: 3,           // seasons of one same region
    shares: [0.10, 0.05, 0.02],   // share of the region planted: the strictest that leaves enough
    enough: 100,
    yieldRange: [500, 20000],     // kg/ha: outside it the published value is not believable
    minTrials: 8,
    minGoodDates: 6,        // image dates whose tile is not mostly cloud
    goodCloud: 60,
};

const COUNTRY_SOURCE = [
    [/^bra[sz]il$|^bra$/i, 'ibge'],
    [/^(united states( of america)?|usa?|u\.s\.a?\.?)$/i, 'nass'],
    [/^(austria|belgium|bulgaria|croatia|czechia|czech republic|denmark|estonia|finland|france|germany|greece|hungary|ireland|italy|latvia|lithuania|netherlands|poland|portugal|romania|slovakia|slovenia|spain|sweden)$/i, 'eurostat'],
    [/^(angola|benin|burkina faso|burundi|cameroon|chad|ethiopia|ghana|kenya|malawi|mali|mozambique|niger|nigeria|rwanda|senegal|sierra leone|somalia|south africa|tanzania|togo|uganda|zambia|zimbabwe)$/i, 'harveststat'],
];

/**
 * The sources in the order to try them: [{ id, country }]. First those of the countries where the
 * site works (most trials first); then, in case they are down or have no data, the other detailed
 * ones, with country '' (yields of another place), and the national one last.
 */
export function rankProviders(providers, locations) {
    const ok = (providers || []).filter(p => p.available);
    const n = {};
    (locations || []).forEach(l => { if (l.country) n[l.country.trim()] = (n[l.country.trim()] || 0) + 1 + (l.trials || 0); });
    const out = [];
    const put = (id, country) => { if (ok.some(p => p.id === id) && !out.some(x => x.id === id)) out.push({ id, country }); };
    Object.entries(n).sort((a, b) => b[1] - a[1]).forEach(([country]) => {
        const m = COUNTRY_SOURCE.find(([re]) => re.test(country));
        if (m) put(m[1], country);
    });
    ok.filter(p => p.id !== 'fao').forEach(p => put(p.id, ''));
    put('fao', '');
    return out;
}

const inRange = r => r.yield >= AUTO.yieldRange[0] && r.yield <= AUTO.yieldRange[1];
const hasShare = r => r.share !== null && r.share !== undefined;

/** Rows good enough to learn from, and the share of the land that was asked. */
export function goodRows(rows) {
    const all = rows.filter(r => inRange(r) && (r.sow || []).length === 2);
    if (!all.some(hasShare)) return { rows: all, share: null };
    let out = [], share = 0;
    for (share of AUTO.shares) {
        out = all.filter(r => hasShare(r) && r.share >= share);
        if (out.length >= AUTO.enough) return { rows: out, share };
    }
    return { rows: out, share };
}

/** The states / countries with most good region-seasons: [{ unit, n }], at most max. */
export function chooseUnits(byUnit, max) {
    const all = Object.values(byUnit).flat();
    const { share } = goodRows(all);
    return Object.entries(byUnit)
        .map(([unit, rows]) => ({ unit, n: rows.filter(r => inRange(r) && (r.sow || []).length === 2 && (share === null || (hasShare(r) && r.share >= share))).length }))
        .filter(u => u.n).sort((a, b) => b.n - a.n || String(a.unit).localeCompare(String(b.unit))).slice(0, max);
}

/** Up to max region-seasons spread over unit x season x year and yield level. */
export function chooseRegions(rows, max = AUTO.maxRegions) {
    const { rows: good, share } = goodRows(rows);
    const groups = {};
    good.forEach(r => { const k = `${r.unit}|${r.season}|${r.year}`; (groups[k] = groups[k] || []).push(r); });
    // each group as three queues (low, middle, high yield), the largest planted share first
    const queues = [];
    Object.keys(groups).sort().forEach(k => {
        const g = groups[k].slice().sort((a, b) => a.yield - b.yield);
        [0, 1, 2].forEach(t => {
            const q = g.slice(Math.round(t * g.length / 3), Math.round((t + 1) * g.length / 3));
            if (q.length) queues.push({ t, q: q.sort((a, b) => (b.share || 0) - (a.share || 0) || (b.planted_ha || 0) - (a.planted_ha || 0)) });
        });
    });
    queues.sort((a, b) => a.t - b.t);
    // turns: low of every group, then middle, then high, and again
    const out = [], used = {};
    let left = true;
    while (left && out.length < max) {
        left = false;
        for (const { q } of queues) {
            if (out.length >= max) break;
            while (q.length && (used[q[0].code] || 0) >= AUTO.perRegion) q.shift();
            const r = q.shift();
            if (!r) continue;
            used[r.code] = (used[r.code] || 0) + 1;
            out.push(r);
            left = true;
        }
    }
    return { rows: out, good: good.length, share };
}

/** Items whose place has too few promising dates (tile cloud), never leaving fewer than keep. Items not searched are kept. */
export function weakItems(items, keep) {
    const n = it => Math.max(0, ...it.places.map(pl => new Set(pl.scenes.filter(sc => (sc.tile_cloud ?? 100) <= AUTO.goodCloud).map(sc => sc.date)).size));
    const weak = items.filter(it => it.places.every(pl => pl.searched && !pl.error)).map(it => ({ id: it.id, n: n(it) }))
        .filter(x => x.n < AUTO.minGoodDates).sort((a, b) => a.n - b.n);
    return weak.slice(0, Math.max(0, items.length - keep)).map(x => x.id);
}
