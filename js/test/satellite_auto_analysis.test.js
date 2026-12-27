import test from 'tape';
import { trialSeason, chooseCrop, choosePeriod, chooseModels, chooseYieldModel } from '../source/modules/satellite_auto_analysis.js';

const today = '2026-06-30';
const trial = (id, planting, o = {}) => ({ trial_id: id, name: `T${id}`, species: 'Zea mays', planting, harvest: null, plots_with_coordinates: 10, drawn_field: 0, ...o });

test('whole job: season of a trial', t => {
    t.deepEqual(trialSeason(trial(1, '2025-10-01', { harvest: '2026-02-20' }), today), { start: '2025-09-16', end: '2026-03-07' }, 'planting to harvest, with a margin');
    t.equal(trialSeason(trial(1, '2026-03-01'), today).end, today, 'a season going on ends today');
    t.equal(trialSeason(trial(1, '2026-06-01'), today), null, 'planted too recently');
    t.equal(trialSeason(trial(1, '2015-10-01'), today), null, 'before the satellite');
    t.equal(trialSeason(trial(1, '2025-10-01', { plots_with_coordinates: 0 }), today), null, 'no field');
    t.equal(trialSeason(trial(1, '2025-10-01', { harvest: '2035-01-01' }), today).end, '2026-05-29', 'an impossible harvest date is not used');
    t.end();
});

test('whole job: crop', t => {
    const s = [{ id: 1, trials: [trial(1, '2025-10-01', { species: 'Zea mays subsp. mays' }), trial(2, null, { species: 'Glycine max' }), trial(3, null, { species: 'Glycine max' })] }];
    t.equal(chooseCrop(s, ['Glycine max', 'Zea mays'], 'Glycine max', today).crop, 'Zea mays', 'trials with a field count first');
    t.equal(chooseCrop([{ id: 1, trials: [] }], ['Glycine max'], 'Glycine max', today).crop, 'Glycine max', 'no trial: the crop of the site');
    t.end();
});

test('whole job: one period for all locations', t => {
    const sites = [
        { id: 1, trials: [trial(1, '2025-10-01', { harvest: '2026-02-20' }), trial(2, '2023-10-01', { harvest: '2024-02-20' })] },
        { id: 2, trials: [trial(3, '2023-09-20', { harvest: '2024-02-10' }), trial(4, '2023-09-20', { harvest: '2024-02-10', plots_with_coordinates: 90 })] },
        { id: 3, trials: [] }];
    const p = choosePeriod(sites, 'Zea mays', today);
    t.deepEqual(Object.keys(p.trials), ['1', '2'], 'the season most locations share, before the latest one');
    t.equal(p.trials[1].trial_id, 2, 'the trial of that season');
    t.equal(p.trials[2].trial_id, 4, 'the trial with most plots');
    t.deepEqual([p.start, p.end], ['2023-03-07', '2024-03-06'].map((d, i) => (i ? d : p.start)), 'ends after the last harvest');
    t.ok((Date.parse(p.end) - Date.parse(p.start)) / 86400000 >= 365, 'a whole year for maize');
    t.equal(choosePeriod([sites[0]], 'Zea mays', today).trials[1].trial_id, 1, 'one location: its latest season');
    const none = choosePeriod([sites[2]], 'Zea mays', today);
    t.deepEqual([none.start, none.end, none.trials], ['2025-06-30', today, {}], 'no field: the last 12 months');
    t.end();
});

test('whole job: models', t => {
    const field = { targets: 1, plots: 1, country: 'Brazil' }, point = { targets: 0, plots: 0, country: 'Brazil' };
    t.deepEqual(chooseModels([point], 'Zea mays', true), { models: { crop_map: true, yield: true, indices: false, field_crop: false }, mapAreas: true }, 'maize needs no field');
    t.deepEqual(chooseModels([field], 'Nicotiana tabacum', true).models, { crop_map: false, yield: true, indices: true, field_crop: true }, 'tobacco fields in Brazil are checked');
    t.notOk(chooseModels([{ ...field, country: 'USA' }], 'Nicotiana tabacum', true).models.field_crop, 'not where the model was not trained');
    t.notOk(Object.values(chooseModels([point], 'Glycine max', true).models).some(Boolean), 'another crop without a field: nothing can run');
    const m = (id, r2, crop = 'Zea mays', n = 50) => ({ id, properties: { crop, metrics: { r2, n } } });
    t.equal(chooseYieldModel([m(1, 0.5), m(2, 0.7), m(3, 0.9, 'Glycine max'), m(4, 0.95, 'Zea mays', 8)], 'Zea mays').id, 2, 'the best validated model of the crop');
    t.equal(chooseYieldModel([m(1, 0.1)], 'Zea mays'), null, 'a poor model is not used');
    t.end();
});
