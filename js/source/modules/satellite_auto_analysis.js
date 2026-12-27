/**
 * Choices of the automatic analysis (/breeders/satellite, "Let Breedbase do the whole job"): the
 * user only selects locations; from the trials of each location this decides the crop, the field of
 * each location, one period for all of them, the models the crop can support and the yield model.
 * Pure functions: the page (entries/satellite.js) does the reading.
 */

export const JOB = {
    firstDate: '2017-04-01',   // Sentinel-2 surface reflectance
    minAge: 60,                // days since planting: before, there is no curve to read
    maxSpan: 400,              // days one analysis covers
    cycle: 240,                // planting to harvest when no harvest date is known
    margin: 15,
    minR2: 0.3, minN: 15,      // a saved yield model worse than this is not used
};

const DAY = 86400000;
const add = (s, n) => new Date(Date.parse(`${s}T12:00:00Z`) + n * DAY).toISOString().slice(0, 10);
const days = (a, b) => Math.round((Date.parse(`${b}T12:00:00Z`) - Date.parse(`${a}T12:00:00Z`)) / DAY);
const min = (a, b) => (a < b ? a : b);
/** 'Zea mays subsp. mays' -> 'zea mays' */
export const speciesKey = s => String(s || '').trim().toLowerCase().split(/\s+/).slice(0, 2).join(' ');
export const isMaizeCrop = s => speciesKey(s) === 'zea mays';

/** The season of a trial that has its own field and images: { start, end } or null */
export function trialSeason(t, today) {
    if (!(t.plots_with_coordinates > 0 || t.drawn_field) || !t.planting) return null;
    if (t.planting < JOB.firstDate || days(t.planting, today) < JOB.minAge) return null;
    const harvest = t.harvest && t.harvest > t.planting && days(t.planting, t.harvest) <= JOB.maxSpan - 2 * JOB.margin ? t.harvest : add(t.planting, JOB.cycle - JOB.margin);
    return { start: add(t.planting, -JOB.margin), end: min(add(harvest, JOB.margin), today) };
}

/** The crop: the species of most trials with a field, else of most trials, else the site's preferred one. '' when unknown. */
export function chooseCrop(sites, crops, preferred, today) {
    const count = keep => {
        const n = {};
        sites.forEach(s => s.trials.filter(keep).forEach(t => { if (t.species) n[speciesKey(t.species)] = (n[speciesKey(t.species)] || 0) + 1; }));
        const top = Object.entries(n).sort((a, b) => b[1] - a[1] || (b[0] === speciesKey(preferred)) - (a[0] === speciesKey(preferred)))[0];
        return top && top[0];
    };
    const withField = count(t => trialSeason(t, today)), any = withField || count(() => true);
    if (!any) return { crop: preferred || crops[0] || '', why: 'the main crop of this site; these locations have no trial' };
    const listed = crops.find(c => c.toLowerCase() === any) || crops.find(c => speciesKey(c) === any) || any.charAt(0).toUpperCase() + any.slice(1);
    return { crop: listed, why: withField ? 'the crop of most trials with a field there' : 'the crop of most trials there' };
}

/**
 * One period for all locations, and the trial whose field is analysed in each: the window (at most
 * maxSpan days) in which most locations have a trial of the crop with its own field, the latest one
 * when equal. Without any such trial, the last 12 months.
 * { start, end, trials: { site id: trial } }
 */
export function choosePeriod(sites, crop, today) {
    const all = sites.flatMap(s => s.trials.filter(t => speciesKey(t.species) === speciesKey(crop))
        .map(t => ({ site: s.id, t, season: trialSeason(t, today) })).filter(x => x.season));
    let best = null;
    all.forEach(({ season: { end } }) => {
        const from = add(end, -JOB.maxSpan), pick = {};
        all.filter(x => x.season.start >= from && x.season.end <= end).forEach(x => {
            const o = pick[x.site];
            // the latest season; in the same season the trial with most plots
            if (!o || x.season.end > o.season.end || (x.season.end === o.season.end && (x.t.plots_with_coordinates || 0) > (o.t.plots_with_coordinates || 0))) pick[x.site] = x;
        });
        const n = Object.keys(pick).length;
        if (!best || n > best.n || (n === best.n && end > best.end)) best = { n, end, pick };
    });
    let start, end = today, trials = {};
    if (best) {
        const used = Object.values(best.pick);
        start = used.map(x => x.season.start).sort()[0];
        end = used.map(x => x.season.end).sort().pop();
        trials = Object.fromEntries(Object.entries(best.pick).map(([k, x]) => [k, x.t]));
    } else start = add(today, -365);
    // the stored maize curve needs a whole season; a year shows summer and off-season maize
    const need = isMaizeCrop(crop) ? 365 : 120;
    if (days(start, end) < need) start = add(end, -need);
    if (start < JOB.firstDate) start = JOB.firstDate;
    return { start, end, trials };
}

/** Which models can run: { models, mapAreas }. sites: [{ country, targets, plots }] */
export function chooseModels(sites, crop, fieldCrop) {
    const maize = isMaizeCrop(crop), fields = sites.some(s => s.targets);
    const models = { crop_map: maize, yield: maize || fields, indices: sites.some(s => s.plots),
        field_crop: !!fieldCrop && speciesKey(crop) === 'nicotiana tabacum' && sites.some(s => s.targets && /^bra[sz]il$/i.test(s.country || '')) };
    return { models, mapAreas: maize && sites.some(s => !s.targets) };
}

/** The saved yield model of the crop with the best validation, or null when none is good enough. */
export function chooseYieldModel(saved, crop) {
    return (saved || []).filter(m => {
        const p = m.properties || {}, x = p.metrics || {};
        return speciesKey(p.crop) === speciesKey(crop) && +x.r2 >= JOB.minR2 && +(x.n || p.calibration_fields || 0) >= JOB.minN;
    }).sort((a, b) => b.properties.metrics.r2 - a.properties.metrics.r2 || b.id - a.id)[0] || null;
}
