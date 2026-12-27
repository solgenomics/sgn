import test from 'tape';
import { AUTO, rankProviders, chooseUnits, chooseRegions, weakItems } from '../source/modules/satellite_auto.js';

const providers = [{ id: 'nass', available: 1 }, { id: 'ibge', available: 1 }, { id: 'eurostat', available: 0 }, { id: 'fao', available: 1 }];

test('automatic training: source of statistics', t => {
    t.deepEqual(rankProviders(providers, [{ country: 'USA', trials: 1 }, { country: 'Brazil', trials: 30 }]), [{ id: 'ibge', country: 'Brazil' }, { id: 'nass', country: 'USA' }, { id: 'fao', country: '' }], 'country with most trials first, the others in case it is down');
    t.equal(rankProviders(providers, [{ country: 'France', trials: 9 }, { country: 'USA', trials: 1 }])[0].id, 'nass', 'a source not set up is skipped');
    t.deepEqual(rankProviders(providers.slice().reverse(), []).map(p => p.id), ['ibge', 'nass', 'fao'], 'the national source comes last');
    t.deepEqual(rankProviders([], []), [], 'no source');
    t.end();
});

// 4 states x 2 seasons x 5 years x 20 regions
const rows = [];
['PR', 'MT', 'GO', 'XX'].forEach((unit, u) => ['summer', 'safrinha'].forEach(season => [2020, 2021, 2022, 2023, 2024].forEach(year => {
    for (let i = 0; i < 20; i++) rows.push({ code: `${unit}${i}`, unit, season, year, yield: 3000 + 300 * i + 100 * u, share: unit === 'XX' ? 0.001 : 0.1 + i / 100, planted_ha: 1000, sow: ['a', 'b'] });
})));

test('automatic training: regions', t => {
    const by = {}; rows.forEach(r => { (by[r.unit] = by[r.unit] || []).push(r); });
    t.deepEqual(chooseUnits(by, 6).map(u => u.unit).sort(), ['GO', 'MT', 'PR'], 'states where the crop is common');
    const { rows: got } = chooseRegions(rows);
    t.equal(got.length, AUTO.maxRegions, 'as many as the server takes');
    t.equal(new Set(got.map(r => `${r.code}|${r.year}|${r.season}`)).size, got.length, 'no repeats');
    const count = k => got.reduce((o, r) => ({ ...o, [r[k]]: (o[r[k]] || 0) + 1 }), {});
    t.ok(Object.values(count('year')).every(n => n >= 20), 'every year');
    t.ok(Object.values(count('season')).every(n => n >= 60), 'both seasons');
    t.ok(Object.values(count('code')).every(n => n <= AUTO.perRegion), 'no region dominates');
    t.ok(got.some(r => r.yield < 4500) && got.some(r => r.yield > 7500), 'low and high yields');
    t.equal(chooseRegions([{ ...rows[0], yield: 5 }]).rows.length, 0, 'unbelievable yields left out');
    t.equal(chooseRegions(rows.slice(0, 5).map(r => ({ ...r, share: null }))).rows.length, 5, 'a source without areas still works');
    t.end();
});

test('automatic training: items with few images', t => {
    const item = (id, n, o = {}) => ({ id, places: [{ searched: true, error: '', scenes: Array.from({ length: n }, (x, i) => ({ date: `d${i}`, tile_cloud: 10 })), ...o }] });
    const items = [item('a', 20), item('b', 2), item('c', 0), item('d', 0, { error: 'down' })];
    t.deepEqual(weakItems(items, 1), ['c', 'b'], 'few clear dates; a failed search is not held against the item');
    t.deepEqual(weakItems(items, 3), ['c'], 'never below the minimum');
    t.end();
});
