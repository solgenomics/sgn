/**
 * Train a yield model (/breeders/satellite/train), apart from the analysis of an area
 * (/breeders/satellite). The trained model is saved as a Breedbase analysis model and then
 * chosen in any analysis ("Use a trained model").
 *
 * Training data (they can be combined):
 *  - regional public statistics, from the sources the site set (sgn.conf
 *    satellite_regional_statistics: IBGE (Brazil, municipalities; maize summer / safrinha),
 *    USDA NASS (USA, counties), Eurostat (Europe, NUTS 2), HarvestStat Africa (admin units),
 *    FAOSTAT (national, always available)): the yield of each region, year and season; the run
 *    finds the crop in a few squares inside each region with the stored maize curve, sown in
 *    the season's window, and learns the region's yield from the season curve of that maize;
 *  - a Breedbase dataset of trials with the trait to train on: each trial's field comes from
 *    its plot coordinates or a field drawn for it; a trial without them is placed by its
 *    location's coordinates (often the town's: warned, checked by the run, and how to fix it).
 * Steps: 1 training data, 2 settings, 3 images (the Sentinel-2 dates of every item's place and
 * season; opening an item measures the clouds over its squares / field from the scene
 * classification and shows the true-colour pictures read in the browser (modules/cog_reader.js);
 * pictures or whole items can be left out), 4 train and validate (background job, log, email,
 * models compared, observed vs predicted, each item's curve and image dates, save the model).
 */

import '../legacy/leaflet.js';
import { AUTO, rankProviders, chooseUnits, chooseRegions, weakItems } from '../modules/satellite_auto.js';
import { openCog, readWindow, windowFor, latLonToUtm, utmOfEpsg } from '../modules/cog_reader.js';

