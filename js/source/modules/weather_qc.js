/*
 * Quality checks of the weather page (see CXGN::Weather::QC for the checks of the server).
 *
 * The server removes impossible values and values outside the limits of the
 * location, and lists them in qc.items / day.qc. Here:
 *   qcReason(item)          the reason in words, temperatures in the unit shown (°C / °F)
 *   dryCheck(days, nbs, n)  the one check that needs other stations: a gauge with 0 mm for n
 *                           days or more while the nearby gauges measured rain (blocked or broken)
 *   mergeQc(a, b)           the qc of a rain gauge and of its temperature station
 */

import { num, median, addDays, toT, toDD, tUnit } from './weather_breeding.js';

export const VAR_LABEL = { tmax: 'Max temperature', tmin: 'Min temperature', tmean: 'Mean temperature', rain: 'Rain', rh: 'Humidity',
    wind_mean: 'Wind', gust_max: 'Gust', radiation: 'Radiation' };
const TEMP_VARS = ['tmax', 'tmin', 'tmean'];
const RAIN_VARS = ['rain', 'rain_hours'];
const VAR_UNIT = { rain: 'mm', rh: '%', wind_mean: 'km/h', gust_max: 'km/h', radiation: 'MJ/m²' };

const t1 = c => { const x = toT(c); return x === null ? '–' : (Math.round(x * 10) / 10) + ' ' + tUnit(); };
const d1 = c => { const x = toDD(c); return x === null ? '–' : (Math.round(x * 10) / 10) + ' ' + tUnit(); };

// the removed value in the unit shown
export function qcValue(item) {
    if (TEMP_VARS.includes(item.var)) return t1(item.value);
    return item.value + (VAR_UNIT[item.var] ? ' ' + VAR_UNIT[item.var] : '');
}

export function qcReason(item) {
    const lim = item.limit;
    const u = VAR_UNIT[item.var] ? ' ' + VAR_UNIT[item.var] : '';
    switch (item.rule) {
        case 'world_record': return 'beyond the world temperature records';
        case 'tmin_above_tmax': return 'minimum above maximum';
        case 'below': return lim === 0 ? 'negative' : 'below ' + lim + u;
        case 'above': return 'above ' + lim + u + ' (world record)';
        case 'top_of_atmosphere': return 'above the radiation at the top of the atmosphere (' + lim + ' MJ/m² for this latitude and day)';
        case 'tmax_high': case 'tmin_high': return 'above ' + t1(lim);
        case 'tmax_low': case 'tmin_low': return 'below ' + t1(lim);
        case 'rain_day': return 'more than ' + lim + ' mm in one day';
        case 'dtr': return 'max − min below ' + d1(lim) + ' (broken sensor?)';
        case 'jump': return 'jump of more than ' + d1(lim) + ' from the day before and after';
        case 'stuck': return 'same value for ' + lim + ' days in a row (stuck sensor?)';
        case 'dry': return '0 mm for ' + lim + ' days while the nearby gauges measured ' + item.nb_mm + ' mm (blocked gauge?)';
        case 'derived': return 'removed with the max / min temperature';
        default: return item.reason || '';
    }
}

// the rain of a gauge, from the rain gauge; temperature etc. from the temperature station
export function mergeQc(rainQc, tempQc) {
    const keep = (qc, rain) => ((qc && qc.items) || []).filter(i => RAIN_VARS.includes(i.var) === rain);
    const items = keep(rainQc, true).concat(keep(tempQc, false)).sort((a, b) => (a.date < b.date ? -1 : a.date > b.date ? 1 : 0));
    return Object.assign({}, rainQc || tempQc || {}, {
        items,
        impossible: items.filter(i => i.level === 'impossible').length,
        suspect: items.filter(i => i.level === 'suspect').length,
    });
}

/*
 * days: the days of the gauge (sorted, with rain in mm); nbs: the days of the nearby gauges
 * ([days, ...]); minDays: weather_qc_dry_days. A run of at least minDays complete days with
 * 0 mm, while the median of the neighbours that observed at least 80% of the run measured
 * 10 mm or more on at least 2 days, is removed (the rain becomes missing). Returns
 * { days (copies of the changed days), items }.
 */
export function dryCheck(days, nbs, minDays) {
    const items = [];
    if (!minDays || !nbs.length) return { days, items };
    const nbBy = nbs.map(list => { const by = {}; (list || []).forEach(d => { by[d.date] = d; }); return by; });
    const out = days.slice();
    let run = [];
    const flush = () => {
        if (run.length >= minDays) {
            const totals = [];
            nbBy.forEach(by => {
                const vals = run.map(i => by[out[i].date]).filter(d => d && d.complete !== 0 && num(d.rain) !== null).map(d => num(d.rain));
                if (vals.length >= 0.8 * run.length) totals.push({ mm: vals.reduce((a, v) => a + v, 0), wet: vals.filter(v => v >= 1).length });
            });
            const mm = median(totals.map(x => x.mm));
            const wet = median(totals.map(x => x.wet));
            if (mm !== null && mm >= 10 && wet >= 2) {
                run.forEach(i => {
                    const d = Object.assign({}, out[i]);
                    const item = { var: 'rain', value: 0, level: 'suspect', rule: 'dry', limit: run.length, nb_mm: Math.round(mm) };
                    d.qc = (d.qc || []).concat([item]);
                    d.rain = null;
                    out[i] = d;
                    items.push(Object.assign({ date: d.date }, item));
                });
            }
        }
        run = [];
    };
    out.forEach((d, i) => {
        const r = num(d.rain);
        if (r === 0 && d.complete !== 0) {
            if (run.length && addDays(out[run[run.length - 1]].date, 1) !== d.date) flush();    // a gap in the dates ends the run
            run.push(i);
        }
        else flush();
    });
    flush();
    return { days: out, items };
}
