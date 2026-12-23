// Trait summary statistics on the dataset detail page (issue #5507).
// Reuses the Quality Control tool's boxplot and per-location statistics table,
// so the page expects the same element ids: #trait_boxplot and #outlier_table.
import { drawBoxplot, populateOutlierTable } from './qualitycontrol.js';

const TRAIT_COLUMN = /\|[^|]+:\d{7}$/;

export function init(datasetId) {
    const select = jQuery('#trait_summary_select');
    const status = jQuery('#trait_summary_status');
    const results = jQuery('#trait_summary_results');
    let rows = null;
    let loading = false;

    function load() {
        if (rows || loading) return;
        loading = true;
        status.text('Loading phenotypes...').show();
        jQuery.ajax({
            url: '/ajax/dataset/retrieve/' + datasetId + '/phenotypes',
            success: function (r) {
                loading = false;
                if (r.error) {
                    status.text(r.error);
                    return;
                }
                const matrix = r.phenotypes || [];
                if (matrix.length < 2) {
                    status.text('This dataset has no phenotype data.');
                    return;
                }
                const header = matrix[0];
                rows = matrix.slice(1).map(fields => {
                    const row = {};
                    header.forEach((key, n) => {
                        const v = fields[n];
                        row[key] = v === null || v === undefined ? '' : String(v);
                    });
                    return row;
                });
                const traits = header.filter(h => TRAIT_COLUMN.test(h));
                if (!traits.length) {
                    status.text('This dataset has no traits.');
                    return;
                }
                select.empty().append('<option disabled selected value="">Select a trait</option>');
                traits.forEach(t => select.append(jQuery('<option>', { value: t, text: t })));
                status.hide();
                select.prop('disabled', false);
            },
            error: function () {
                loading = false;
                status.text('Error retrieving the phenotypes of this dataset.');
            }
        });
    }

    select.on('change', function () {
        const trait = select.val();
        if (!trait || !rows) return;
        const data = rows.filter(row => row[trait] !== '');
        results.show();
        // One box per trial, like the rows of the table: a location observed in
        // several years (or trials) must not be pooled into a single box.
        const trialNames = {};
        data.forEach(row => { trialNames[row.studyDbId] = row.studyName; });
        drawBoxplot(data, trait, 1.5, false, undefined, undefined, {
            groupBy: row => row.studyDbId,
            groupLabel: id => trialNames[id] || id,
            yLabel: 'Trial',
            rowHeight: 45
        });
        populateOutlierTable(data, trait);
    });

    // The section starts collapsed: fetch the phenotypes only once it is opened.
    const container = document.getElementById('trait_summary_container');
    if ('IntersectionObserver' in window) {
        const observer = new IntersectionObserver(entries => {
            if (entries.some(e => e.isIntersecting)) {
                observer.disconnect();
                load();
            }
        });
        observer.observe(container);
    } else {
        load();
    }
}