const API = '/ajax/satellite';
const esc = s => String(s ?? '').replace(/[&<>"']/g, ch => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[ch]));
const fmt = (v, d = 1) => (v === null || v === undefined || !isFinite(v) ? '–' : Number(v).toLocaleString(undefined, { maximumFractionDigits: d, minimumFractionDigits: d }));
const traitName = n => String(n || '').replace(/\|[^|]*$/, '');
const COMMON = { 'Zea mays': 'Maize', 'Nicotiana tabacum': 'Tobacco', 'Glycine max': 'Soybean', 'Manihot esculenta': 'Cassava', 'Oryza sativa': 'Rice', 'Triticum aestivum': 'Wheat', 'Sorghum bicolor': 'Sorghum' };
const SEASONS = { summer: 'Summer (1st crop)', safrinha: 'Safrinha (2nd crop)', year: 'Whole year' };
const MODEL_LABELS = { auto: 'Automatic (compare and choose)', linear1: 'Linear (NDVI area only)', linear: 'Linear regression', ridge: 'Ridge regression', pls: 'PLS (1 component)',
    elastic_net: 'Elastic net', lasso: 'Lasso', gam: 'GAM (smooth)', mixed: 'Mixed model (location-year effect)', mars: 'MARS', random_forest: 'Random forest', svm: 'SVM regression' };
const PREDICTOR_NAMES = { ndvi_auc: 'NDVI area under the season curve', ndvi_max: 'NDVI peak', ndre_max: 'NDRE (red-edge) peak', peak_day: 'Day of the NDVI peak',
    trial: 'Source: trials vs regional statistics (level shift)' };
// setting: [ label, default, min, max, step, help ]
const SETTINGS = {
    samples_per_region: ['Sample squares per municipality', 3, 1, 10, 1, 'Where the maize of each municipality is looked for. More squares: closer to the municipality\'s average, longer run.'],
    sample_size_m: ['Sample square size (m)', 2000, 500, 5000, 100, 'Side of each square.'],
    min_crop_ha: ['Least maize found (ha)', 2, 0.5, 100, 0.5, 'A municipality-season with less maize in its squares is left out.'],
    location_field_m: ['Square at a location point (m)', 200, 50, 1000, 10, 'A trial with no field of its own is placed by a square of this size around its location\'s coordinates.'],
    location_min_peak: ['Crop at a location point: NDVI peak at least', 0.6, 0.3, 0.9, 0.05, 'Below it, the location\'s coordinates are taken as not on a field (town, water) and the trial is left out.'],
    season_days: ['Trial season without harvest date (days)', 150, 60, 365, 5, 'Planting date + this many days, when a trial has no harvest date.'],
    min_scene_clear: ['Clear share to read a date (%)', 10, 0, 90, 5, 'A date is skipped when less of the field (or sample square) than this is clear of cloud, cloud shadow, cirrus and snow (Sentinel-2 scene classification).'],
    min_field_clear: ['Clear share for a value (%)', 50, 10, 100, 5, 'On a date that is read, the NDVI of a field (or of the maize found in a square) counts only when at least this much of it is clear.'],
    min_dates: ['Least clear dates in a season', 4, 1, 30, 1, 'An item with fewer clear dates in its season is left out.'],
    min_fields: ['Least items of known yield', 8, 5, 100, 1, 'Municipality-seasons and trials usable after the checks.'],
};

const T = {
    step: 1, crops: [], crop: '', useIbge: true, useDataset: false,
    providers: [], provider: '', units: [], unitsPending: '', ufs: new Set(), years: new Set(), regions: null, regionsKey: '', regionsLoading: false, regionsError: '', picked: new Set(), cropName: '',
    datasets: null, dsId: '', dsInfo: {}, dsTrait: '', outliers: '', settings: {}, model: 'auto', name: '',
    saveNote: '',
    periods: {},            // image periods changed on the page: "trial:location id|year" / "region:season|year" -> { start, end }           // what saving a drawn field with its trials did
    drawn: {},              // fields drawn on this page: "location id|year" -> ring [[lon, lat], ...] (trials without a field of their own)
    allowShared: false,     // train anyway with trials that share one location point
    job: { runId: null, status: null }, runs: null,
    auto: null,    // the automatic training going on: { on, stop }
    plan: null,    // the images found before training: { key, loading, error, items, skipped, done, total }
};
const thisYear = new Date().getFullYear();
const YEARS = []; for (let y = thisYear - 1; y >= 2018; y--) YEARS.push(y);

/** An answer that is not JSON, in words. */
const serverError = code => (code === 404 ? 'this part is not running on the server yet: Breedbase was updated and needs a restart'
    : code === 502 || code === 503 || code === 504 ? 'the server is busy or restarting, try again in a minute' : `the server had a problem (${code})`);

async function getJSON(path, params) {
    const res = await fetch(`${API}/${path}?` + new URLSearchParams(params || {}).toString(), { credentials: 'same-origin', headers: { Accept: 'application/json' } });
    let data;
    try { data = await res.json(); } catch (e) { throw new Error(serverError(res.status)); }
    if (data.error) throw new Error(data.error);
    return data;
}

async function postJSON(path, params) {
    const res = await fetch(`${API}/${path}`, {
        method: 'POST', credentials: 'same-origin',
        headers: { Accept: 'application/json', 'Content-Type': 'application/x-www-form-urlencoded' },
        body: new URLSearchParams(params || {}).toString(),
    });
    let data;
    try { data = await res.json(); } catch (e) { throw new Error(serverError(res.status)); }
    if (data.error) throw new Error(data.error);
    return data;
}

const isMaize = () => /^Zea mays\b/.test(T.crop);
const cropLabel = () => COMMON[T.crop] || T.crop || 'the crop';
const setting = k => (k in T.settings ? T.settings[k] : SETTINGS[k][1]);
const regionKey = r => `${r.code}|${r.year}|${r.season}`;
const prov = () => T.providers.find(p => p.id === T.provider) || { label: 'regional statistics', level: 'region', unit_label: 'Region', units_max: 6 };
const levelPlural = () => ({ municipality: 'municipalities', county: 'counties', country: 'countries' }[prov().level] || `${prov().level}s`);

/* ---------- steps ---------- */

/** What step 1 still lacks: the texts of its unmet checklist items (empty when complete). */
function step1Missing() {
    return readiness().filter(r => !r.ok && /step 1|Choose the crop|Dataset|trait|Outliers|Regional/.test(r.text)).map(r => r.text.replace(/ \(step 1\)/, ''));
}

function goStep(n, force) {
    // settings and training only once the training data (step 1) are complete (an earlier training opens anyway)
    if (n > 1 && !force && step1Missing().length) { n = 1; renderStep1Nav(true); }
    if (DR.key && n !== T.step) stopDrawing();
    T.step = n;
    $('.sat-pane').hide();
    $(`.sat-pane[data-step="${n}"]`).show();
    renderStepper();
    if (n === 3 && (!T.plan || (!T.plan.loading && T.plan.key !== planKey()))) searchImages();
    if (n === 3) renderView();
    if (n === 4) renderReady();
    window.scrollTo(0, 0);
}

function renderStepper() {
    $('#tr_stepper li').each(function () {
        const n = +$(this).data('step');
        $(this).toggleClass('active', n === T.step).toggleClass('done', n < T.step || (n === 4 && T.job.status === 'done'));
    });
    $('#tr_badge').text(T.crop ? cropLabel() : 'no crop chosen');
}

/* ---------- 1 training data ---------- */

function renderCrops() {
    $('#tr_crop').html('<option value="">Choose the crop</option>' + T.crops.map(c => `<option value="${esc(c.species)}"${c.species === T.crop ? ' selected' : ''}>${esc(COMMON[c.species] ? `${COMMON[c.species]} (${c.species})` : c.species)}</option>`).join(''));
    $('#tr_auto_crop').html($('#tr_crop').html()).val(T.crop);
}

function renderSources() {
    if (!isMaize() && T.useIbge) T.useIbge = false;
    // one source, or both (combined with the source as a model term)
    const cur = T.useIbge && T.useDataset ? 'both' : T.useIbge ? 'ibge' : T.useDataset ? 'dataset' : '';
    $('#tr_sources .sat-option').each(function () {
        const k = $(this).data('v');
        const on = k === cur;
        const off = (k === 'ibge' || k === 'both') && !isMaize();
        $(this).toggleClass('on', on).toggleClass('disabled', off).find('input').prop('checked', on).prop('disabled', off);
    });
    $('#tr_src_name').text(T.providers.length ? `(${T.providers.filter(p => p.available).map(p => p.label).join(', ')})` : '');
    $('#tr_ibge_text').html(isMaize()
        ? `The published yield of each ${esc(prov().level)}, year and season (${esc(T.providers.filter(p => p.available).map(p => p.label).join(', ') || 'the site\'s sources')}). The run finds the maize inside each region with the stored maize curve and learns the yield from its season curve. No trial needed.`
        : `Needs the crop's stored season curve to find it inside the regions: only maize has one${T.crop ? ` (not ${esc(cropLabel())})` : ''}.`);
    $('#tr_both_box').toggle(cur === 'both');
    $('#tr_ibge_box').toggle(T.useIbge);
    $('#tr_ds_box').toggle(T.useDataset);
    if (T.useIbge) renderIbge();
    if (T.useDataset) renderDataset();
    renderStepper();
}

function renderIbge() {
    const P = prov();
    const avail = T.providers.filter(p => p.available);
    $('#tr_provider_box').toggle(T.providers.length > 1);
    segs('#tr_provider', T.providers.map(p => [p.id, p.label + (p.available ? '' : ' (not set up)')]), T.provider);
    $('#tr_regions_title').text(`Regional statistics: ${levelPlural()} (${P.label})`);
    $('#tr_units_label').text(`${P.unit_label === 'State' ? 'States' : 'Countries'} (up to ${P.units_max})`);
    $('#tr_provider_note').html((T.provider === 'fao'
        ? '<div class="sat-warn"><b>FAOSTAT is national:</b> one yield per country and year, the average of the whole country. A model learns little from it inside one country; it needs several countries or many years. Sample squares are drawn anywhere in the country, where the maize is often sparse: raise the number of squares in the settings.</div>' : '')
        + (T.unitsPending ? `<div class="sat-small sat-muted">${esc(T.unitsPending)} <a href="#" id="tr_units_retry">Try again</a></div>` : '')
        + (avail.length ? '' : '<div class="sat-warn">No source of regional statistics is available on this site.</div>'));
    $('#tr_states').html(T.units.map(s => `<button type="button" class="sat-seg${T.ufs.has(String(s.code)) ? ' on' : ''}" data-uf="${esc(s.code)}" title="${esc(s.name)}">${esc(T.units.length > 40 ? s.name : s.uf)}</button>`).join(''));
    $('#tr_years').html(YEARS.map(y => `<button type="button" class="sat-seg${T.years.has(y) ? ' on' : ''}" data-year="${y}">${y}</button>`).join(''));
    const key = [T.provider, [...T.ufs].sort().join(','), [...T.years].sort().join(','), T.crop].join('|');
    const stale = T.regions && T.regionsKey !== key;
    $('#tr_regions_load').prop('disabled', !T.ufs.size || !T.years.size || T.regionsLoading)
        .text(T.regionsLoading ? `Reading ${P.label}…` : stale ? `Show the ${levelPlural()} again (changed)` : `Show the ${levelPlural()}`);
    renderRegions();
}

/** The units (states, countries) of a source; the first time a large source is downloaded in the background. */
function applyUnits(r) {
    T.providers = r.providers || T.providers;
    T.provider = r.provider || T.provider;
    T.unitsPending = r.pending ? r.message : '';
    T.units = r.units || [];
    const ok = new Set(T.units.map(u => String(u.code)));
    T.ufs = new Set([...T.ufs].filter(c => ok.has(c)));
}

async function loadUnits(p) {
    T.provider = p; T.regions = null; T.picked = new Set(); T.units = []; T.unitsPending = 'Loading…';
    renderIbge();
    try { applyUnits(await getJSON('train_regions', { provider: p })); }
    catch (err) { T.unitsPending = err.message; }
    renderSources(); renderReady();
}

function segs(sel, items, current) {
    $(sel).html(items.map(([v, l]) => `<button type="button" class="sat-seg${v === current ? ' on' : ''}" data-v="${esc(v)}">${esc(l)}</button>`).join(''));
}

async function loadRegions() {
    T.regionsLoading = true; T.regionsError = '';
    renderIbge();
    const key = [T.provider, [...T.ufs].sort().join(','), [...T.years].sort().join(','), T.crop].join('|');
    try {
        const r = await getJSON('train_regions', { provider: T.provider, species: T.crop, units: [...T.ufs].join(','), years: [...T.years].join(',') });
        if (r.pending) throw new Error(r.message);
        T.regions = r.rows; T.regionsKey = key; T.regionsMeta = r;
        const keep = new Set(T.regions.map(regionKey));
        T.picked = new Set([...T.picked].filter(k => keep.has(k)));
        if (!T.picked.size) T.regions.slice(0, 12).forEach(x => T.picked.add(regionKey(x)));
    } catch (err) { T.regionsError = err.message; }
    T.regionsLoading = false;
    renderIbge();
    renderReady();
}

/** Minutes the server needs to read the images of the regions chosen. */
const regionMinutes = () => (T.useIbge ? Math.round(T.picked.size * setting('samples_per_region') * 1.6 * Math.pow(setting('sample_size_m') / 2000, 2)) : 0);
const durationText = m => (m < 60 ? `${m} min` : `${(m / 60).toFixed(1)} h`);

function renderRegions() {
    const box = $('#tr_regions');
    if (T.regionsError) { box.html(`<div class="sat-small text-danger">${esc(T.regionsError)}</div>`); return; }
    if (!T.regions) { box.html('<div class="sat-small sat-muted">Choose states and years, then show their municipalities.</div>'); return; }
    if (!T.regions.length) { box.html(`<div class="sat-small sat-muted">${esc(prov().label)} has no ${esc(cropLabel())} yield for these choices and years.</div>`); return; }
    const n = T.picked.size;
    const minutes = regionMinutes();
    let h = `<div class="sat-inline-row" style="margin:6px 0"><span class="sat-small"><b>${n}</b> of ${T.regions.length} ${esc(prov().level)}-seasons chosen${n ? ` · about ${durationText(minutes)} of images to read` : ''}</span>`
        + '<span class="sat-segs">' + [[10, 'Top 10'], [20, 'Top 20'], [40, 'Top 40'], [0, 'None']].map(([k, l]) => `<button type="button" class="sat-seg tr-top" data-n="${k}">${l}</button>`).join('') + '</span></div>'
        + '<div class="sat-help">Sorted by how much of the region is planted with the crop (when the source gives the area): the maize of a region where it covers a large share is easy to find, and the published yield is mostly that maize.'
        + (T.regionsMeta && T.regionsMeta.seasons ? ' The yield is published per season, so each season is learnt with its own yield.' : ' The source gives no season: the summer (main) season of its hemisphere is assumed.') + '</div>';
    h += `<div style="max-height:340px;overflow:auto;margin-top:6px"><table class="sat-mini-table"><thead><tr><th></th><th>${esc(prov().level.charAt(0).toUpperCase() + prov().level.slice(1))}</th><th>Season</th><th class="num">Year</th><th class="num">Planted ha</th><th class="num">Share of the area</th><th class="num">Yield kg/ha</th></tr></thead><tbody>`
        + T.regions.map(r => {
            const k = regionKey(r);
            return `<tr><td><input type="checkbox" class="tr-region" data-k="${esc(k)}"${T.picked.has(k) ? ' checked' : ''} aria-label="Use ${esc(r.name)} ${esc(r.season)} ${r.year}" /></td>`
                + `<td>${esc(r.name)}</td><td title="sown ${esc((r.sow || []).join(' to '))}">${esc(r.season_label || SEASONS[r.season] || r.season)}</td><td class="num">${r.year}</td><td class="num">${fmt(r.planted_ha, 0)}</td>`
                + `<td class="num">${r.share !== null && r.share !== undefined ? `${fmt(100 * r.share, 1)}%` : ''}</td><td class="num">${fmt(r.yield, 0)}</td></tr>`;
        }).join('') + '</tbody></table></div>';
    if (T.regionsMeta) h += `<div class="sat-help" style="margin-top:4px">Source: <a href="${esc(T.regionsMeta.url)}" target="_blank" rel="noopener">${esc(T.regionsMeta.citation)}</a>. The yield is the region's average over all its fields of the crop.</div>`;
    box.html(h);
}

function renderDataset() {
    if (T.datasets === null) { T.datasets = []; getJSON('datasets').then(r => { T.datasets = r.datasets; renderDataset(); }).catch(() => {}); }
    const info = T.dsId ? T.dsInfo[T.dsId] : null;
    if (T.dsId && info === undefined) {
        T.dsInfo[T.dsId] = null;
        getJSON('dataset_info', { dataset_id: T.dsId, fields: 1 })
            .then(r => { T.dsInfo[T.dsId] = r; if (r.traits.length === 1) T.dsTrait = String(r.traits[0].id); renderDataset(); renderReady(); })
            .catch(err => { T.dsInfo[T.dsId] = { error: err.message }; renderDataset(); });
    }
    let h = '<div class="sat-inline-row" style="margin-top:0"><div><label class="sat-label" for="tr_ds" style="margin-top:0">Dataset</label>'
        + `<select id="tr_ds" class="form-control input-sm" style="min-width:300px"><option value="">Choose a dataset</option>`
        + (T.dsInfo.auto ? `<option value="auto"${T.dsId === 'auto' ? ' selected' : ''}>Chosen by Breedbase (${T.dsInfo.auto.trials.length} trials)</option>` : '')
        + (T.datasets || []).map(d => `<option value="${d.id}"${String(T.dsId) === String(d.id) ? ' selected' : ''}>${esc(d.name)}${d.mine ? '' : ` (${esc(d.owner || 'public')})`}</option>`).join('')
        + '</select></div><div class="sat-small" style="align-self:flex-end;padding-bottom:4px"><a href="/breeders/search" target="_blank" rel="noopener">Create a dataset in the Search Wizard</a> (trials of the crop + the trait; at least 8 trials)</div></div>';
    if (T.dsId) {
        if (!info) h += '<div class="sat-small sat-muted" style="margin-top:6px">Reading the dataset…</div>';
        else if (info.error) h += `<div class="sat-small text-danger" style="margin-top:6px">${esc(info.error)}</div>`;
        else {
            h += `<div class="sat-small" style="margin-top:6px">${info.trials.length} trial${info.trials.length === 1 ? '' : 's'}, ${info.traits.length} trait${info.traits.length === 1 ? '' : 's'}`
                + (info.ok ? ' <span class="text-success">· usable</span>' : ` <span class="text-danger">· not usable: ${esc(info.problems.join('; '))}</span>`) + '</div>';
            if (info.traits.length) {
                h += '<div style="margin-top:6px"><label class="sat-label" for="tr_ds_trait" style="margin-top:0">Trait to train on</label>'
                    + `<select id="tr_ds_trait" class="form-control input-sm" style="min-width:320px"><option value="">Choose the trait</option>${info.traits.map(t => `<option value="${t.id}"${String(T.dsTrait) === String(t.id) ? ' selected' : ''}>${esc(traitName(t.name))}</option>`).join('')}</select></div>`;
            }
            h += outlierBox(info);
            h += fieldWarning(info.fields || []);
        }
    }
    $('#tr_ds_box').html(h);
}

/** Trials of the dataset validated for the chosen trait (Phenotype Quality Control): { all, n, validated, notValidated } */
function validation(info) {
    const trait = traitName((info.traits.find(t => String(t.id) === String(T.dsTrait)) || {}).name);
    const fields = info.fields || [];
    const ok = fields.filter(f => (f.validated || []).includes(trait));
    return { trait, n: fields.length, validated: ok.length, notValidated: fields.filter(f => !(f.validated || []).includes(trait)) };
}

/** Outliers of the trait: removing them needs every trial validated in Phenotype Quality Control;
 *  otherwise validate them there, or continue with the values as they are. */
function outlierBox(info) {
    if (!T.dsTrait || !info.fields) return '';
    const v = validation(info);
    const all = v.n > 0 && !v.notValidated.length;
    if (!all && T.outliers === 'remove') T.outliers = '';
    if (all && !T.outliers) T.outliers = 'remove';
    const radio = (val, label, off) => `<label class="sat-small" style="display:block;font-weight:normal${off ? ';opacity:.55' : ''}"><input type="radio" name="tr_outliers" value="${val}"${T.outliers === val ? ' checked' : ''}${off ? ' disabled' : ''} /> ${label}</label>`;
    let h = '<div class="sat-label" style="margin-top:10px">Outliers</div>'
        + `<div class="${all ? 'sat-small' : 'sat-warn'}">${all
            ? `<span class="text-success">✓ All ${v.n} trials are validated for ${esc(v.trait)} in Phenotype Quality Control.</span>`
            : `<b>${v.notValidated.length} of ${v.n} trial${v.n === 1 ? '' : 's'} ${v.notValidated.length === 1 ? 'is' : 'are'} not validated for ${esc(v.trait)}</b> in Phenotype Quality Control, so the outliers cannot be removed yet.`}`
        + '<div style="margin-top:6px">'
        + radio('remove', `<b>Remove outliers</b>: the values marked as outliers in Phenotype Quality Control${info.outliers ? ` and the ${info.outliers} stored with the dataset` : ''}${all ? '' : ' (needs every trial validated)'}`, !all)
        + `<div class="sat-small" style="margin:2px 0 4px 20px"><a href="/tools/qualitycontrol" target="_blank" rel="noopener">Open Phenotype Quality Control</a> to validate the trials${all ? '' : `: ${v.notValidated.slice(0, 6).map(f => esc(f.name)).join(', ')}${v.notValidated.length > 6 ? ', …' : ''}`}; then choose the dataset again here.</div>`
        + radio('keep', '<b>Continue as it is</b>: every value of the trait is used')
        + '</div></div>';
    return h;
}

/** Trials without plot GPS, by location and season year: placed only by the location's point, or with a field saved with them.
 *  [{ key, loc, year, trials, loose (at the point), saved (with a saved field), ring (a saved field) }] */
function pointGroups(fields) {
    const g = {};
    fields.filter(f => (f.field === 'location' || f.field === 'drawn') && f.location && f.year).forEach(f => {
        const key = `${f.location.id}|${f.year}`;
        const o = g[key] = g[key] || { key, loc: f.location, year: f.year, trials: [], loose: [], saved: [], ring: null };
        o.trials.push(f);
        if (f.field === 'drawn') { o.saved.push(f); o.ring = o.ring || f.ring; } else o.loose.push(f);
    });
    // a group of trials that each have their own field drawn (and none at the point) is not a location-year field: left alone
    return Object.values(g).filter(o => o.loose.length || o.saved.length > 1 || T.drawn[o.key]).sort((x, y) => x.loc.name.localeCompare(y.loc.name) || x.year - y.year);
}

/** Location points still shared by several trials (no field drawn for their location-year): [{ loc, n }] */
function sharedPoints(fields) {
    const by = {};
    fields.filter(f => f.field === 'location' && f.location && !T.drawn[`${f.location.id}|${f.year}`])
        .forEach(f => { by[f.location.id] = by[f.location.id] || { loc: f.location, n: 0 }; by[f.location.id].n++; });
    return Object.values(by).filter(x => x.n > 1);
}

const ringHa = r => {
    if (!r || r.length < 3) return 0;
    const lat0 = r.reduce((a, p) => a + p[1], 0) / r.length, kx = 111320 * Math.cos(lat0 * Math.PI / 180), ky = 110574;
    let A = 0;
    for (let i = 0, j = r.length - 1; i < r.length; j = i++) A += (r[j][0] * kx) * (r[i][1] * ky) - (r[i][0] * kx) * (r[j][1] * ky);
    return Math.abs(A / 2) / 10000;
};

/** Where each trial's field comes from; trials placed only by their location's point, grouped by location and year, with a field to draw for each. */
function fieldWarning(fields) {
    if (!fields.length) return '';
    const by = k => fields.filter(f => f.field === k);
    const plots = by('plots'), drawn = by('drawn'), loc = by('location'), none = by('none');
    const groups = pointGroups(fields);
    const savedGroups = groups.filter(g => !g.loose.length);
    const drawnHere = groups.filter(g => T.drawn[g.key]).reduce((a, g) => a + g.trials.length, 0);
    let h = '<div class="sat-label" style="margin-top:10px">Where the trials are</div><div class="sat-small">'
        + [[plots.length, 'with plot GPS coordinates'], [drawn.length, 'with a field drawn for them'], [drawnHere, 'with a field drawn here for their location and year'],
            [loc.length - drawnHere, 'placed only by their location\'s point'], [none.length, 'with no coordinates at all (left out)']]
            .filter(([n]) => n).map(([n, l]) => `<b>${n}</b> ${l}`).join(' · ') + '</div>';
    if (!groups.length) return h + (T.saveNote ? `<div class="sat-small" style="margin-top:6px">${T.saveNote}</div>` : '');
    const shared = sharedPoints(fields);
    h += `<div class="${shared.length ? 'sat-warn' : 'sat-small'}" style="margin-top:8px">`
        + (loc.length ? `<b>${loc.length} trial${loc.length === 1 ? ' has' : 's have'} no field of ${loc.length === 1 ? 'its' : 'their'} own</b> (no plot GPS coordinates, no field drawn for the trial). `
            + `Without one, a trial is placed by a ${setting('location_field_m')} m square around its location's point, which is often the town's or the station's office, not the field where it was planted. `
            + '<b>Draw the field</b> where the trials of each location and year were planted: the images are then read there.'
            : '<b>Fields by location and year</b>: the field saved with the trials of each location and year; redraw it if it is not where they were planted.')
        + '<table class="sat-mini-table" style="margin-top:6px;background:#fff"><thead><tr><th>Location</th><th class="num">Year</th><th class="num">Trials</th><th>Point</th><th>Field read</th><th></th></tr></thead><tbody>'
        + groups.map(g => {
            const d = T.drawn[g.key] && g.loose.length ? T.drawn[g.key] : null;
            const fieldTxt = d ? `<span class="text-success">✓ drawn here (${fmt(ringHa(d), 1)} ha)</span>`
                : !g.loose.length ? `<span class="text-success">✓ saved with the trial${g.saved.length === 1 ? '' : 's'}${g.ring ? ` (${fmt(ringHa(g.ring), 1)} ha)` : ''}</span>`
                : `<span class="text-warning">${setting('location_field_m')} m square at the point${g.saved.length ? ` (${g.saved.length} other${g.saved.length === 1 ? ' has' : 's have'} a saved field)` : ''}</span>`;
            const has = d || !g.loose.length;
            return `<tr><td>${esc(g.loc.name)}${g.loc.trials > 5 ? `<div class="sat-small sat-muted">${g.loc.trials} trials in the database on this location</div>` : ''}</td><td class="num">${g.year}</td>`
                + `<td class="num" title="${esc(g.trials.map(t => t.name).join(', '))}">${g.trials.length}</td><td class="sat-small">${fmt(g.loc.lat, 5)}, ${fmt(g.loc.lon, 5)}</td>`
                + `<td class="sat-small">${fieldTxt}</td>`
                + `<td style="white-space:nowrap"><button type="button" class="btn btn-${has ? 'default' : 'primary'} btn-xs tr-draw" data-k="${esc(g.key)}">${has ? 'Redraw' : 'Draw the field'}</button>${d ? ` <button type="button" class="btn btn-link btn-xs tr-undraw" data-k="${esc(g.key)}">remove</button>` : ''}</td></tr>`;
        }).join('') + '</tbody></table>';
    if (T.saveNote) h += `<div class="sat-small" style="margin-top:6px">${T.saveNote}</div>`;
    if (shared.length) {
        h += `<div style="margin-top:8px"><b class="text-danger">${shared.map(x => `${x.n} trials share one point (${esc(x.loc.name)})`).join('; ')}:</b> they would all read the same pixels, `
            + 'so their different yields could not be told apart by the satellite and the model would learn nothing from them. Draw their fields above, or:</div>'
            + `<label class="sat-small" style="font-weight:normal;margin-top:4px"><input type="checkbox" id="tr_allow_shared"${T.allowShared ? ' checked' : ''} /> Train with them as they are (I know they read the same pixels)</label>`;
    }
    h += '<div class="sat-small" style="margin-top:6px">A field drawn here is <b>saved with each trial of that location and year</b> (when you are a curator, or a submitter in the trial\'s breeding program): it becomes the trial\'s own field, used by later trainings and on the <a href="/breeders/satellite" target="_blank" rel="noopener">satellite page</a> (step 2, A trial), where it can be changed or removed.</div></div>';
    return h;
}

/* ---------- the image period of each group ---------- */

const minDate = ds => ds.filter(Boolean).sort()[0];
const maxDate = ds => ds.filter(Boolean).sort().slice(-1)[0];
const spanDays = (a, b) => (Date.parse(b) - Date.parse(a)) / 86400000;

/** Groups whose image period can be chosen: [{ key, label, kind, n, def: { start, end }, note }] */
function periodGroups() {
    const out = [];
    if (T.useIbge && T.regions) {
        const g = {};
        T.regions.filter(r => T.picked.has(regionKey(r)) && (r.sow || []).length === 2).forEach(r => {
            const key = `region:${r.season}|${r.year}`;
            const o = g[key] = g[key] || { key, kind: 'region', label: `${r.season_label || SEASONS[r.season] || r.season} ${r.year}`, n: 0, sowA: [], sowB: [] };
            o.n++; o.sowA.push(r.sow[0]); o.sowB.push(r.sow[1]);
        });
        Object.values(g).forEach(o => {
            const a = minDate(o.sowA), b = maxDate(o.sowB);
            out.push({ ...o, def: { start: addDays(a, -30), end: [addDays(b, 200), today()].sort()[0] }, note: `${o.n} ${levelPlural()} · sown ${a} to ${b}` });
        });
    }
    if (T.useDataset) {
        const info = T.dsInfo[T.dsId];
        const g = {};
        ((info && info.fields) || []).filter(f => f.planting && f.location && f.field !== 'none').forEach(f => {
            const key = `trial:${f.location.id}|${f.planting.slice(0, 4)}`;
            const o = g[key] = g[key] || { key, kind: 'trial', label: `${f.location.name}, ${f.planting.slice(0, 4)}`, n: 0, plant: [], harv: [], noHarvest: 0 };
            o.n++; o.plant.push(f.planting);
            if (f.harvest && f.harvest > f.planting) o.harv.push(f.harvest); else { o.noHarvest++; o.harv.push(addDays(f.planting, setting('season_days'))); }
        });
        Object.values(g).forEach(o => {
            const a = minDate(o.plant), b = maxDate(o.harv);
            out.push({ ...o, def: { start: addDays(a, -10), end: b },
                note: `${o.n} trial${o.n === 1 ? '' : 's'} · planted ${a === maxDate(o.plant) ? a : `${a} to ${maxDate(o.plant)}`}${o.noHarvest ? ` · ${o.noHarvest} without harvest date (planting + ${setting('season_days')} days)` : ' · harvest dates recorded'}` });
        });
    }
    return out.sort((x, y) => x.kind.localeCompare(y.kind) || x.label.localeCompare(y.label));
}

/** The period of a group: the one chosen, else its default; with what is wrong with it. */
/** A typed date as YYYY-MM-DD (also accepts 2025/2/1, 2025.02.01, 20250201), or null when it is not a real date. */
function parseDate(v) {
    const t = String(v || '').trim();
    const m = t.match(/^(\d{4})[-/.](\d{1,2})[-/.](\d{1,2})$/) || t.match(/^(\d{4})(\d\d)(\d\d)$/);
    if (!m) return null;
    const [y, mo, d] = [+m[1], +m[2], +m[3]];
    const dt = new Date(Date.UTC(y, mo - 1, d));
    if (dt.getUTCFullYear() !== y || dt.getUTCMonth() !== mo - 1 || dt.getUTCDate() !== d) return null;
    return dt.toISOString().slice(0, 10);
}

function periodOf(g) {
    const p = T.periods[g.key] || g.def;
    let error = '', warn = '';
    if (!parseDate(p.start) || !parseDate(p.end)) error = `${!parseDate(p.start) ? '"from"' : '"to"'} is not a date: write it as YYYY-MM-DD (e.g. 2025-02-01)`;
    else if (p.end <= p.start) error = 'ends before it starts';
    else if (p.start < '2017-01-01') error = 'Sentinel-2 images start in 2017';
    else if (spanDays(p.start, p.end) > 730) error = 'longer than 2 years';
    else if (g.kind === 'trial' && g.plant && (p.end < minDate(g.plant) || p.start > maxDate(g.plant))) warn = `does not include the planting dates (${minDate(g.plant)} to ${maxDate(g.plant)})`;
    return { ...p, error, warn, changed: !!T.periods[g.key] };
}

function renderPeriods() {
    const gs = periodGroups();
    $('#tr_period_card').toggle(gs.length > 0);
    if (!gs.length) return;
    // the inputs keep the focus while typing: only the rows' notes are redrawn when the table is already there
    const sig = gs.map(g => g.key).join(',');
    const box = $('#tr_periods');
    if (box.data('sig') === sig && box.find(':focus').length) { gs.forEach(g => updatePeriodRow(g)); return; }
    box.data('sig', sig).html('<table class="sat-mini-table"><thead><tr><th>Group</th><th>Items</th><th>Images from</th><th>to</th><th class="num">Days</th><th></th></tr></thead><tbody>'
        + gs.map(g => {
            const p = periodOf(g);
            return `<tr data-k="${esc(g.key)}"><td><b>${esc(g.label)}</b><div class="sat-small sat-muted">${g.kind === 'region' ? 'regional statistics' : 'trials'}</div></td><td class="sat-small">${esc(g.note)}</td>`
                + ['start', 'end'].map(w => `<td><input type="text" class="form-control input-sm tr-per" data-k="${esc(g.key)}" data-w="${w}" value="${esc(p[w])}" placeholder="YYYY-MM-DD" maxlength="10" inputmode="numeric" autocomplete="off" spellcheck="false" style="width:118px;font-variant-numeric:tabular-nums" aria-label="Images ${w === 'start' ? 'from' : 'to'} (YYYY-MM-DD)" /></td>`).join('')
                + `<td class="num tr-per-days"></td><td class="sat-small tr-per-note" style="white-space:nowrap"></td></tr>`;
        }).join('') + '</tbody></table>'
        + (gs.some(g => g.kind === 'region') ? '<div class="sat-help">Regional statistics: the maize is still looked for as sown within the season\'s sowing window; the period only sets which images are read (it should cover sowing to harvest).</div>' : '')
        + '<div class="sat-help">Dates as YYYY-MM-DD (year-month-day), e.g. 2025-02-01.</div>'
        + (gs.some(g => g.kind === 'trial') ? '<div class="sat-help">Trials: a period set here is used for every trial of that location and year, instead of its own planting and harvest dates.</div>' : ''));
    gs.forEach(g => updatePeriodRow(g));
}

function updatePeriodRow(g) {
    const p = periodOf(g), row = $(`#tr_periods tr[data-k="${CSS.escape(g.key)}"]`);
    row.find('.tr-per-days').text(p.error ? '' : Math.round(spanDays(p.start, p.end)));
    row.find('.tr-per').each(function () { $(this).css('border-color', parseDate(p[$(this).data('w')]) ? '' : '#dc2626'); });
    row.find('.tr-per-note').html(p.error ? `<span class="text-danger" style="white-space:normal">${esc(p.error)}</span>` : (p.warn ? `<span class="text-warning" style="white-space:normal">⚠ ${esc(p.warn)}</span><br>` : '') + (p.changed ? `changed · <a href="#" class="tr-per-reset" data-k="${esc(g.key)}">back to ${esc(g.def.start)} – ${esc(g.def.end)}</a>` : '<span class="sat-muted">from the dates</span>'));
}

/* ---------- maps: satellite basemap, drawing a field ---------- */

const MAPS = {};   // container id -> { map, layers }
const DR = { key: null, pts: [], mapId: null };   // the field being drawn: "location id|year", corners [lon, lat]

function ensureMap(id) {
    let m = MAPS[id];
    if (!m) {
        const map = L.map(id, { scrollWheelZoom: false, zoomSnap: 0.25, zoomDelta: 0.5 }).setView([0, 0], 2);
        L.tileLayer('https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}', { maxZoom: 19, attribution: 'Imagery &copy; Esri, Maxar, Earthstar Geographics' }).addTo(map);
        m = MAPS[id] = { map, layers: L.layerGroup().addTo(map), opts: null };
        map.on('click', ev => { if (DR.key && DR.mapId === id) { DR.pts.push([ev.latlng.lng, ev.latlng.lat]); paintMap(id); renderDrawTools(); } });
        map.on('dblclick', () => { if (DR.key && DR.mapId === id && DR.pts.length >= 3) finishDrawing(); });
    }
    setTimeout(() => m.map.invalidateSize(), 0);
    return m;
}

/** opts: { point: { lat, lon, label }, square: ring, rings: [{ ring, color, label }], fit } */
function paintMap(id, opts) {
    const m = ensureMap(id);
    if (opts) m.opts = opts;
    const drawingHere = !!(DR.key && DR.mapId === id);
    // while drawing only the new field is shown: the old square, the old field and the point are hidden
    const o = drawingHere ? {} : (m.opts || {});
    m.layers.clearLayers();
    const ll = r => r.map(p => [p[1], p[0]]);
    if (o.square) L.polygon(ll(o.square), { color: '#f97316', weight: 2, dashArray: '5 4', fill: false }).bindTooltip(`${setting('location_field_m')} m square read when no field is drawn`).addTo(m.layers);
    (o.rings || []).forEach(r => { const pg = L.polygon(ll(r.ring), { color: r.color || '#facc15', weight: 2, fillOpacity: 0.12 }).addTo(m.layers); if (r.label) pg.bindTooltip(esc(r.label)); });
    if (o.point) L.circleMarker([o.point.lat, o.point.lon], { radius: 6, color: '#fff', weight: 2, fillColor: '#dc2626', fillOpacity: 1 }).bindTooltip(esc(o.point.label || 'location point')).addTo(m.layers);
    if (DR.key && DR.mapId === id && DR.pts.length) {
        const p = ll(DR.pts);
        if (p.length > 1) L.polyline(p.concat(p.length > 2 ? [p[0]] : []), { color: '#22d3ee', weight: 2, dashArray: p.length > 2 ? null : '4 3' }).addTo(m.layers);
        p.forEach(q => L.circleMarker(q, { radius: 4, color: '#fff', weight: 1, fillColor: '#22d3ee', fillOpacity: 1 }).addTo(m.layers));
    }
    $(`#${id}`).toggleClass('tr-drawing', !!(DR.key && DR.mapId === id));
    if (opts && opts.fit) {
        const f = m.opts || {};
        const pts = [].concat(f.square || [], ...(f.rings || []).map(r => r.ring), f.point ? [[f.point.lon, f.point.lat]] : []);
        if (pts.length) m.map.fitBounds(L.latLngBounds(pts.map(p => [p[1], p[0]])).pad(0.6), { maxZoom: 17 });
    }
}

/** The location-year group of a key, from the dataset's trials. */
function groupOf(key) {
    const info = T.dsInfo[T.dsId] || {};
    return pointGroups(info.fields || []).find(g => g.key === key);
}
const squareAt = (lon, lat, m) => { const dy = m / 2 / 110574, dx = m / 2 / (111320 * Math.cos(lat * Math.PI / 180)); return [[lon - dx, lat - dy], [lon + dx, lat - dy], [lon + dx, lat + dy], [lon - dx, lat + dy]]; };

/** Starts drawing the field of a location-year, on the step-1 card or in the Images step's viewer. */
function startDrawing(key, mapId) {
    const g = groupOf(key);
    if (!g) return;
    DR.key = key; DR.pts = []; DR.mapId = mapId;
    if (mapId === 'tr_draw_map') {
        $('#tr_draw_card').show();
        $('#tr_draw_title').text(`Draw the field: ${g.loc.name}, ${g.year}`);
        $('#tr_draw_info').html(`${g.trials.length} trial${g.trials.length === 1 ? '' : 's'} planted in ${g.year}: ${g.trials.map(t => esc(t.name)).join(', ')}. `
            + `The map opens on the location's point (${fmt(g.loc.lat, 5)}, ${fmt(g.loc.lon, 5)}); the old square is hidden while you draw, only the new field is shown. <b>Click the corners</b> of the field where these trials were planted; <b>double-click</b> or Enter to finish, Esc to cancel (the old square comes back).`);
        document.getElementById('tr_draw_card').scrollIntoView({ behavior: 'smooth', block: 'start' });
    } else $(`#${mapId}`).show();
    const others = Object.entries(T.drawn).filter(([k]) => k.startsWith(`${g.loc.id}|`) && k !== key).map(([k, r]) => ({ ring: r, color: '#a78bfa', label: `drawn for ${k.split('|')[1]}` }));
    paintMap(mapId, { point: { lat: g.loc.lat, lon: g.loc.lon, label: g.loc.name }, square: squareAt(g.loc.lon, g.loc.lat, setting('location_field_m')),
        rings: (T.drawn[key] ? [{ ring: T.drawn[key], label: 'current field' }] : g.ring ? [{ ring: g.ring, label: 'field saved with the trials' }] : []).concat(others), fit: true });
    MAPS[mapId].map.doubleClickZoom.disable();
    renderDrawTools();
}

function renderDrawTools() {
    const html = DR.key ? `<span class="sat-small"><b>${DR.pts.length}</b> corner${DR.pts.length === 1 ? '' : 's'}${DR.pts.length >= 3 ? ` · ${fmt(ringHa(DR.pts), 2)} ha` : ''}</span>`
        + `<button type="button" class="btn btn-primary btn-xs tr-draw-done"${DR.pts.length >= 3 ? '' : ' disabled'}>Finish</button>`
        + `<button type="button" class="btn btn-default btn-xs tr-draw-undo"${DR.pts.length ? '' : ' disabled'}>Remove last corner</button>`
        + '<button type="button" class="btn btn-link btn-xs tr-draw-cancel">Cancel</button>' : '';
    $('#tr_draw_tools').html(DR.mapId === 'tr_draw_map' ? html : '');
    $('#tr_view_tools').html(DR.mapId === 'tr_view_map' ? html : (T.plan && T.plan.open !== null ? viewTools() : ''));
}

function stopDrawing() {
    const id = DR.mapId;
    DR.key = null; DR.pts = []; DR.mapId = null;
    if (id && MAPS[id]) { MAPS[id].map.doubleClickZoom.enable(); paintMap(id); }
    if (id === 'tr_draw_map') $('#tr_draw_card').hide();
    renderDrawTools();
}

async function finishDrawing() {
    if (DR.pts.length < 3) return;
    if (ringHa(DR.pts) < 0.01) { alert('This field is smaller than 0.01 ha.'); return; }
    const key = DR.key, from = DR.mapId, ring = DR.pts.slice(), g = groupOf(key);
    if (g && g.saved.length && !confirm(`${g.saved.length} trial${g.saved.length === 1 ? ' of this location and year has' : 's of this location and year have'} a saved field (${g.saved.map(t => t.name).join(', ')}). Replace it with the new field?`)) return;
    T.drawn[key] = ring;
    stopDrawing();
    if (g) await saveWithTrials(g, ring);
    afterFieldChange(key, from);
}

/** Saves a field drawn for a location-year with each of its trials (as on the satellite page, step 2, A trial):
 *  from then on it is the trial's own field, here and in any analysis. Trials the user may not edit keep the field for this training only. */
async function saveWithTrials(g, ring) {
    T.saveNote = `<span class="sat-spin" aria-hidden="true"></span> Saving the field of ${esc(g.loc.name)}, ${g.year} with its ${g.trials.length} trial${g.trials.length === 1 ? '' : 's'}…`;
    renderDataset();
    const ok = [], bad = [];
    for (const t of g.trials) {
        try { await postJSON('trial_field', { trial_id: t.trial_id, ring: JSON.stringify(ring) }); ok.push(t.name); }
        catch (err) { bad.push([t.name, err.message]); }
    }
    T.saveNote = (ok.length ? `<span class="text-success">✓ The field of ${esc(g.loc.name)}, ${g.year} was saved with ${ok.length} trial${ok.length === 1 ? '' : 's'}</span>: it is now their own field, here and on the satellite page. ` : '')
        + (bad.length ? `<span class="text-danger">Not saved with ${bad.length} trial${bad.length === 1 ? '' : 's'} (${esc(bad.map(b => b[0]).join(', '))}): ${esc(bad[0][1])}</span> This training still uses the field for ${bad.length === 1 ? 'it' : 'them'}.` : '');
    // the trials' fields changed: read the dataset's trials again
    if (ok.length && T.dsId) {
        try { T.dsInfo[T.dsId] = await getJSON('dataset_info', { dataset_id: T.dsId, fields: 1 }); } catch (err) { /* keep the old */ }
    }
}

/** A field drawn or removed: step 1, the readiness, and the images of those trials (searched again, their left-out pictures cleared). */
function afterFieldChange(key, from) {
    renderDataset(); renderReady();
    if (T.plan && T.plan.items) {
        const open = T.plan.open !== null ? T.plan.items[T.plan.open].id : null;
        T.plan.items.filter(it => it.location && `${it.location.id}|${(it.planting || '').slice(0, 4)}` === key).forEach(it => { delete EX.pics[it.id]; });
        if (from === 'tr_view_map' || T.step === 3) searchImages(open);
    }
}

/* ---------- the images: where and how they are taken ---------- */

const addDays = (d, n) => { const t = new Date(`${d}T12:00:00Z`); t.setUTCDate(t.getUTCDate() + n); return t.toISOString().slice(0, 10); };
const today = () => new Date().toISOString().slice(0, 10);

/** Step 1: what the run will read, from the current choices (no server call). */
function renderImagesCard() {
    const rows = [];
    rows.push(['Satellite', 'Sentinel-2 level-2A (surface reflectance) of the European Copernicus programme, read from its public copy on AWS found through the '
        + '<a href="https://earth-search.aws.element84.com/v1" target="_blank" rel="noopener">Earth Search</a> catalogue (Element 84). '
        + 'Every pass over the place is taken (about every 5 days, images from 2017 on); from each, only the bands needed: red and near-infrared (NDVI, 10 m), red-edge 1 (NDRE, 20 m) and the scene classification (clouds). '
        + 'You do not pick the images: each item of known yield has a place and a season, and every image of that place and season is read.']);
    const where = [], when = [];
    if (T.useIbge) {
        const n = T.picked.size, q = setting('samples_per_region');
        where.push(`<b>Regional statistics</b>: ${n ? `${n} ${esc(prov().level)}-season${n === 1 ? '' : 's'} × ` : ''}${q} sample square${q === 1 ? '' : 's'} of ${fmt(setting('sample_size_m') / 1000, 1)} km, placed at random inside each ${esc(prov().level)} (the same squares every time). `
            + 'Inside a square the maize is found pixel by pixel with the stored maize curve; only its pixels make the curve paired with the published yield.');
        const ex = (T.regions || []).find(r => T.picked.has(regionKey(r)) && (r.sow || []).length === 2);
        when.push('<b>Regional statistics</b>: from 30 days before the season\'s sowing window to 200 days after its end (not past today)'
            + (ex ? `, e.g. ${esc(ex.name)} ${esc(ex.season_label || SEASONS[ex.season] || ex.season)} ${ex.year}: sown ${esc(ex.sow[0])} to ${esc(ex.sow[1])}, images ${esc(addDays(ex.sow[0], -30))} to ${esc([addDays(ex.sow[1], 200), today()].sort()[0])}` : '') + '.');
    }
    if (T.useDataset) {
        const info = T.dsId ? T.dsInfo[T.dsId] : null;
        const f = (info && info.fields) || [];
        const by = k => f.filter(x => x.field === k).length;
        where.push('<b>Trials</b>: the trial\'s field: the outline of its plot GPS coordinates, else a field drawn for it, '
            + `else a square of ${setting('location_field_m')} m around its location's coordinates (left out when no crop grows there: NDVI peak below ${setting('location_min_peak')})`
            + (f.length ? ` (${[[by('plots'), 'plot GPS'], [by('drawn'), 'drawn field'], [by('location'), 'location point'], [by('none'), 'no coordinates, left out']].filter(([k]) => k).map(([k, l]) => `${k} ${l}`).join(', ')})` : '') + '.');
        when.push(`<b>Trials</b>: from 10 days before planting to the harvest date, or to planting + ${setting('season_days')} days when the trial has none.`);
        when.push('Each group\'s dates are in the <i>Image period</i> card above, where they can be changed.');
    }
    if (where.length) rows.push(['Where', where.join('<br>')]);
    if (when.length) rows.push(['When', when.join('<br>')]);
    rows.push(['Clouds', `A date is skipped when less than ${setting('min_scene_clear')}% of the field or square is clear. On the dates read, pixels marked as cloud, cloud shadow, cirrus or snow are masked, and a value counts only when ${setting('min_field_clear')}% of the field (or of the maize found) is clear. `
        + `An item with fewer than ${setting('min_dates')} clear dates in its season is left out. <a href="#" class="tr-goto" data-to="2">Change in Settings</a>.`]);
    rows.push(['See them', '<a href="#" class="tr-goto" data-to="3">Step 3, Images</a> shows every image date of each item and its pictures, with the clouds measured over each square or field; you can leave out a picture or a whole item before training. The results show which dates were used and the curve each item gave.']);
    $('#tr_images_info').html('<table class="sat-mini-table tr-img-info"><tbody>' + rows.map(([k, v]) => `<tr><th style="width:90px;vertical-align:top">${k}</th><td class="sat-small">${v}</td></tr>`).join('') + '</tbody></table>');
}

/** The request without its name and exclusions: when it changes, the images must be searched again. */
const planKey = () => { const p = payload(); delete p.exclude; delete p.allow_shared_points; return JSON.stringify({ ...p, name: '' }); };

const CLOUD_COL = c => (c === null || c === undefined ? '#9ca3af' : c <= 20 ? '#2b7a4b' : c <= 60 ? '#d97706' : '#9ca3af');
const CLEAR_COL = c => (c === null || c === undefined ? '#d1d5db' : c >= 80 ? '#2b7a4b' : c >= setting('min_scene_clear') ? '#d97706' : '#9ca3af');
const STATUS = { used: ['#2b7a4b', 'used'], cloudy: ['#9ca3af', 'too cloudy'], excluded: ['#7c3aed', 'excluded by you'], outside: ['#e5e7eb', 'outside the image'], failed: ['#dc2626', 'could not be read'] };
// Sentinel-2 scene classification classes that are not clear ground (as the R script): no data, saturated, cloud shadow, clouds, cirrus, snow
const NOT_CLEAR = new Set([0, 1, 3, 8, 9, 10, 11]);

/** A season as a line of ticks, one per image date. pts: [{ date, color, title }] */
function dateStrip(start, end, pts, W = 280, H = 22) {
    const t0 = Date.parse(start), t1 = Date.parse(end);
    if (!isFinite(t0) || !isFinite(t1) || t1 <= t0) return '';
    const X = d => 2 + (W - 4) * (Date.parse(d) - t0) / (t1 - t0);
    let svg = `<svg width="${W}" height="${H}" viewBox="0 0 ${W} ${H}" role="img" aria-label="Image dates from ${esc(start)} to ${esc(end)}"><line x1="2" x2="${W - 2}" y1="${H - 4}" y2="${H - 4}" stroke="#d1d5db" />`;
    pts.forEach(p => { const x = X(p.date); if (x >= 0 && x <= W) svg += `<rect x="${(x - 1.5).toFixed(1)}" y="3" width="3" height="${H - 8}" rx="1" fill="${p.color}"><title>${esc(p.title)}</title></rect>`; });
    return svg + '</svg>';
}

/* ---------- 3 images ---------- */

/** The places of an item where images are read: each sample square, or the trial's field (its search box). */
function placesOf(it) {
    return it.search.map(b => {
        const lat = (b[1] + b[3]) / 2;
        const sizeM = Math.max((b[2] - b[0]) * 111320 * Math.cos(lat * Math.PI / 180), (b[3] - b[1]) * 110574);
        return { bbox: b, lon: (b[0] + b[2]) / 2, lat, sizeM, scenes: [], searched: false, error: '', clear: {}, measured: 0, measuring: false };
    });
}

/** Opening step 3: the places and seasons of the training (train_plan), then the Sentinel-2 dates of each place. */
async function searchImages(keepOpenId) {
    abortView();
    if (DR.mapId === 'tr_view_map') stopDrawing();
    const plan = { key: planKey(), loading: true, items: null, error: '', done: 0, total: 0, open: null };
    T.plan = plan;
    renderPlan();
    try {
        const r = await postJSON('train_plan', { request: JSON.stringify(payload()) });
        if (T.plan !== plan) return;
        plan.items = r.items.map(it => ({ ...it, places: placesOf(it) }));
        plan.skipped = r.skipped || [];
        const jobs = [];
        plan.items.forEach(it => it.places.forEach(pl => jobs.push([it, pl])));
        plan.total = jobs.length;
        renderPlan();
        let timer = null;
        const later = () => { if (!timer) timer = setTimeout(() => { timer = null; if (T.plan === plan) { renderPlan(); renderView(); } }, 300); };
        const worker = async () => {
            while (jobs.length && T.plan === plan) {
                const [it, pl] = jobs.shift();
                try {
                    const res = await getJSON('scenes', { west: pl.bbox[0], south: pl.bbox[1], east: pl.bbox[2], north: pl.bbox[3], start: it.start, end: it.end, sources: 'sentinel2' });
                    pl.scenes = (res.scenes || []).filter(sc => sc.source === 'sentinel2').sort((x, y) => x.date.localeCompare(y.date));
                } catch (err) { pl.error = err.message; }
                pl.searched = true; plan.done++;
                later();
            }
        };
        await Promise.all([1, 2, 3, 4].map(worker));
    } catch (err) { plan.error = err.message; }
    plan.loading = false;
    if (T.plan === plan) {
        renderPlan(); renderView(); renderReady();
        const i = keepOpenId && plan.items ? plan.items.findIndex(it => it.id === keepOpenId) : -1;
        if (i >= 0) openItem(i);
    }
}

/* what the user leaves out: whole items, and single pictures (item id -> place index -> Set of scene ids) */
const EX = { items: new Set(), pics: {} };
const picSet = (id, pi) => ((EX.pics[id] = EX.pics[id] || {})[pi] = EX.pics[id][pi] || new Set());
const nPicsOut = id => Object.values(EX.pics[id] || {}).reduce((a, s) => a + s.size, 0);
function exclusionPayload() {
    const scenes = {};
    Object.entries(EX.pics).forEach(([id, m]) => Object.entries(m).forEach(([pi, set]) => { if (set.size) (scenes[id] = scenes[id] || {})[pi] = [...set]; }));
    return { items: [...EX.items], scenes };
}

/** The dates of an item (merged over its places): date -> { cloud (tile), n } */
function itemDates(it) {
    const out = {};
    it.places.forEach(pl => pl.scenes.forEach(sc => {
        const o = out[sc.date];
        if (!o || (sc.tile_cloud ?? 101) < (o.cloud ?? 101)) out[sc.date] = { cloud: sc.tile_cloud, tile: sc.tile };
    }));
    return out;
}

function renderPlan() {
    const P = T.plan, box = $('#tr_img_list');
    const stale = P && !P.loading && P.key !== planKey();
    $('#tr_img_search').prop('disabled', !!(P && P.loading)).text(P && P.loading ? 'Searching…' : 'Search again');
    if (!P) { box.html('<div class="sat-small sat-muted">Opening this step searches the images.</div>'); return; }
    if (P.error) { box.html(`<div class="sat-small text-danger">${esc(P.error)}</div>`); return; }
    if (!P.items) { box.html('<div class="sat-small sat-muted"><span class="sat-spin" aria-hidden="true"></span> Preparing the places and seasons of the training…</div>'); return; }
    const per = P.items.map(it => Object.values(itemDates(it)));
    const all = per.flat();
    const usedItems = P.items.filter(it => !EX.items.has(it.id)).length;
    const pics = P.items.reduce((a, it) => a + nPicsOut(it.id), 0);
    let h = (stale ? '<div class="sat-warn">The training data or settings changed since this search: <a href="#" id="tr_img_again">search again</a>.</div>' : '')
        + `<div class="sat-small" style="margin-bottom:4px"><b>${usedItems}</b> of ${P.items.length} item${P.items.length === 1 ? '' : 's'} used · <b>${all.length}</b> image dates found`
        + (pics ? ` · <b>${pics}</b> picture${pics === 1 ? '' : 's'} left out by you` : '')
        + (P.loading ? ` · searching ${P.done}/${P.total}` : '') + '</div>'
        + '<div class="sat-help">Open an item to see its pictures: the clouds are measured over each sample square or field (as the training does), and you can leave out a picture or the whole item. '
        + 'The strips below show the cloud of the whole 110 km tile, from the catalogue: '
        + '<span style="color:#2b7a4b">■</span> up to 20% · <span style="color:#d97706">■</span> 20–60% · <span style="color:#9ca3af">■</span> more.</div>'
        + '<div style="max-height:380px;overflow:auto;margin-top:6px"><table class="sat-mini-table"><thead><tr><th>Use</th><th>Item</th><th>Where</th><th>Images from – to</th><th class="num">Dates</th><th>Tile cloud over the season</th><th></th></tr></thead><tbody>'
        + P.items.map((it, i) => {
            const ds = Object.entries(itemDates(it)).sort(([a], [b]) => a.localeCompare(b));
            const where = it.kind === 'region' ? `${it.places.length} square${it.places.length === 1 ? '' : 's'} in ${esc(it.site || '')}`
                : { plots: 'plot GPS', drawn: 'drawn field', drawn_here: 'field drawn here', location: `<span class="text-warning">location point${it.location ? ` (${esc(it.location.name)})` : ''}</span>` }[it.field_from] || esc(it.field_from || '');
            const pending = it.places.some(pl => !pl.searched);
            const out = EX.items.has(it.id), np = nPicsOut(it.id), err = (it.places.find(pl => pl.error) || {}).error;
            return `<tr${out ? ' class="sat-muted" style="text-decoration:line-through"' : ''}${P.open === i ? ' style="background:var(--sat-accent-soft)"' : ''}>`
                + `<td><input type="checkbox" class="tr-item-use" data-i="${i}"${out ? '' : ' checked'} aria-label="Use ${esc(it.name)}" /></td><td>${esc(it.name)}</td><td class="sat-small">${where}</td>`
                + `<td class="sat-small" title="${esc(it.kind === 'region' ? `sown ${(it.sow || []).join(' to ')}` : it.end_from || '')}">${esc(it.start)} – ${esc(it.end)}</td>`
                + `<td class="num">${pending ? '…' : ds.length}</td>`
                + `<td>${dateStrip(it.start, it.end, ds.map(([d, o]) => ({ date: d, color: CLOUD_COL(o.cloud), title: `${d}: tile ${o.tile || ''} ${o.cloud ?? '?'}% cloud` })))}${err ? `<div class="sat-small text-danger">${esc(err)}</div>` : ''}</td>`
                + `<td class="sat-small" style="white-space:nowrap">${pending ? '' : `<a href="#" class="tr-item-open" data-i="${i}">${P.open === i ? 'Shown below' : 'See the pictures'}</a>`}${np ? `<br><span style="color:#7c3aed">${np} left out</span>` : ''}</td></tr>`;
        }).join('') + '</tbody></table></div>';
    if ((P.skipped || []).length) h += `<details style="margin-top:6px"><summary class="sat-small">${P.skipped.length} left out before the images (no field, no planting date…)</summary><ul class="sat-small">${P.skipped.map(x => `<li>${esc(x)}</li>`).join('')}</ul></details>`;
    box.html(h);
}

/* ----- the pictures of one item ----- */

const V = { ctrl: null, place: 0, showAll: false, thumbs: new Map() };    // thumbs: `${item}|${place}|${scene}` -> canvas | 'loading' | Error
function abortView() { if (V.ctrl) V.ctrl.abort(); V.ctrl = null; }

/** The place's UTM centre and its field outline (trials) in the grid of a scene. */
function placeGeom(it, pl, sc) {
    const z = utmOfEpsg(sc.epsg);
    if (!z) throw new Error(`unexpected projection EPSG:${sc.epsg}`);
    const [e, n] = latLonToUtm(pl.lat, pl.lon, z.zone, z.south);
    const ring = it.kind === 'region' ? null : (it.ring || []).map(([lo, la]) => latLonToUtm(la, lo, z.zone, z.south));
    return { e, n, ring };
}
function inRing(ring, x, y) {
    let inside = false;
    for (let i = 0, j = ring.length - 1; i < ring.length; j = i++) {
        const [xi, yi] = ring[i], [xj, yj] = ring[j];
        if ((yi > y) !== (yj > y) && x < (xj - xi) * (y - yi) / (yj - yi) + xi) inside = !inside;
    }
    return inside;
}

/** Clear share (%) of a place on one date, from the scene classification (20 m, a few KB): over the field for a trial, the square for a region. */
async function measureClear(it, pl, sc, signal) {
    const g = placeGeom(it, pl, sc);
    const cog = await openCog(sc.scl, signal);
    const win = windowFor(cog, g.e, g.n, pl.sizeM);
    const r = await readWindow(cog, win.x0, win.y0, win.w, win.h, signal);
    let total = 0, clear = 0;
    for (let y = 0; y < win.h; y++) {
        for (let x = 0; x < win.w; x++) {
            if (g.ring && g.ring.length >= 3 && !inRing(g.ring, win.left + (x + 0.5) * win.res, win.top - (y + 0.5) * win.res)) continue;
            total++;
            if (!NOT_CLEAR.has(r.data[y * win.w + x])) clear++;
        }
    }
    return total ? Math.round(100 * clear / total) : 0;
}

/** True-colour picture of a place on one date (10 m), with the trial's field drawn. */
async function thumbnail(it, pl, sc, signal) {
    const g = placeGeom(it, pl, sc);
    const cog = await openCog(sc.visual, signal);
    const view = Math.max(pl.sizeM * 2.5, 500);    // some of the surroundings: the field is seen in its place
    const win = windowFor(cog, g.e, g.n, view);
    const r = await readWindow(cog, win.x0, win.y0, win.w, win.h, signal);
    const canvas = document.createElement('canvas');
    canvas.width = win.w; canvas.height = win.h;
    const ctx = canvas.getContext('2d');
    const img = ctx.createImageData(win.w, win.h);
    for (let i = 0, p = 0; i < win.w * win.h; i++, p += 3) {
        img.data[i * 4] = r.data[p]; img.data[i * 4 + 1] = r.data[p + 1]; img.data[i * 4 + 2] = r.data[p + 2];
        img.data[i * 4 + 3] = (r.data[p] || r.data[p + 1] || r.data[p + 2]) ? 255 : 0;
    }
    ctx.putImageData(img, 0, 0);
    if (g.ring && g.ring.length >= 3) {
        ctx.strokeStyle = '#facc15'; ctx.lineWidth = 1;
        ctx.beginPath();
        g.ring.forEach(([x, y], k) => { const px = (x - win.left) / win.res, py = (win.top - y) / win.res; if (k) ctx.lineTo(px, py); else ctx.moveTo(px, py); });
        ctx.closePath(); ctx.stroke();
    }
    return canvas;
}

/** Runs fn over items with a few at a time; stops when aborted. */
async function pool(list, n, fn, signal) {
    const q = list.slice();
    await Promise.all(Array.from({ length: n }, async () => { while (q.length && !signal.aborted) await fn(q.shift()); }));
}

function openItem(i) {
    abortView();
    T.plan.open = i; V.place = 0; V.showAll = false;
    renderPlan(); renderView();
    measurePlace();
    document.getElementById('tr_img_view').scrollIntoView({ behavior: 'smooth', block: 'start' });
}

/** Measures the clouds of the open place on every date, then loads the pictures the run would read. */
async function measurePlace() {
    const P = T.plan; if (!P || P.open === null) return;
    const it = P.items[P.open], pl = it.places[V.place];
    abortView();
    const ctrl = V.ctrl = new AbortController();
    if (pl.measured < pl.scenes.length && !pl.measuring) {
        pl.measuring = true;
        let timer = null;
        const later = () => { if (!timer) timer = setTimeout(() => { timer = null; if (V.ctrl === ctrl) renderView(); }, 400); };
        await pool(pl.scenes.filter(sc => pl.clear[sc.id] === undefined), 6, async sc => {
            try { pl.clear[sc.id] = await measureClear(it, pl, sc, ctrl.signal); } catch (err) { if (err.name !== 'AbortError') pl.clear[sc.id] = null; else return; }
            pl.measured++; later();
        }, ctrl.signal);
        pl.measuring = false;
        if (ctrl.signal.aborted) return;
    }
    renderView();
    loadThumbs(ctrl);
}

function shownScenes(pl) {
    return pl.scenes.filter(sc => V.showAll || (pl.clear[sc.id] ?? 0) >= setting('min_scene_clear'));
}

async function loadThumbs(ctrl) {
    const P = T.plan; if (!P || P.open === null) return;
    const it = P.items[P.open], pi = V.place, pl = it.places[pi];
    const todo = shownScenes(pl).filter(sc => !V.thumbs.has(`${it.id}|${pi}|${sc.id}`));
    await pool(todo, 3, async sc => {
        const k = `${it.id}|${pi}|${sc.id}`;
        if (V.thumbs.has(k)) return;
        V.thumbs.set(k, 'loading');
        try { V.thumbs.set(k, await thumbnail(it, pl, sc, ctrl.signal)); } catch (err) { if (err.name === 'AbortError') { V.thumbs.delete(k); return; } V.thumbs.set(k, err); }
        if (V.ctrl === ctrl) putThumb(k);
    }, ctrl.signal);
}

function putThumb(k) {
    const el = document.querySelector(`.tr-thumb[data-k="${CSS.escape(k)}"] .tr-thumb-img`);
    if (!el) return;
    const t = V.thumbs.get(k);
    el.innerHTML = '';
    if (t instanceof HTMLCanvasElement) { Object.assign(t.style, { width: '100%', height: '100%', imageRendering: 'pixelated' }); el.appendChild(t); }
    else if (t instanceof Error) el.innerHTML = `<span class="sat-small text-danger" style="padding:4px">${esc(t.message)}</span>`;
    else el.innerHTML = '<span class="sat-spin" aria-hidden="true"></span>';
}

/** Map of a region item: its boundary, the sample squares drawn inside it (click one to see its pictures). */
function regionMap(it, current) {
    const rings = it.boundary || [];
    const sq = (it.squares || []).map(q => {
        const [lon, lat] = q.center, dy = q.size_m / 2 / 110574, dx = q.size_m / 2 / (111320 * Math.cos(lat * Math.PI / 180));
        return [lon - dx, lat - dy, lon + dx, lat + dy];
    });
    const pts = rings.flat().concat(sq.flatMap(b => [[b[0], b[1]], [b[2], b[3]]]));
    if (!pts.length) return '<div class="sat-warn">The boundary of this region is not available: its squares could not be checked.</div>';
    const lons = pts.map(p => p[0]), lats = pts.map(p => p[1]);
    const x0 = Math.min(...lons), x1 = Math.max(...lons), y0 = Math.min(...lats), y1 = Math.max(...lats);
    const k = Math.cos(((y0 + y1) / 2) * Math.PI / 180);
    const W = 300, pad = 8, sx = (W - 2 * pad) / Math.max(1e-9, (x1 - x0) * k), sy = sx;
    const H = Math.round((y1 - y0) * sy + 2 * pad);
    const X = lon => pad + (lon - x0) * k * sx, Y = lat => pad + (y1 - lat) * sy;
    let svg = `<svg width="${W}" height="${H}" viewBox="0 0 ${W} ${H}" role="img" aria-label="Boundary of ${esc(it.site || '')} and its sample squares" style="background:#f8fafc;border:1px solid var(--sat-border);border-radius:6px">`;
    rings.forEach(r => { svg += `<polygon points="${r.map(p => `${X(p[0]).toFixed(1)},${Y(p[1]).toFixed(1)}`).join(' ')}" fill="#e8f4ec" stroke="#2b7a4b" stroke-width="1.2" />`; });
    sq.forEach((b, i) => {
        const on = i === current;
        svg += `<g class="tr-sq" data-p="${i}" style="cursor:pointer"><rect x="${X(b[0]).toFixed(1)}" y="${Y(b[3]).toFixed(1)}" width="${Math.max(3, (X(b[2]) - X(b[0]))).toFixed(1)}" height="${Math.max(3, (Y(b[1]) - Y(b[3]))).toFixed(1)}" fill="${on ? '#d97706' : '#fff'}" fill-opacity="${on ? 0.5 : 0.8}" stroke="${on ? '#b45309' : '#374151'}" stroke-width="1.2" />`
            + `<text x="${(X(b[2]) + 3).toFixed(1)}" y="${(Y(b[3]) + 9).toFixed(1)}" font-size="11" font-weight="bold" fill="#111827">${i + 1}</text><title>Square ${i + 1}: centre ${fmt((b[1] + b[3]) / 2, 5)}, ${fmt((b[0] + b[2]) / 2, 5)}</title></g>`;
    });
    svg += '</svg>';
    const inside = sq.map(b => [[b[0], b[1]], [b[2], b[1]], [b[0], b[3]], [b[2], b[3]], [(b[0] + b[2]) / 2, (b[1] + b[3]) / 2]].every(([x, y]) => rings.some(r => inRing(r, x, y))));
    const bi = it.boundary_info || {};
    const info = `<div class="sat-small"><b>${esc(it.site || '')}</b>${it.region_code ? ` · code ${esc(it.region_code)}` : ''} · ${esc(it.season_label || SEASONS[it.season] || it.season || '')} ${esc(it.year || '')}</div>`
        + `<div class="sat-small" style="margin-top:4px">Boundary: <a href="${esc(bi.url || '#')}" target="_blank" rel="noopener">${esc(bi.source || 'unknown')}</a>${bi.version ? `, ${esc(bi.version)}` : ''}${bi.fetched ? ` (copy downloaded ${esc(bi.fetched)})` : ''}.</div>`
        + (bi.years ? `<div class="sat-help">${esc(bi.years)}</div>` : '')
        + `<div class="sat-small" style="margin-top:4px">${inside.every(Boolean) ? `<span class="text-success">✓ All ${sq.length} squares lie inside this boundary</span>` : `<span class="text-danger">Square${inside.filter(v => !v).length === 1 ? '' : 's'} ${inside.map((v, i) => (v ? null : i + 1)).filter(Boolean).join(', ')} not fully inside the boundary</span>`}; drawn at random inside it, the same squares for every year and season of this ${esc(prov().level)}.</div>`
        + `<div class="sat-small" style="margin-top:4px">Region: ${fmt(Math.abs((x1 - x0) * 111320 * k) / 1000, 0)} × ${fmt(Math.abs((y1 - y0) * 110574) / 1000, 0)} km; squares ${fmt(((it.squares || [])[0] || {}).size_m / 1000, 1)} km.</div>`;
    return `<div style="display:flex;gap:14px;flex-wrap:wrap;align-items:flex-start;margin:8px 0">${svg}<div style="flex:1;min-width:240px">${info}</div></div>`;
}

function renderView() {
    const P = T.plan, box = $('#tr_img_view');
    if (!P || P.open === null || !P.items || !P.items[P.open]) { box.hide(); return; }
    const it = P.items[P.open], pi = Math.min(V.place, it.places.length - 1), pl = it.places[pi];
    const out = EX.items.has(it.id), set = picSet(it.id, pi), minc = setting('min_scene_clear');
    const read = pl.scenes.filter(sc => (pl.clear[sc.id] ?? -1) >= minc).length;
    let h = `<div class="sat-card-head"><h3>${esc(it.name)}</h3><span><button type="button" class="btn btn-default btn-xs" id="tr_item_toggle">${out ? 'Use this item again' : 'Leave this whole item out'}</button> <button type="button" class="btn btn-link btn-xs" id="tr_view_close">close</button></span></div>`;
    if (out) h += '<div class="sat-warn">This item is left out of the training.</div>';
    h += `<div class="sat-small sat-muted">${it.kind === 'region' ? `Sample squares of ${fmt(pl.sizeM / 1000, 1)} km inside ${esc(it.site || '')}: the maize is found in them pixel by pixel` : 'The trial\'s field: the area read for it is outlined in yellow on the map'}; images ${esc(it.start)} to ${esc(it.end)}.</div>`;
    if (it.kind === 'region') h += regionMap(it, pi);
    else h += trialPlace(it);
    $('#tr_view_top').html(h);
    h = '';
    if (it.places.length > 1) h += '<div class="sat-segs" style="margin:8px 0">' + it.places.map((p, k) => `<button type="button" class="sat-seg tr-place${k === pi ? ' on' : ''}" data-p="${k}">Square ${k + 1}${picSet(it.id, k).size ? ` (${picSet(it.id, k).size} out)` : ''}</button>`).join('') + '</div>';
    const measuring = pl.measured < pl.scenes.length;
    h += `<div class="sat-small" style="margin:6px 0">${pl.scenes.length} dates · `
        + (measuring ? `<span class="sat-spin" aria-hidden="true"></span> measuring the clouds over the ${it.kind === 'region' ? 'square' : 'field'}: ${pl.measured}/${pl.scenes.length}`
            : `<b>${read}</b> clear enough to be read (at least ${minc}% clear) · ${pl.scenes.length - read} skipped as cloudy`)
        + (set.size ? ` · <span style="color:#7c3aed"><b>${set.size}</b> left out by you</span>` : '') + '</div>';
    h += dateStrip(it.start, it.end, pl.scenes.map(sc => ({ date: sc.date, color: set.has(sc.id) ? '#7c3aed' : CLEAR_COL(pl.clear[sc.id]), title: `${sc.date}: ${pl.clear[sc.id] === undefined ? 'not measured yet' : pl.clear[sc.id] === null ? 'could not be read' : `${pl.clear[sc.id]}% clear`}${set.has(sc.id) ? ', left out by you' : ''}` })), 640, 26);
    h += `<div class="sat-help"><span style="color:#2b7a4b">■</span> 80% clear or more · <span style="color:#d97706">■</span> read, partly cloudy · <span style="color:#9ca3af">■</span> skipped as cloudy (under ${minc}%) · <span style="color:#7c3aed">■</span> left out by you. On the dates read, cloudy pixels are masked by the training.</div>`;
    h += `<label class="sat-small" style="font-weight:normal;margin-top:6px"><input type="checkbox" id="tr_view_all"${V.showAll ? ' checked' : ''} /> Show also the dates skipped as cloudy</label>`;
    if (!measuring) {
        const list = shownScenes(pl);
        h += '<div class="tr-thumbs" style="display:grid;grid-template-columns:repeat(auto-fill,minmax(150px,1fr));gap:8px;margin-top:6px">'
            + (list.length ? list.map(sc => {
                const k = `${it.id}|${pi}|${sc.id}`, x = set.has(sc.id), c = pl.clear[sc.id];
                return `<div class="tr-thumb" data-k="${esc(k)}" style="border:1px solid var(--sat-border);border-radius:6px;padding:4px;${x ? 'opacity:.45;' : ''}">`
                    + '<div class="tr-thumb-img" style="aspect-ratio:1;background:#f3f4f6;display:flex;align-items:center;justify-content:center;overflow:hidden"></div>'
                    + `<div class="sat-small" style="display:flex;justify-content:space-between;align-items:center;margin-top:3px"><span><b>${esc(sc.date)}</b> · ${c === null || c === undefined ? '?' : c}% clear</span>`
                    + `<button type="button" class="btn btn-${x ? 'default' : 'link'} btn-xs tr-pic" data-s="${esc(sc.id)}" title="${x ? 'Use this picture again' : 'Leave this picture out of the training'}">${x ? 'use again' : 'leave out'}</button></div></div>`;
            }).join('') : `<div class="sat-small sat-muted">No date clear enough here.</div>`) + '</div>';
    }
    $('#tr_view_body').html(h);
    box.show();
    // a trial: its field on the satellite basemap (and the location's point); a region: the SVG map above
    if (it.kind !== 'region') {
        $('#tr_view_map').show();
        if (DR.mapId !== 'tr_view_map') {
            const sameMap = MAPS.tr_view_map && MAPS.tr_view_map.itemId === it.id;
            paintMap('tr_view_map', { point: it.location && it.location.lat !== undefined && it.location.lat !== null ? { lat: it.location.lat, lon: it.location.lon, label: it.location.name } : null,
                rings: [{ ring: it.ring || [], label: 'field read' }], fit: !sameMap });
            MAPS.tr_view_map.itemId = it.id;
        }
    } else $('#tr_view_map').hide();
    renderDrawTools();
    box.find('.tr-thumb').each(function () { putThumb(this.getAttribute('data-k')); });
    box.find('.tr-thumb-img canvas').css({ width: '100%', height: '100%', imageRendering: 'pixelated' });
}

/** The location-year key of a trial item ("location id|planting year"). */
const itemKey = it => (it.location && it.planting ? `${it.location.id}|${it.planting.slice(0, 4)}` : null);

/** A trial item: where its field comes from, said plainly, with the location point and the trials sharing it. */
function trialPlace(it) {
    const l = it.location || {}, key = itemKey(it);
    const same = (T.plan.items || []).filter(x => x.kind !== 'region' && x.field_from === 'location' && x.location && x.location.id === l.id);
    const from = {
        plots: 'the outline of its plot GPS coordinates (yellow)', drawn: 'the field saved with the trial (yellow), drawn on this page or on the satellite page',
        drawn_here: `the field you drew on this page for ${esc(l.name || '')}, ${key ? key.split('|')[1] : ''} (yellow)`,
        location: `<b class="text-warning">a ${setting('location_field_m')} m square around its location's point</b> (yellow; red dot: ${esc(l.name || '')}, ${fmt(l.lat, 5)}, ${fmt(l.lon, 5)})`,
    }[it.field_from] || esc(it.field_from || '');
    let h = `<div class="sat-small" style="margin-top:6px"><b>${esc(it.name)}</b>, planted ${esc(it.planting || '?')} at ${esc(l.name || '?')}. The images are read over ${from}.</div>`;
    if (it.field_from === 'location') {
        h += `<div class="sat-warn" style="margin-top:6px">This is the location's point, not necessarily the trial's field.${same.length > 1 ? ` <b>${same.length} trials of this training read this same square.</b>` : ''} `
            + 'If the field is elsewhere, draw it: it is saved with every trial of this location and year without a field of its own.</div>';
    }
    return h;
}

/** Buttons under a trial's map: draw / redraw / remove its location-year field. */
function viewTools() {
    const it = T.plan.items[T.plan.open];
    if (!it || it.kind === 'region') return '';
    const key = itemKey(it);
    if (!key || !groupOf(key)) return '';
    const n = groupOf(key).trials.length;
    return `<button type="button" class="btn btn-primary btn-xs tr-view-draw" data-k="${esc(key)}">${T.drawn[key] || !groupOf(key).loose.length ? 'Redraw' : 'Draw'} the field of ${esc(it.location.name)}, ${key.split('|')[1]} (${n} trial${n === 1 ? '' : 's'})</button>`
        + (T.drawn[key] ? ` <button type="button" class="btn btn-link btn-xs tr-undraw" data-k="${esc(key)}">remove the drawn field</button>` : '');
}

/** Step 4: what the images step leaves to the training. */
function imagesSummary() {
    const P = T.plan;
    if (!P || !P.items) return { ok: true, warn: true, text: 'Images: not looked at (step 3); the training reads every image of each item anyway' };
    if (P.key !== planKey()) return { ok: true, warn: true, text: 'Images: the training data changed since you looked at them (step 3); what you left out may not match any more' };
    const used = P.items.filter(it => !EX.items.has(it.id)), pics = used.reduce((a, it) => a + nPicsOut(it.id), 0);
    const dates = used.reduce((a, it) => a + Object.keys(itemDates(it)).length, 0);
    return { ok: true, text: `Images: ${used.length} of ${P.items.length} items, ${dates} image dates${EX.items.size ? `, ${EX.items.size} item${EX.items.size === 1 ? '' : 's'} left out by you` : ''}${pics ? `, ${pics} picture${pics === 1 ? '' : 's'} left out by you` : ''}` };
}

/** Results: the images of one item: the curve it gave and every date found, coloured by what the run did with it. */
function itemImages(c) {
    const W = 560, H = 150, L0 = 34, R0 = 8, T0 = 8, B0 = 40;
    const t0 = Date.parse(c.start), t1 = Date.parse(c.end);
    if (!isFinite(t0) || !isFinite(t1) || t1 <= t0) return '';
    const X = d => L0 + (W - L0 - R0) * (Date.parse(d) - t0) / (t1 - t0);
    const Y = v => T0 + (H - T0 - B0) * (1 - Math.max(0, Math.min(1, v)));
    let svg = `<svg viewBox="0 0 ${W} ${H}" style="max-width:${W}px;width:100%" role="img" aria-label="NDVI curve and image dates of ${esc(c.name)}">`;
    [0, 0.5, 1].forEach(v => { svg += `<line x1="${L0}" x2="${W - R0}" y1="${Y(v)}" y2="${Y(v)}" stroke="#eef0f2" /><text x="${L0 - 4}" y="${Y(v) + 3}" font-size="9" text-anchor="end" fill="#6b7280">${v}</text>`; });
    for (let m = new Date(t0); m <= t1; m.setUTCMonth(m.getUTCMonth() + 1, 1)) {
        const d = new Date(Date.UTC(m.getUTCFullYear(), m.getUTCMonth(), 1));
        if (d.getTime() < t0) continue;
        const x = X(d.toISOString().slice(0, 10));
        svg += `<line x1="${x}" x2="${x}" y1="${T0}" y2="${H - B0}" stroke="#f3f4f6" /><text x="${x + 2}" y="${H - B0 + 10}" font-size="9" fill="#6b7280">${d.toISOString().slice(2, 7)}</text>`;
    }
    const s = c.series || {}, sd = [].concat(s.date || []), sv = [].concat(s.ndvi || []);
    const pts = sd.map((d, i) => [X(d), Y(sv[i])]).filter(p => isFinite(p[0]) && isFinite(p[1]));
    if (pts.length) svg += `<polyline points="${pts.map(p => p.map(v => v.toFixed(1)).join(',')).join(' ')}" fill="none" stroke="#2b7a4b" stroke-width="1.5" />`
        + pts.map(p => `<circle cx="${p[0].toFixed(1)}" cy="${p[1].toFixed(1)}" r="2.2" fill="#2b7a4b" />`).join('');
    const yd = H - B0 + 16;
    svg += `<text x="${L0 - 4}" y="${yd + 8}" font-size="9" text-anchor="end" fill="#6b7280">dates</text>`;
    (c.dates || []).forEach(e => {
        const [col, label] = STATUS[e.status] || ['#9ca3af', e.status];
        const x = X(e.date);
        svg += `<rect x="${(x - 1.5).toFixed(1)}" y="${yd}" width="3" height="12" rx="1" fill="${col}"><title>${esc(e.date)}: ${esc(label)}${e.where === 'field' ? ' over the field' : ''}${e.clear !== undefined && e.clear !== null ? ` (${e.clear}% of the ${c.kind === 'region' ? 'squares' : 'area'} clear)` : ''}</title></rect>`;
    });
    svg += '</svg>';
    const n = k => (c.dates || []).filter(e => e.status === k).length;
    const legend = (c.dates || []).length
        ? `${c.dates.length} image dates found: ${Object.entries(STATUS).filter(([k]) => n(k)).map(([k, [col, l]]) => `<span style="color:${col === '#e5e7eb' ? '#9ca3af' : col}">■</span> ${n(k)} ${l}`).join(' · ')}.`
        : 'This run is older than the image report: only its curve is shown.';
    return `<div style="padding:4px 0">${svg}<div class="sat-help">NDVI ${c.kind === 'region' ? 'of the maize found in the sample squares' : 'of the field'} (line), ${legend}</div></div>`;
}

/* ---------- 2 settings ---------- */

function renderSettings() {
    $('#tr_model').html(Object.entries(MODEL_LABELS).map(([k, l]) => `<option value="${k}"${k === T.model ? ' selected' : ''}>${esc(l)}</option>`).join(''));
    $('#tr_settings').html(Object.entries(SETTINGS).filter(([k]) => T.useIbge || !['samples_per_region', 'sample_size_m', 'min_crop_ha'].includes(k))
        .filter(([k]) => T.useDataset || !['location_field_m', 'location_min_peak', 'season_days'].includes(k))
        .map(([k, [label, def, min, max, step, help]]) => `<div><label class="sat-label" for="tr_set_${k}">${esc(label)}</label>`
            + `<input type="number" class="form-control input-sm tr-set" id="tr_set_${k}" data-k="${k}" value="${esc(setting(k))}" min="${min}" max="${max}" step="${step}" style="width:120px" />`
            + (help ? `<div class="sat-help">${esc(help)}</div>` : '') + '</div>').join(''));
}

/* ---------- 3 train ---------- */

function readiness() {
    const items = [];
    items.push({ ok: !!T.crop, text: T.crop ? `Crop: ${cropLabel()}` : 'Choose the crop (step 1)' });
    if (!T.useIbge && !T.useDataset) items.push({ ok: false, text: 'Choose the training data (step 1): regional statistics and/or a dataset' });
    if (T.useIbge) {
        items.push({ ok: T.picked.size > 0, text: T.picked.size ? `Regional statistics: ${T.picked.size} ${prov().level}-season${T.picked.size === 1 ? '' : 's'} (${prov().label}), ${setting('samples_per_region')} square${setting('samples_per_region') === 1 ? '' : 's'} of ${fmt(setting('sample_size_m') / 1000, 1)} km each` : `Regional statistics: choose the ${levelPlural()} (step 1)` });
    }
    if (T.useDataset) {
        const info = T.dsId ? T.dsInfo[T.dsId] : null;
        items.push({ ok: !!(info && info.ok), text: !T.dsId ? 'Dataset: choose one (step 1)' : !info ? 'Dataset: reading…' : info.error ? `Dataset: ${info.error}` : info.ok ? `Dataset "${info.name}": ${info.trials.length} trials` : `Dataset "${info.name}" is not usable: ${info.problems.join('; ')}` });
        if (info && info.ok) items.push({ ok: !!T.dsTrait, text: T.dsTrait ? `Trait to train on: ${traitName((info.traits.find(t => String(t.id) === String(T.dsTrait)) || {}).name)}` : 'Choose the trait to train on (step 1)' });
        if (info && info.ok && T.dsTrait && info.fields) {
            items.push({ ok: !!T.outliers, text: { remove: 'Outliers: removed (marked in Phenotype Quality Control, every trial validated)',
                keep: 'Outliers: none removed, every value is used' }[T.outliers] || 'Outliers: some trials are not validated for the trait: validate them in Phenotype Quality Control, or continue as it is (step 1)' });
        }
        const flds = (info && info.fields) || [];
        const loc = flds.filter(f => f.field === 'location' && !T.drawn[`${(f.location || {}).id}|${f.year}`]).length;
        const shared = sharedPoints(flds);
        if (shared.length && !T.allowShared) items.push({ ok: false, text: `${shared.map(x => `${x.n} trials share one location point (${x.loc.name})`).join('; ')}: draw their fields, or confirm to train with them as they are (step 1)` });
        else if (loc) items.push({ ok: true, warn: true, text: `${loc} trial${loc === 1 ? '' : 's'} placed only by the location's point${shared.length ? ', some sharing one point (you confirmed)' : ''}: checked by the run, left out where no crop grows` });
        const nd = Object.keys(T.drawn).filter(k => groupOf(k)).length;
        if (nd) items.push({ ok: true, text: `${nd} field${nd === 1 ? '' : 's'} drawn on this page for location-years` });
        if (T.useIbge && T.dsTrait) items.push({ ok: true, warn: true, text: 'Both sources: combined with the source as a model term (each keeps its own yield level); the trait of the trials must be grain yield in kg/ha, like the regional statistics' });
    }
    const planNow = T.plan && T.plan.items && T.plan.key === planKey();
    const n = (T.useIbge ? T.picked.size : 0) + (T.useDataset && T.dsInfo[T.dsId] && T.dsInfo[T.dsId].ok ? T.dsInfo[T.dsId].trials.length : 0)
        - (planNow ? T.plan.items.filter(it => EX.items.has(it.id)).length : 0);
    const badPer = periodGroups().filter(g => periodOf(g).error);
    if (badPer.length) items.push({ ok: false, text: `Image period of ${badPer.map(g => `${g.label}: ${periodOf(g).error}`).join('; ')} (step 1)` });
    const chPer = periodGroups().filter(g => T.periods[g.key]).length;
    if (chPer && !badPer.length) items.push({ ok: true, text: `Image period changed for ${chPer} group${chPer === 1 ? '' : 's'}` });
    items.push(imagesSummary());
    items.push({ ok: n >= setting('min_fields'), text: n >= setting('min_fields') ? `Up to ${n} items of known yield (at least ${setting('min_fields')} must pass the checks)` : `${n} items of known yield; at least ${setting('min_fields')} are needed` });
    items.push({ ok: true, text: `Models: ${MODEL_LABELS[T.model]}` });
    return items;
}

/** The step-1 Next button: off, with what is missing, until the training data are complete. */
function renderStep1Nav(flash) {
    const miss = step1Missing();
    $('#tr_next1').prop('disabled', miss.length > 0);
    $('#tr_step1_missing').text(miss.length ? `Still needed: ${miss.join('; ')}` : '');
    if (flash && miss.length) $('#tr_step1_missing')[0].scrollIntoView({ behavior: 'smooth', block: 'center' });
}

function renderReady() {
    renderStep1Nav();
    const items = readiness();
    $('#tr_ready').html(items.map(r => `<li class="${r.ok ? (r.warn ? 'ok' : 'ok') : 'no'}">${r.warn ? '<span class="text-warning">⚠</span> ' : ''}${esc(r.text)}</li>`).join(''));
    $('#tr_run').prop('disabled', !items.every(r => r.ok) || T.job.status === 'running');
    $('#tr_name').attr('placeholder', suggestedName());
    renderImagesCard();
    renderPeriods();
    renderPlan();
    renderStepper();
}

/** The model name: the one typed, or a suggestion from the crop and the training data. */
function suggestedName() {
    const src = [T.useIbge && T.picked.size ? `${prov().label} regional` : '', T.useDataset && T.dsInfo[T.dsId] && T.dsInfo[T.dsId].name ? T.dsInfo[T.dsId].name : ''].filter(Boolean).join(' + ');
    return `${cropLabel()} yield - ${src || 'training'} - ${new Date().toISOString().slice(0, 10)}`;
}
const modelName = () => (T.name.trim() || suggestedName());

function payload() {
    return {
        name: modelName(), crop: T.crop, settings: { ...T.settings, yield_model: T.model },
        regions: T.useIbge ? { provider: T.provider, units: [...T.ufs], years: [...T.years], keys: [...T.picked] } : null,
        ...(T.useDataset && T.dsId === 'auto' && T.dsInfo.auto ? { trial_ids: T.dsInfo.auto.trials.map(t => t.id) } : {}),
        dataset_id: T.useDataset ? T.dsId : '', trait_id: T.useDataset ? T.dsTrait : '', outliers: T.useDataset ? T.outliers : '',
        exclude: exclusionPayload(),
        periods: Object.fromEntries(periodGroups().filter(g => T.periods[g.key]).map(g => [g.key, { start: periodOf(g).start, end: periodOf(g).end }])),
        drawn_fields: T.useDataset ? Object.fromEntries(Object.entries(T.drawn).filter(([k]) => groupOf(k))) : {},
        allow_shared_points: T.useDataset && T.allowShared ? 1 : 0,
    };
}

/** quiet: errors go to the caller (the automatic training) */
async function startRun(quiet) {
    $('#tr_run').prop('disabled', true);
    $('#tr_run_error').empty();
    try {
        const r = await postJSON('train_run', { request: JSON.stringify(payload()), notify: $('#tr_notify').prop('checked') ? 1 : '' });
        T.job = { runId: r.run_id, status: 'running', skipped: r.skipped, notify: r.notify };
        history.replaceState(null, '', `?run=${encodeURIComponent(r.run_id)}`);
        renderJob();
        loadRuns();
    } catch (err) {
        if (quiet === true) { renderReady(); throw err; }
        $('#tr_run_error').html(`<div class="alert alert-danger" style="white-space:pre-wrap">${esc(err.message)}</div>`);
        renderReady();
    }
}

/* ---------- let Breedbase train it ---------- */

const STOPPED = new Error('stopped');
const wait = ms => new Promise(r => { setTimeout(r, ms); });
const calm = () => window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches;

/** Goes through the steps by itself (data, settings, images) and starts the training. */
async function autoTrain() {
    if (T.auto && T.auto.on) return;
    const A = T.auto = { on: true };
    const check = () => { if (T.auto !== A || !A.on) throw STOPPED; };
    const now = (text, pct) => { check(); $('#tr_auto_now').text(text); if (pct !== undefined) $('#tr_auto_bar').css('width', `${pct}%`); };
    const log = text => { check(); $('#tr_auto_log').append(`<li class="ok">${esc(text)}</li>`); };
    // what could not be used is not an error: said once, at the end
    const notes = [];
    const note = text => { check(); if (!notes.includes(text)) notes.push(text); };
    const showNotes = () => $('#tr_auto_notes').html(`<b>Good to know</b><ul>${notes.map(t => `<li>${esc(t)}</li>`).join('')}</ul>`).toggle(notes.length > 0);
    const beat = async (ms = 1800) => { await wait(calm() ? 200 : ms); check(); };    // time to see each choice
    const ask = async (path, params) => { const r = await getJSON(path, params); check(); return r; };
    $('#tr_auto_start').hide(); $('#tr_auto_run, #tr_auto_stop, #tr_auto_spin').show();
    $('#tr_auto_log').empty(); $('#tr_auto_notes').hide(); $('#tr_auto_title').text('Breedbase is preparing your training');
    try {
        // a fresh start: nothing left from earlier choices
        T.crop = $('#tr_auto_crop').val() || T.crop;
        Object.assign(T, { settings: {}, model: 'auto', name: '', regions: null, picked: new Set(), ufs: new Set(), years: new Set(), periods: {}, drawn: {}, allowShared: false,
            plan: null, useIbge: false, useDataset: false, dsId: '', dsTrait: '', outliers: '' });
        delete T.dsInfo.auto;
        EX.items.clear(); EX.pics = {}; $('#tr_name').val('');
        goStep(1); renderCrops(); renderSources(); renderReady();
        if (!T.crop) throw new Error('Choose the crop first.');
        now(`Looking for known yields of ${cropLabel().toLowerCase()}…`, 4);
        await beat();
        const tools = { now, log, note, beat, ask };
        let sources = [];
        if (isMaize()) {
            const { locations } = await ask('locations').catch(err => { if (err === STOPPED) throw err; return { locations: [] }; });
            sources = rankProviders(T.providers, locations);
            // the statistics of where the site works first
            for (const c of sources.filter(x => x.country)) if (!T.useIbge) await autoRegions(c, tools);    // eslint-disable-line no-restricted-syntax, no-await-in-loop
        } else log('Public statistics are left out: they need the stored season curve of the crop, and only maize has one');
        await autoTrials(tools);
        // neither: yields of another country are still better than no model, and it is said
        for (const c of sources.filter(x => !x.country)) if (!T.useIbge && !T.useDataset) await autoRegions(c, tools);    // eslint-disable-line no-restricted-syntax, no-await-in-loop
        renderSources(); renderReady();
        if (!T.useIbge && !T.useDataset) {
            if (sources.length) throw new Error('No source of known yields can be used now (what was tried is below). The public statistics may answer again later: try once more then, or choose the data yourself in step 1.');
            throw new Error(`There is not enough data to train a ${cropLabel().toLowerCase()} model yet. It needs at least ${AUTO.minTrials} trials with a yield trait, a planting date from 2017 on, and plot GPS coordinates or a drawn field.`);
        }
        const miss = step1Missing();
        if (miss.length) throw new Error(`Something is still missing: ${miss.join('; ')}`);

        goStep(2); renderSettings();
        now('Choosing the settings…', 45);
        await beat();
        const n = T.picked.size + (T.useDataset ? T.dsInfo.auto.trials.length : 0);
        log(`Every model the data can support will be compared, each tested on places and years it has not seen; the simplest of the best is kept (${n} items to learn from)`);
        await beat();

        now('Searching the satellite images of every place and season…', 50);
        goStep(3);
        await autoImages({ now, log, check });
        await beat();

        goStep(4);
        now('Starting the training…', 95);
        const bad = readiness().filter(r => !r.ok);
        if (bad.length) throw new Error(`Before training: ${bad.map(r => r.text).join('; ')}`);
        const min = regionMinutes();
        if (min) log(`Reading the images will take about ${durationText(min)} on the server. More data makes a better model, so none was left out to save time`);
        await beat();
        $('#tr_notify').prop('checked', $('#tr_auto_notify').prop('checked'));
        $('#tr_auto_stop').hide();    // from here on it runs on the server
        await startRun(true);
        A.on = false;
        showNotes();
        $('#tr_auto_title').text('The training has started: you can leave this page');
        $('#tr_auto_now').text(T.job.notify ? `An email with the link to the result will be sent to ${T.job.notify}.` : 'Find the result later on this page, in Earlier trainings, or in your profile (Jobs).');
        $('#tr_auto_bar').css('width', '100%');
        $('#tr_auto_spin').hide();
        document.getElementById('tr_auto').scrollIntoView({ behavior: calm() ? 'auto' : 'smooth', block: 'start' });
    } catch (err) {
        if (T.auto !== A) return;
        A.on = false;
        showNotes();
        $('#tr_auto_spin, #tr_auto_stop').hide();
        $('#tr_auto_start').show();
        if (err === STOPPED) { $('#tr_auto_title').text('Stopped'); $('#tr_auto_now').text('Nothing was started. What was chosen so far is kept: continue in the steps below, or start again.'); }
        else { $('#tr_auto_title').text('Breedbase could not finish by itself'); $('#tr_auto_now').text(err.message); }
        renderSources(); renderReady();
    }
}

function stopAuto() {
    const A = T.auto;
    if (!A || !A.on) return;
    A.on = false;
    $('#tr_auto_now').text('Stopping…');
}

/** Public statistics: every state is read, the best states and region-seasons are chosen. */
async function autoRegions(c, { now, log, note, beat, ask }) {
    const label = (T.providers.find(p => p.id === c.id) || {}).label || c.id;
    const none = (text) => { T.useIbge = false; T.picked = new Set(); T.ufs = new Set(); note(text); };
    const where = c.country ? ` for ${c.country}` : '';
    T.useIbge = true; T.ufs = new Set(); T.regions = null; T.regionsError = '';
    let r;
    try { r = await ask('train_regions', { provider: c.id }); }
    catch (err) { if (err === STOPPED) throw err; none(`The public yield statistics${where} (${label}) were not available at this moment, so they were not used`); return; }
    for (let k = 0; r.pending && k < 40; k++) { now(`${r.message}`, 6); await beat(15000); r = await ask('train_regions', { provider: c.id }); }
    if (r.pending || !(r.units || []).length) { none(`The public yield statistics${where} (${label}) were not available at this moment, so they were not used`); return; }
    applyUnits(r);
    const P = prov();
    YEARS.slice(0, 8).forEach(y => T.years.add(y));
    renderSources();
    const word = P.unit_label === 'State' ? 'state' : 'country';
    const years = [...T.years].join(','), max = P.units_max || 6, byUnit = {};
    let failed = 0;
    for (let i = 0; i < T.units.length; i += max) {
        const part = T.units.slice(i, i + max);
        now(`Comparing ${levelPlural()}: ${part.map(u => u.name).join(', ')}…`, 6 + 24 * i / T.units.length);
        try {
            const x = await ask('train_regions', { provider: T.provider, species: T.crop, units: part.map(u => u.code).join(','), years });
            // rows carry the short name of their state, when the source gives it
            (x.rows || []).forEach(row => {
                const u = part.find(z => [String(z.code), z.uf, z.name].includes(String(row.unit))) || (part.length === 1 ? part[0] : null);
                if (u) (byUnit[u.code] = byUnit[u.code] || []).push(row);
            });
        } catch (err) {
            if (err === STOPPED) throw err;
            failed += part.length;
            // nothing read at all so far: the source is down, no use in asking for every state
            if (failed >= Math.min(2 * max, T.units.length) && !Object.keys(byUnit).length) { console.warn('automatic training:', err.message); none(`The public yield statistics${where} (${label}) were not available at this moment, so they were not used`); return; }
        }
    }
    const units = chooseUnits(byUnit, max);
    if (!units.length) { none(`We did not find enough ${cropLabel().toLowerCase()} yields${where} in the public statistics (${label})`); return; }
    log(`Yield statistics: ${P.label}${c.country ? `, for your trials in ${c.country}` : ''}`);
    if (!c.country) note(`We were not able to find the best place to train, one near your trials, so the model learns from ${P.label}. Its yields may be too high or too low for your area: compare them with a few fields whose yield you know before relying on them`);
    for (const u of units) { T.ufs.add(String(u.unit)); renderIbge(); await beat(350); }    // eslint-disable-line no-restricted-syntax
    const names = units.map(u => (T.units.find(z => String(z.code) === String(u.unit)) || {}).name || u.unit);
    log(`${names.length} of ${T.units.length} ${word === 'state' ? 'states' : 'countries'}, where the crop covers most land: ${names.join(', ')}${failed ? ` (${failed} could not be read)` : ''}`);
    now(`Choosing the ${levelPlural()}…`, 32);
    await loadRegions();
    await beat(600);
    if (T.regionsError) { console.warn('automatic training:', T.regionsError); none(`The public yield statistics${where} (${label}) were not available at this moment, so they were not used`); return; }
    const pick = chooseRegions(T.regions);
    T.picked = new Set(pick.rows.map(regionKey));
    if (T.picked.size < setting('min_fields')) { none(`We did not find enough ${cropLabel().toLowerCase()} yields${where} in the public statistics (${label})`); return; }
    renderIbge(); renderReady();
    const ys = pick.rows.map(x => x.yield), yr = pick.rows.map(x => x.year);
    log(`${pick.rows.length} ${P.level}-seasons out of ${pick.good} good ones, spread over ${new Set(yr).size} harvests (${Math.min(...yr)}–${Math.max(...yr)}) and yields from ${fmt(Math.min(...ys), 0)} to ${fmt(Math.max(...ys), 0)} kg/ha, so the model learns bad years as well as good ones`);
    await beat();
}

/** Trials of the crop in the database, without a dataset. With the statistics, only yields in kg/ha can be combined. */
async function autoTrials({ now, log, note, beat, ask }) {
    now('Looking through your trials…', 38);
    let info;
    try { info = await ask('train_trials', { species: T.crop, ...(T.useIbge ? { kg_ha: 1 } : {}) }); }
    catch (err) {
        if (err === STOPPED) throw err;
        console.warn('automatic training:', err.message);
        note('Your own trials could not be read at this moment, so they were not used');
        return;
    }
    if (info.ok) {
        T.dsInfo.auto = info; T.dsId = 'auto'; T.dsTrait = String(info.traits[0].id); T.useDataset = true;
        T.outliers = validation(info).notValidated.length ? 'keep' : 'remove';
        renderSources(); renderReady();
        log(`${info.trials.length} trials with ${traitName(info.traits[0].name)}${info.found > info.trials.length ? ` (${info.found - info.trials.length} more have no field of their own, or no planting date from 2017 on)` : ''}; outliers ${T.outliers === 'remove' ? 'marked in Phenotype Quality Control are removed' : 'are kept, because not every trial is validated in Phenotype Quality Control'}`);
        if (T.useIbge) log('Trials and statistics are combined, each keeping its own yield level');
    } else {
        note(`${info.found ? `${info.trials.length} of your ${info.found} trials with a yield trait${T.useIbge ? ' in kg/ha' : ''} could be used` : `We did not find trials of ${cropLabel().toLowerCase()} with a yield trait${T.useIbge ? ' in kg/ha' : ''}`}. With at least ${AUTO.minTrials} (yield, planting date from 2017 on, and plot coordinates or a drawn field), the model can also learn from your own fields`);
    }
    await beat();
}

/** The image search of step 3; failed places are tried again, items without enough clear images left out. */
async function autoImages({ now, log, check }) {
    if (!T.plan) searchImages();
    const P = T.plan;
    while (P.loading) {
        now(P.total ? `Searching the satellite images: ${P.done} of ${P.total} places…` : 'Preparing the places and seasons…', 50 + (P.total ? 40 * P.done / P.total : 0));
        await wait(400); check();
    }
    if (P.error) throw new Error(P.error);
    const again = P.items.flatMap(it => it.places.filter(pl => pl.error).map(pl => [it, pl]));
    for (const [k, [it, pl]] of again.entries()) {    // eslint-disable-line no-restricted-syntax
        now(`Trying ${again.length} place${again.length === 1 ? '' : 's'} again: ${k + 1}…`, 91);
        try {
            const r = await getJSON('scenes', { west: pl.bbox[0], south: pl.bbox[1], east: pl.bbox[2], north: pl.bbox[3], start: it.start, end: it.end, sources: 'sentinel2' });
            pl.scenes = (r.scenes || []).filter(sc => sc.source === 'sentinel2'); pl.error = '';
        } catch (err) { /* the run searches it once more */ }
        check();
    }
    const weak = weakItems(P.items, setting('min_fields'));
    weak.forEach(id => EX.items.add(id));
    renderPlan(); renderReady();
    const dates = P.items.filter(it => !EX.items.has(it.id)).reduce((a, it) => a + Object.keys(itemDates(it)).length, 0);
    log(`${fmt(dates, 0)} image dates found for ${P.items.length - weak.length} items${weak.length ? `; ${weak.length} left out because the sky was almost always cloudy` : ''}`);
}

function openRun(id) {
    clearTimeout(T.job.timer);
    T.job = { runId: id, status: 'running' };
    goStep(4, true);
    renderJob();
}

const fileUrl = name => `${API}/file?` + new URLSearchParams({ run_id: T.job.runId, name }).toString();

function renderJob() {
    const j = T.job;
    $('#tr_job').toggle(!!j.runId);
    if (!j.runId) return;
    $('#tr_run_title').text(j.results && j.results.name ? j.results.name : 'Training');
    if (j.status === 'running') {
        $('#tr_results').hide();
        $('#tr_run_notes').html(j.skipped && j.skipped.length ? `<div class="sat-warn">Left out before the run: ${j.skipped.map(esc).join(' ')}</div>` : '');
        $('#tr_run_progress').show();
        $('#tr_run_info').html('Training on the server: you can close this page.' + (j.notify ? ` An email will be sent to <b>${esc(j.notify)}</b> when it is done.` : '') + ' It is also listed under <i>Earlier trainings</i>.');
        $('#tr_run_log_box').show();
        poll();
    } else if (j.status === 'failed') {
        $('#tr_run_progress').hide(); $('#tr_run_info').empty();
        $('#tr_run_logfile').attr('href', fileUrl('log')).show();
        $('#tr_run_error').html(`<div class="alert alert-danger" style="white-space:pre-wrap">${esc(j.error || 'The training failed.')}</div>`);
    } else if (j.results) {
        $('#tr_run_progress').hide(); $('#tr_run_info').empty(); $('#tr_run_log_box').hide();
        $('#tr_run_logfile').attr('href', fileUrl('log')).show();
        renderResults();
    }
    renderReady();
}

function poll() {
    const j = T.job;
    clearTimeout(j.timer);
    const tick = async () => {
        if (T.job !== j) return;
        let r;
        try { r = await getJSON('status', { run_id: j.runId }); } catch (err) { j.status = 'failed'; j.error = err.message; renderJob(); return; }
        const sec = r.seconds || 0;
        $('#tr_run_elapsed').text(sec < 60 ? `${sec} s` : sec < 3600 ? `${Math.floor(sec / 60)} min ${String(sec % 60).padStart(2, '0')} s` : `${Math.floor(sec / 3600)} h ${String(Math.floor(sec / 60) % 60).padStart(2, '0')} min`);
        $('#tr_run_text').text(r.progress ? `Working on the server: ${r.progress}` : 'Starting…');
        if (r.log) {
            const pre = document.getElementById('tr_run_log');
            const atEnd = pre && pre.scrollTop + pre.clientHeight >= pre.scrollHeight - 8;
            $('#tr_run_log').text(r.log.join('\n'));
            $('#tr_run_log_n').text(`(${r.log_lines || r.log.length} steps)`);
            if (pre && atEnd) pre.scrollTop = pre.scrollHeight;
        }
        if (r.status === 'running') { j.timer = setTimeout(tick, 4000); return; }
        if (r.status === 'failed') { j.status = 'failed'; j.error = r.error; renderJob(); loadRuns(); return; }
        try { j.results = await getJSON('results', { run_id: j.runId }); j.status = 'done'; } catch (err) { j.status = 'failed'; j.error = err.message; }
        renderJob();
        loadRuns();
    };
    $('#tr_run_text').text('Starting…');
    tick();
}

function renderResults() {
    const R = T.job.results, Y = R.yield || {};
    const u = Y.unit ? ` (${esc(Y.unit)})` : '';
    const cal = Y.calibration || [];
    let h = '';
    if (!R.train) h += '<div class="sat-warn">This run is an analysis of an area, not a training: open it on the <a href="/breeders/satellite?run=' + esc(T.job.runId) + '">satellite page</a>.</div>';
    h += `<div class="sat-small sat-muted">${esc(traitName(Y.trait) || 'Yield')} · ${esc(R.crop || '')} · ${(Y.predictor_labels || []).map(esc).join(' + ')}${Y.metrics && Y.metrics.cv ? ` · validated ${esc(Y.metrics.cv)}` : ''}</div>`;
    if (Y.metrics) {
        const m = Y.metrics;
        h += `<div class="sat-stats" style="margin:10px 0"><div class="sat-stat"><div class="v">${fmt(m.r2, 2)}</div><div class="l">R² (${esc(m.cv || 'cross-validation')})</div></div>`
            + `<div class="sat-stat"><div class="v">${fmt(m.rmse, 0)}</div><div class="l">error RMSE${u}</div></div><div class="sat-stat"><div class="v">${fmt(m.mae, 0)}</div><div class="l">mean abs. error</div></div>`
            + `<div class="sat-stat"><div class="v">${m.n}</div><div class="l">items used</div></div><div class="sat-stat"><div class="v">${esc(MODEL_LABELS[Y.model] || Y.model)}</div><div class="l">model chosen</div></div></div>`;
        if (m.r2 < 0.3) h += `<div class="sat-warn">The season curve explains little of the yield differences in the training data (R² ${fmt(m.r2, 2)} when each location-year is left out): estimates made with this model will be rough.</div>`;
        if (Y.comparison && Y.comparison.length > 1) {
            h += '<h4>Models compared</h4><div class="sat-help">' + esc((Y.selection || {}).rule || '') + '</div><table class="sat-mini-table" style="margin-top:4px"><thead><tr><th>Model</th><th class="num">R²</th><th class="num">RMSE</th><th class="num">MAE</th><th class="num">Bias</th></tr></thead><tbody>'
                + Y.comparison.map(z => z.failed ? `<tr><td>${esc(z.label)}</td><td colspan="4" class="sat-muted sat-small">could not be fitted</td></tr>`
                    : `<tr${z.chosen ? ' style="background:var(--sat-accent-soft)"' : ''}><td>${z.chosen ? '<b>' : ''}${esc(z.label)}${z.chosen ? '</b> ✓' : ''}</td><td class="num">${fmt(z.r2, 2)}</td><td class="num">${fmt(z.rmse, 0)}</td><td class="num">${fmt(z.mae, 0)}</td><td class="num">${fmt(z.bias, 0)}</td></tr>`).join('')
                + '</tbody></table>';
        }
        h += '<div class="row" style="margin-top:10px"><div class="col-sm-6" id="tr_plot"></div><div class="col-sm-6">';
        if (Y.coefficients && Y.coefficients.length) h += '<table class="sat-mini-table"><thead><tr><th>Term</th><th class="num">Estimate</th><th class="num">SE</th></tr></thead><tbody>'
            + Y.coefficients.map(c => `<tr><td>${esc(PREDICTOR_NAMES[c.term] || c.term)}</td><td class="num">${fmt(c.estimate, 3)}</td><td class="num">${c.se !== undefined ? fmt(c.se, 3) : ''}</td></tr>`).join('') + '</tbody></table>';
        if ((Y.metrics_by_source || []).length > 1) {
            h += '<div class="sat-label" style="margin-top:4px">Validation per source</div><table class="sat-mini-table"><thead><tr><th>Source</th><th class="num">Items</th><th class="num">Mean observed</th><th class="num">RMSE</th><th class="num">Bias</th><th class="num">R²</th></tr></thead><tbody>'
                + Y.metrics_by_source.map(m => `<tr><td>${m.source === 'regional' ? 'Regional statistics' : 'Trials'}</td><td class="num">${m.n}</td><td class="num">${fmt(m.observed_mean, 0)}</td><td class="num">${fmt(m.rmse, 0)}</td><td class="num">${fmt(m.bias, 0)}</td><td class="num">${fmt(m.r2, 2)}</td></tr>`).join('')
                + '</tbody></table>';
            if (Y.source_term) h += '<div class="sat-help">Both sources in one model, the source as a term: estimates of analysed fields are at the regional (commercial) level.</div>';
        }
        const groups = {};
        cal.filter(c => c.used && c.loo !== null && c.loo !== undefined).forEach(c => { const k = c.site || c.name; groups[k] = groups[k] || []; groups[k].push(c.loo - c.observed); });
        const rows = Object.entries(groups).map(([k, e]) => [k, e.length, e.reduce((a, x) => a + x, 0) / e.length, Math.sqrt(e.reduce((a, x) => a + x * x, 0) / e.length)]).sort((a, b) => b[3] - a[3]);
        if (rows.length > 1) h += '<div class="sat-label" style="margin-top:10px">Error by place</div><div style="max-height:220px;overflow:auto"><table class="sat-mini-table"><thead><tr><th>Place</th><th class="num">Items</th><th class="num">Bias</th><th class="num">RMSE</th></tr></thead><tbody>'
            + rows.map(([k, n, b, r]) => `<tr><td>${esc(k)}</td><td class="num">${n}</td><td class="num">${fmt(b, 0)}</td><td class="num">${fmt(r, 0)}</td></tr>`).join('') + '</tbody></table></div>';
        h += '</div></div>';
    } else {
        h += `<div class="sat-warn">No model: ${Y.n_used || 0} of ${Y.n_calibration || 0} items usable, at least ${Y.min_fields} needed. See why each item was left out below.</div>`;
    }
    const used = cal.filter(c => c.used).length;
    h += `<h4>Training data (${used} used of ${cal.length})</h4><div style="max-height:380px;overflow:auto"><table class="sat-mini-table"><thead><tr><th>Item</th><th>From</th><th>Season</th><th class="num">Observed${u}</th><th class="num">Predicted (left out)</th><th class="num">Crop found</th><th class="num">Clear dates</th><th class="num">NDVI peak</th><th>Images</th><th></th></tr></thead><tbody>`
        + cal.map((c, i) => `<tr${c.used ? '' : ' class="sat-muted"'}><td>${esc(c.name)}</td><td class="sat-small">${c.kind === 'region' ? esc((T.providers.find(p => p.id === c.source) || { label: c.source }).label) : c.field_from === 'location' ? `<span class="text-warning">trial, location point</span>` : c.field_from === 'plots' ? 'trial, plot GPS' : c.field_from === 'drawn' ? 'trial, drawn field' : c.field_from === 'drawn_here' ? 'trial, field drawn for its location-year' : esc(c.source)}</td>`
            + `<td class="sat-small">${c.kind === 'region' ? esc(c.season_label || SEASONS[c.season] || c.season) + ' ' + esc(c.year) : `${esc(c.start)} – ${esc(c.end)}`}</td><td class="num">${fmt(c.observed, 0)}${c.outliers_removed ? `<br><span class="sat-small sat-muted" title="Plot values left out as outliers">${c.outliers_removed} outlier${c.outliers_removed === 1 ? '' : 's'} out</span>` : ''}</td><td class="num">${c.loo !== null && c.loo !== undefined ? fmt(c.loo, 0) : ''}</td>`
            + `<td class="num">${c.crop_ha !== null && c.crop_ha !== undefined ? `${fmt(c.crop_ha, 1)} ha` : ''}</td><td class="num">${c.n_dates ?? ''}</td><td class="num">${fmt(c.ndvi_max, 2)}</td>`
            + `<td class="sat-small" style="white-space:nowrap">${(c.dates || []).length || ((c.series || {}).date || []).length ? `<a href="#" class="tr-img-toggle" data-i="${i}">${(c.dates || []).length ? `${c.dates.filter(e => e.status === 'used').length} of ${c.dates.length}` : 'curve'} ▸</a>` : ''}</td>`
            + `<td class="sat-small text-warning">${esc(c.reason || '')}</td></tr><tr class="tr-img-row" data-i="${i}" style="display:none"><td colspan="10">${''}</td></tr>`).join('')
        + '</tbody></table></div>';
    h += '<div class="sat-help">Images: the dates used of the image dates found for the item (open it for its curve and every date).</div>';
    if ((R.calibration_skipped || []).length) h += `<details style="margin-top:6px"><summary class="sat-small">${R.calibration_skipped.length} left out before the run</summary><ul class="sat-small">${R.calibration_skipped.map(x => `<li>${esc(x)}</li>`).join('')}</ul></details>`;
    if ((R.notes || []).length) h += `<details style="margin-top:6px"${R.notes.some(n => /location/.test(n)) ? ' open' : ''}><summary class="sat-small"><b>Notes (${R.notes.length})</b></summary><ul class="sat-small">${R.notes.map(n => `<li>${esc(n)}</li>`).join('')}</ul></details>`;
    if (cal.some(c => c.kind === 'region')) h += '<div class="sat-help" style="margin-top:6px">Regional items: the observed yield is the region\'s published average for that season; the satellite curve is the mean of the maize found in the sample squares. Fields better or worse than their municipality are not in the training data, so the model is regional: it ranks fields well when they differ like municipalities do.</div>';
    // save
    if (R.can_save_model) {
        h += R.saved_model_entry
            ? `<div class="alert alert-success" style="margin-top:10px">Saved as the model "<b>${esc(R.saved_model_entry.name)}</b>". Use it in an analysis: <a href="/breeders/satellite">satellite page</a> → Model → Yield → <i>Use a trained model</i>.</div>`
            : '<div class="sat-card" style="margin-top:12px;background:#f8fafc"><h4 style="margin-top:0">Save the model</h4><div class="sat-inline-row"><div><label class="sat-label" for="tr_save_name">Model name</label><input type="text" id="tr_save_name" class="form-control input-sm" maxlength="200" style="min-width:280px" /></div>'
                + '<div style="align-self:flex-end"><button type="button" class="btn btn-primary btn-sm" id="tr_save">Save the model</button></div></div>'
                + '<div class="sat-help">Stored as a Breedbase analysis model with its training data, accuracy, crop and unit; choose it in any analysis.</div><div id="tr_save_msg"></div></div>';
    }
    $('#tr_results').html(h).show();
    if (!R.saved_model_entry) {
        // the name given when the training started (the run's name)
        $('#tr_save_name').val(R.name || `${cropLabel()} yield - ${new Date().toISOString().slice(0, 10)}`);
    }
    if (Y.metrics) drawPlot(cal.filter(c => c.used && c.loo !== null && c.loo !== undefined), u);
}

function drawPlot(pts, unit) {
    if (!pts.length) return;
    const W = 380, H = 320, L0 = 56, B0 = 40, T0 = 12, R0 = 12;
    const all = pts.flatMap(p => [p.observed, p.loo]);
    let lo = Math.min(...all), hi = Math.max(...all);
    const pad = (hi - lo) * 0.08 || 1; lo -= pad; hi += pad;
    const X = v => L0 + (W - L0 - R0) * (v - lo) / (hi - lo), Y = v => H - B0 - (H - T0 - B0) * (v - lo) / (hi - lo);
    const col = { summer: '#d97706', safrinha: '#2563eb', year: '#2b7a4b' };
    let svg = `<svg viewBox="0 0 ${W} ${H}" role="img" aria-label="Observed against predicted yield">`;
    for (let i = 0; i <= 4; i++) {
        const v = lo + (hi - lo) * i / 4;
        svg += `<line x1="${L0}" x2="${W - R0}" y1="${Y(v)}" y2="${Y(v)}" stroke="#eef0f2" /><text x="${L0 - 6}" y="${Y(v) + 4}" font-size="10" text-anchor="end" fill="#6b7280">${fmt(v, 0)}</text>`
            + `<text x="${X(v)}" y="${H - B0 + 14}" font-size="10" text-anchor="middle" fill="#6b7280">${fmt(v, 0)}</text>`;
    }
    svg += `<line x1="${X(lo)}" y1="${Y(lo)}" x2="${X(hi)}" y2="${Y(hi)}" stroke="#9ca3af" stroke-dasharray="4 3" />`;
    pts.forEach(p => {
        const c = p.kind === 'region' ? (col[p.season] || '#2b7a4b') : '#111827';
        svg += `<circle cx="${X(p.observed)}" cy="${Y(p.loo)}" r="4.5" fill="${p.kind === 'region' ? c : '#fff'}" stroke="${c}" stroke-width="1.5"><title>${esc(p.name)}: observed ${fmt(p.observed, 0)}, predicted ${fmt(p.loo, 0)}</title></circle>`;
    });
    svg += `<text x="${(L0 + W - R0) / 2}" y="${H - 6}" font-size="11" text-anchor="middle" fill="#374151">observed${esc(unit.replace(/<[^>]+>/g, ''))}</text><text x="12" y="${(T0 + H - B0) / 2}" font-size="11" text-anchor="middle" fill="#374151" transform="rotate(-90 12 ${(T0 + H - B0) / 2})">predicted, its location-year left out</text></svg>`;
    const kinds = new Set(pts.map(p => (p.kind === 'region' ? p.season : 'trial')));
    const legend = [...kinds].map(k => k === 'trial' ? '<span><svg width="10" height="10"><circle cx="5" cy="5" r="4" fill="#fff" stroke="#111827" /></svg> trials</span>'
        : `<span><svg width="10" height="10"><circle cx="5" cy="5" r="4" fill="${col[k] || '#2b7a4b'}" /></svg> ${esc(SEASONS[k] || k)}</span>`).join(' &nbsp; ');
    $('#tr_plot').html(svg + `<div class="sat-help">${legend}. Each item predicted by a model fitted without its location-year. Dashed: perfect prediction.</div>`);
}

async function saveModel() {
    const name = $('#tr_save_name').val().trim();
    if (!name) { $('#tr_save_msg').html('<span class="text-danger sat-small">Give the model a name.</span>'); return; }
    $('#tr_save').prop('disabled', true).text('Saving…');
    try {
        const r = await postJSON('save_model', { run_id: T.job.runId, name, description: '' });
        T.job.results.saved_model_entry = { id: r.model_id, name: r.name };
        renderResults();
    } catch (err) {
        $('#tr_save').prop('disabled', false).text('Save the model');
        $('#tr_save_msg').html(`<span class="text-danger sat-small">${esc(err.message)}</span>`);
    }
}

/* ---------- earlier trainings ---------- */

async function loadRuns() {
    try { T.runs = (await getJSON('runs')).runs.filter(r => r.kind === 'train'); } catch (e) { T.runs = []; }
    renderRuns();
}

function renderRuns() {
    const rs = T.runs || [];
    $('.tr-runs').html(!rs.length ? '<span class="sat-muted sat-small">No training yet.</span>' : '<table class="sat-mini-table"><tbody>'
        + rs.map(r => `<tr${r.run_id === T.job.runId ? ' style="background:var(--sat-accent-soft)"' : ''}><td><a href="#" class="tr-open" data-id="${esc(r.run_id)}">${esc(r.name || r.run_id)}</a>${r.model_saved && r.model_saved !== r.name ? ` <span class="sat-small">· saved as model <b>${esc(r.model_saved)}</b></span>` : ''}</td>`
            + `<td class="sat-small sat-muted">${new Date(r.created * 1000).toLocaleString()}</td><td class="sat-small">${r.status === 'done' ? '<span class="text-success">done</span>' : r.status === 'failed' ? '<span class="text-danger">failed</span>' : 'running…'}</td></tr>`).join('')
        + '</tbody></table>');
}

/* ---------- events ---------- */

function bind() {
    $('#tr_auto_go').on('click', autoTrain);
    $('#tr_auto_stop').on('click', stopAuto);
    // leaving before the training has started would lose it: the browser asks first
    window.addEventListener('beforeunload', ev => { if (T.auto && T.auto.on) { ev.preventDefault(); ev.returnValue = ''; } });
    // the user takes over: the automatic steps stop
    $('#tr_stepper, .sat-pane').on('click change', e => { if (e.originalEvent) stopAuto(); });
    $('#tr_auto_crop').on('change', function () { $('#tr_crop').val(this.value).trigger('change'); });
    $('#tr_stepper').on('click', 'li', function () { goStep(+$(this).data('step')); });
    $(document).on('click', '.tr-next', function () { goStep(+$(this).data('to')); if (+$(this).data('to') === 2) renderSettings(); });
    $('#tr_crop').on('change', function () { T.crop = this.value; $('#tr_auto_crop').val(T.crop); T.regions = null; T.picked = new Set(); if (!isMaize()) { T.useIbge = false; T.useDataset = true; } else if (!T.useDataset) T.useIbge = true; renderSources(); renderReady(); });
    $('#tr_sources').on('click', '.sat-option', function (e) {
        e.preventDefault();
        if ($(this).hasClass('disabled')) return;
        const k = $(this).data('v');
        T.useIbge = k === 'ibge' || k === 'both';
        T.useDataset = k === 'dataset' || k === 'both';
        renderSources(); renderReady();
    });
    $('#tr_states').on('click', '.sat-seg', function () { const c = String($(this).attr('data-uf')); if (T.ufs.has(c)) T.ufs.delete(c); else if (T.ufs.size < (prov().units_max || 6)) T.ufs.add(c); renderIbge(); });
    $('#tr_provider').on('click', '.sat-seg', function () { const p = String($(this).attr('data-v')); if (p !== T.provider) loadUnits(p); });
    $('#tr_ibge_box').on('click', '#tr_units_retry', e => { e.preventDefault(); loadUnits(T.provider); });
    $('#tr_years').on('click', '.sat-seg', function () { const y = +$(this).data('year'); if (T.years.has(y)) T.years.delete(y); else if (T.years.size < 8) T.years.add(y); renderIbge(); });
    $('#tr_regions_load').on('click', loadRegions);
    $('#tr_regions').on('change', '.tr-region', function () { const k = $(this).data('k'); if (this.checked) T.picked.add(k); else T.picked.delete(k); renderRegions(); renderReady(); });
    $('#tr_regions').on('click', '.tr-top', function () { const n = +$(this).data('n'); T.picked = new Set(T.regions.slice(0, n).map(regionKey)); renderRegions(); renderReady(); });
    $('#tr_ds_box').on('change', '#tr_ds', function () { T.dsId = this.value; T.dsTrait = ''; T.outliers = ''; T.allowShared = false; stopDrawing(); renderDataset(); renderReady(); });
    $('#tr_ds_box').on('change', '#tr_ds_trait', function () { T.dsTrait = this.value; T.outliers = ''; renderDataset(); renderReady(); });
    $('#tr_ds_box').on('change', 'input[name=tr_outliers]', function () { T.outliers = this.value; renderReady(); });
    $('#tr_model').on('change', function () { T.model = this.value; renderReady(); });
    $('#tr_settings').on('change', '.tr-set', function () {
        const k = $(this).data('k'), [, def, min, max] = SETTINGS[k];
        let v = +this.value; if (!isFinite(v)) v = def; v = Math.min(max, Math.max(min, v));
        this.value = v; T.settings[k] = v;
        if (T.regions) renderRegions();
        renderReady();
        if (k === 'min_scene_clear') renderView();
    });
    $('#tr_settings_reset').on('click', () => { T.settings = {}; T.model = 'auto'; renderSettings(); renderReady(); });
    $('#tr_name').on('input', function () { T.name = this.value; });
    $('#tr_run').on('click', startRun);
    $('#tr_img_search').on('click', () => searchImages());
    // while typing: only the box's colour; on leaving it (or Enter): written as YYYY-MM-DD and checked
    $('#tr_periods').on('input', '.tr-per', function () { this.value = this.value.replace(/[^0-9/.-]/g, ''); $(this).css('border-color', !this.value || parseDate(this.value) ? '' : '#d97706'); });
    $('#tr_periods').on('keydown', '.tr-per', function (e) { if (e.key === 'Enter') { e.preventDefault(); $(this).trigger('change'); } });
    $('#tr_periods').on('change', '.tr-per', function () {
        const k = String($(this).data('k')), g = periodGroups().find(x => x.key === k);
        if (!g) return;
        const p = { ...(T.periods[k] || g.def) };
        const d = parseDate(this.value);
        if (d) this.value = d;
        p[$(this).data('w')] = d || this.value.trim();
        if (p.start === g.def.start && p.end === g.def.end) delete T.periods[k]; else T.periods[k] = p;
        renderReady();
    });
    $('#tr_periods').on('click', '.tr-per-reset', function (e) { e.preventDefault(); delete T.periods[String($(this).data('k'))]; $('#tr_periods').data('sig', ''); renderReady(); });
    $(document).on('click', '.tr-draw', function () { startDrawing(String($(this).data('k')), 'tr_draw_map'); });
    $(document).on('click', '.tr-view-draw', function () { startDrawing(String($(this).data('k')), 'tr_view_map'); });
    $(document).on('click', '.tr-undraw', function () {
        const k = String($(this).data('k'));
        if (!confirm('Remove the field drawn for this location and year? Its trials are then placed by the location point again.')) return;
        delete T.drawn[k]; afterFieldChange(k, T.step === 3 ? 'tr_view_map' : 'tr_draw_map');
    });
    $(document).on('click', '.tr-draw-done', finishDrawing);
    $(document).on('click', '.tr-draw-undo', () => { DR.pts.pop(); paintMap(DR.mapId); renderDrawTools(); });
    $(document).on('click', '.tr-draw-cancel', stopDrawing);
    $('#tr_draw_close').on('click', stopDrawing);
    $(document).on('change', '#tr_allow_shared', function () { T.allowShared = this.checked; renderDataset(); renderReady(); });
    $(document).on('keydown', e => {
        if (!DR.key || /input|select|textarea/i.test(e.target.tagName)) return;
        if (e.key === 'Enter' && DR.pts.length >= 3) { e.preventDefault(); finishDrawing(); }
        if (e.key === 'Escape') stopDrawing();
    });
    $('#tr_img_list').on('click', '#tr_img_again', e => { e.preventDefault(); searchImages(); });
    $('#tr_img_list').on('change', '.tr-item-use', function () { const it = T.plan.items[+$(this).data('i')]; if (this.checked) EX.items.delete(it.id); else EX.items.add(it.id); renderPlan(); renderView(); renderReady(); });
    $('#tr_img_list').on('click', '.tr-item-open', function (e) { e.preventDefault(); openItem(+$(this).data('i')); });
    $('#tr_img_view').on('click', '#tr_item_toggle', () => { const it = T.plan.items[T.plan.open]; if (EX.items.has(it.id)) EX.items.delete(it.id); else EX.items.add(it.id); renderPlan(); renderView(); renderReady(); });
    $('#tr_img_view').on('click', '#tr_view_close', () => { abortView(); T.plan.open = null; renderPlan(); renderView(); });
    $('#tr_img_view').on('click', '.tr-place, .tr-sq', function () { V.place = +$(this).attr('data-p'); renderView(); measurePlace(); });
    $('#tr_img_view').on('change', '#tr_view_all', function () { V.showAll = this.checked; renderView(); measurePlace(); });
    $('#tr_img_view').on('click', '.tr-pic', function () {
        const it = T.plan.items[T.plan.open], set = picSet(it.id, V.place), id = String($(this).data('s'));
        if (set.has(id)) set.delete(id); else set.add(id);
        renderView(); renderPlan(); renderReady();
    });
    $(document).on('click', '.tr-goto', function (e) { e.preventDefault(); const n = +$(this).data('to'); goStep(n); if (n === 2) renderSettings(); });
    $(document).on('click', '.tr-img-toggle', function (e) {
        e.preventDefault();
        const i = +$(this).data('i'), row = $(`.tr-img-row[data-i="${i}"]`), c = ((T.job.results || {}).yield || {}).calibration[i];
        if (!row.is(':visible')) row.find('td').html(itemImages(c));
        row.toggle();
        $(this).html($(this).html().replace(/[▸▾]/, row.is(':visible') ? '▾' : '▸'));
    });
    $(document).on('click', '#tr_save', saveModel);
    $(document).on('click', '.tr-open', function (e) { e.preventDefault(); history.replaceState(null, '', `?run=${encodeURIComponent($(this).data('id'))}`); openRun($(this).data('id')); });
    $(document).on('click', '.tr-runs-refresh', loadRuns);
}

async function init() {
    bind();
    try {
        const [c, st] = await Promise.all([getJSON('crops'), getJSON('train_regions')]);
        T.crops = c.crops; T.crop = c.preferred || (c.crops[0] || {}).species || '';
        applyUnits(st);
    } catch (err) { $('#tr_sources_msg').html(`<span class="text-danger sat-small">${esc(err.message)}</span>`); }
    [thisYear - 1, thisYear - 2, thisYear - 3].forEach(y => T.years.add(y));
    T.useIbge = isMaize(); T.useDataset = !isMaize();
    renderCrops();
    renderSources();
    renderSettings();
    renderReady();
    loadRuns();
    const run = new URLSearchParams(location.search).get('run');
    if (run && /^sat_\d+_\d+$/.test(run)) openRun(run); else goStep(1);
}

$(init);
