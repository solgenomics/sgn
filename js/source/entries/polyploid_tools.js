/**
 * Tools for polyploids (/tools/polyploid)
 *
 * Linkage map and QTL (MAPpoly, QTLpoly, polyqtlR), dosage-aware GWAS
 * (GWASpoly, AGHmatrix), dosage calling (updog, fitPoly, ClusterCall) and
 * tuber image traits (TubAR). Runs are background jobs: the page can be
 * closed; ?run_id= reopens a run (job list, email, My runs).
 *
 * Page: mason/tools/polyploid/index.mas; API: /ajax/polyploid/*.
 *
 * @author Chris Simoes <ccs263@cornell.edu>
 */

import { progressHtml, timeBarHtml, clock, bare, scoreOf, thresholdOf, qtlList, gametes, scanGroups, scanSvg, scanAt, mapSvg, homologSvg, effectColor, funnelHtml } from '../modules/polyploid-views.js';

// the Upload Genotypes wizard calls jQuery.noConflict(): the global $ is gone
const $ = window.jQuery;
const SVGNS = 'http://www.w3.org/2000/svg';
const COLORS = ['#2b7a4b', '#2563eb', '#d97706', '#9333ea', '#dc2626', '#0891b2', '#65a30d', '#db2777', '#4b5563', '#b45309', '#0f766e', '#7c3aed'];
const WF_LABEL = { linkage_qtl: 'Linkage map & QTL', gwas: 'GWAS', dosage: 'Call dosages', tubar: 'Tuber images', refmap: 'Reference linkage map', crossplan: 'Plan a mapping cross', dihaploid: 'Induce dihaploids', dhselect: 'Select dihaploids', mas: 'Marker-assisted selection', updog: 'Dosage calling (updog)', fitpoly: 'Dosage calling (fitPoly)', clustercall: 'Dosage calling (ClusterCall)' };
const SRC_LABEL = { field: 'field', nirs: 'NIRS', imagery: 'drone imagery', image_analysis: 'image analysis' };

const state = {
    wf: null, family: null, dataset: null, protocols: [], traits: [], traitFilter: 'all',
    check: null, runId: null, poll: null, packages: {}
};

/** HTML escape */
export function esc(s) {
    return String(s === undefined || s === null ? '' : s).replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
}

function alertBox(type, html) { return '<div class="alert alert-' + type + '">' + html + '</div>'; }

function get(url, data) {
    return new Promise((resolve, reject) => {
        $.ajax({ url: url, data: data || {}, dataType: 'json' })
            .done(r => (r && r.error) ? reject(Object.assign(new Error(r.error), { response: r })) : resolve(r))
            .fail(x => reject(new Error('Request failed (' + x.status + ')')));
    });
}

function post(url, data, isForm) {
    return new Promise((resolve, reject) => {
        $.ajax(Object.assign({ url: url, method: 'POST', data: data, dataType: 'json' }, isForm ? { processData: false, contentType: false } : {}))
            .done(r => (r && r.error) ? reject(Object.assign(new Error(r.error), { response: r })) : resolve(r))
            .fail(x => reject(new Error('Request failed (' + x.status + ')')));
    });
}

function num(id, dflt) {
    const v = parseFloat($('#' + id).val());
    return isNaN(v) ? dflt : v;
}

function fmt(x, d) {
    if (x === null || x === undefined || x === '' || isNaN(x)) return '';
    return Number(x).toFixed(d === undefined ? 2 : d);
}

function asList(x) { return x === null || x === undefined ? [] : Array.isArray(x) ? x : [x]; }

/** R writes data frames as arrays of rows (jsonlite); a single row may come as an object */
function rows(x) { return asList(x); }

// ---------------------------------------------------------------------------
// navigation
// ---------------------------------------------------------------------------

function goTo(step) {
    step = Number(step);
    if (step === 4) runCheck();
    $('.pp-step').hide();
    $('.pp-step[data-step=' + step + ']').show();
    $('#pp_stepper li').each(function() {
        const s = Number($(this).data('step'));
        $(this).toggleClass('active', s === step).toggleClass('done', s < step);
    });
    window.scrollTo(0, 0);
}

function setWorkflow(wf) {
    state.wf = wf;
    $('#pp_workflows .bb-choice').removeClass('on');
    $('#pp_workflows .bb-choice[data-wf=' + wf + ']').addClass('on');
    $('.pp-wf').hide();
    $('.pp-wf-' + wf).show();
    $('#pp_step1_next').prop('disabled', false).text('Next: data');
    if (wf === 'tubar') loadTubarSources();
    if (wf === 'refmap') loadCatalogue();
    if (wf === 'linkage_qtl' && !state.maps) loadStoredMaps().then(defaultMapSource);
    if (wf === 'linkage_qtl' && state.dataset && !state.family) autoFamily();
    if (wf === 'crossplan' || wf === 'dihaploid' || wf === 'dhselect' || wf === 'mas') loadParentLists();
    if (wf === 'mas' && !state.masSets) loadMasSets().then(defaultMasSet);
    renderTraits();
    refreshOptionCards();
    renderSummary();
}

// workflows that run from a list (or every sample): the dataset is asked only on request
const DATASET_ASK = {
    crossplan: ['Add a dataset', 'Optional: to compare the trait values of the parents, or to take the candidate parents from it.'],
    dhselect: ['Use a dataset', 'Instead of a list: its 2x accessions are the putative dihaploids.'],
    mas: ['Add a dataset', 'Optional: to test whether the markers follow a trait, or to take the accessions from it.'],
    dosage: ['Choose a dataset', 'Optional: to call only its accessions, not every sample of the protocol.']
};

/** can the current workflow use a dataset, with what is chosen so far? */
function datasetPossible() {
    if (state.wf === 'linkage_qtl' || state.wf === 'gwas') return true;
    if (state.wf === 'dhselect') return !$('#pp_s_list').val();
    if (state.wf === 'dosage') return dosageFromProtocol();
    return !!DATASET_ASK[state.wf];
}

/** is the dataset card open? */
function datasetOpen() {
    return datasetPossible() && (!DATASET_ASK[state.wf] || !!(state.datasetAsked || {})[state.wf] || !!$('#pp-app').data('dataset-id'));
}

/** the dataset and traits of this analysis: one ticked for another workflow is not used unseen */
function usedDataset() { return datasetOpen() ? state.dataset : null; }
function usedTraits() { return usedDataset() ? state.traits.filter(t => t.on) : []; }

function renderDatasetAsk() {
    const ask = DATASET_ASK[state.wf];
    const open = datasetOpen();
    $('#pp_dataset_card').toggle(open);
    $('#pp_dataset_ask').toggle(!!ask && !open && datasetPossible());
    if (ask) { $('#pp_dataset_ask button b').text(ask[0]); $('#pp_dataset_ask .pp-muted').text(ask[1]); }
    $('#pp_dataset_close').toggle(!!ask && !$('#pp-app').data('dataset-id'));
    $('#pp_traits_card').toggle(!!usedDataset() && ['gwas', 'linkage_qtl', 'crossplan', 'mas'].includes(state.wf));
}

function refreshOptionCards() {
    $('.pp-app .bb-option').each(function() {
        $(this).toggleClass('on', $(this).find('input').is(':checked'));
    });
    const qe = $('input[name=pp_qtl_engine]:checked').val();
    $('.pp-qtl-qtlpoly').toggle(qe === 'qtlpoly');
    $('.pp-qtl-polyqtlR').toggle(qe === 'polyqtlR');
    const stepwise = $('input[name=pp_q_strategy]:checked').val() === 'stepwise';
    $('.pp-q-step').toggle(stepwise);
    $('#pp_q_rounds').closest('label').toggle(true);
    const perm = $('#pp_q_threshold .bb-seg.on').data('v') === 'permutation';
    $('.pp-q-perm').toggle(perm);
    $('.pp-q-thr-help').text(perm ? 'Genome-wide thresholds from the null distribution of the score statistic (QTLpoly permutations): the significance levels below are genome-wide (QTLpoly: forward 0.20, backward 0.05). Slower: one scan per simulation.'
        : 'p-values of the score statistic at each position (QTLpoly defaults: forward 0.01, backward 0.0001).');
    const grouping = $('input[name=pp_grouping]:checked').val();
    $('.pp-rf-only').toggle(grouping === 'rf');
    $('.pp-genome-only').toggle(grouping === 'chromosome');
    $('.pp-ref-only').toggle(grouping === 'reference');
    if (grouping === 'reference' && !state.maps) loadStoredMaps();
    const rsrc = refSource();
    $('.pp-r-catalogue').toggle(rsrc === 'catalogue');
    $('.pp-r-file').toggle(rsrc === 'file');
    $('.pp-r-combine').toggle(rsrc === 'combine');
    if (state.wf === 'refmap' && rsrc === 'combine') loadCombine();
    const de = $('input[name=pp_dosage_engine]:checked').val();
    $('.pp-dosage-updog').toggle(de === 'updog');
    $('#pp_dosage_file_help').text({
        updog: 'VCF (.vcf or .vcf.gz) with read counts per sample (AD, or RA and AO).',
        fitpoly: 'CSV or tab separated table with columns MarkerName, SampleName, X, Y (or ratio).',
        clustercall: 'CSV of theta values: first column the marker, then one column per sample (family and both parents).'
    }[de] || '');
    if (de === 'clustercall') $('#pp_d_ploidy').val('4');
    const fromProtocol = dosageFromProtocol();
    $('.pp-dosage-array').toggle(de === 'fitpoly' || de === 'clustercall');
    const newVcf = de === 'updog' && dosageSource() === 'newvcf';
    $('.pp-d-src-protocol').toggle(fromProtocol);
    $('.pp-d-src-newvcf').toggle(newVcf);
    $('.pp-d-src-file').toggle(de !== 'updog');
    renderDatasetAsk();
    $('.pp-x-2x').toggle($('#pp_x_ploidy').val() === '2');
    $('.pp-x-4x').toggle($('#pp_x_ploidy').val() === '4');
    // a stored map replaces the family, the genotypes and the MAPpoly settings
    const stored = state.wf === 'linkage_qtl' && mapSource() === 'stored';
    const ref = state.wf === 'linkage_qtl' && mapSource() === 'reference';
    $('.pp-map-new').toggle(!stored && !ref);
    $('.pp-map-ref').toggle(ref);
    const from = genoFrom();
    $('.pp-geno-newvcf').toggle(from === 'newvcf');
    $('.pp-geno-counts').toggle(from === 'counts');
    $('.pp-geno-calls').toggle(from === 'calls');
    $('.pp-map-stored').toggle(stored);
    if (state.wf) $('.pp-newmap.pp-wf-' + state.wf).toggle(!stored);
    $('#pp_d_p1, #pp_d_p2').attr('placeholder', fromProtocol ? 'accession name' : 'name in the file');
    renderPopulation();
}

/** ', 4x', or the label of a species without one ploidy (sugarcane: ', aneuploid') */
function ploidyText(m) { return m.ploidy_label ? ', ' + m.ploidy_label : m.ploidy ? ', ' + m.ploidy + 'x' : ''; }

/** reference maps (and MAPpoly maps) that can group and order a new map */
function fillRefMapSelect() {
    const sel = $('#pp_m_refmap');
    const cur = sel.val() || state.refMapWanted;
    const maps = (state.maps || []).slice().sort((a, b) => (a.kind === 'reference' ? 0 : 1) - (b.kind === 'reference' ? 0 : 1));
    if (!maps.length) { sel.html('<option value="">No map stored yet: store a reference map first</option>'); return; }
    sel.html('<option value="">Choose a map...</option>' + maps.map(m => '<option value="' + m.map_id + '">' + esc(m.name) + ' (' + (m.kind === 'reference' ? 'reference' : 'MAPpoly')
        + (m.species ? ', ' + m.species : '') + ploidyText(m) + ', ' + m.n_groups + ' groups, ' + m.n_markers + ' markers)</option>').join(''));
    if (cur && maps.find(m => String(m.map_id) === String(cur))) sel.val(String(cur));
}

// ---------------------------------------------------------------------------
// reference linkage maps: catalogue for the species of the database, or upload
// ---------------------------------------------------------------------------

function refSource() { return $('#pp_r_source .bb-seg.on').data('v') || 'catalogue'; }

/** maps and protocols that can be combined by chromosome position */
function loadCombine() {
    if (!state.maps) { loadStoredMaps().then(renderCombine); return; }
    renderCombine();
}

function renderCombine() {
    const maps = asList(state.maps), on = combineMaps();
    $('#pp_r_maps').html(!maps.length ? alertBox('info', 'No map is stored yet: store a published map, or save a MAPpoly map from its results.')
        : '<div class="bb-options">' + maps.map(m => '<label class="bb-option' + (on.includes(String(m.map_id)) ? ' on' : '') + '"><input type="checkbox" name="pp_r_map" value="' + m.map_id + '"' + (on.includes(String(m.map_id)) ? ' checked' : '') + ' />'
            + '<span class="bb-option-title">' + esc(m.name) + '</span><span class="bb-option-text"><i>' + esc(m.species || '') + '</i>' + esc(ploidyText(m)) + ' &middot; ' + esc(m.n_markers) + ' markers, ' + esc(m.n_groups) + ' groups &middot; '
            + (m.kind === 'reference' ? (m.with_physical ? esc(m.with_physical) + ' with chromosome position' : 'no positions: needs a protocol with the same marker names') : 'positions of its protocol' + (m.protocol ? ' ' + esc(m.protocol) : '')) + '</span></label>').join('') + '</div>');
    const cur = $('#pp_r_protocol').val();
    $('#pp_r_protocol').html('<option value="">None: only combine the maps</option>' + asList(state.protocols).filter(p => p.n_markers > 0).map(p =>
        '<option value="' + p.protocol_id + '">' + esc(p.name) + ' (' + esc(p.n_markers) + ' markers)</option>').join('')).val(cur || '');
}

function combineMaps() { return $('input[name=pp_r_map]:checked').map(function() { return this.value; }).get(); }

function loadCatalogue() {
    if (state.catalogue) { renderCatalogue(); return; }
    get('/ajax/polyploid/reference_catalogue').then(r => { state.catalogue = r; renderCatalogue(); })
        .catch(e => $('#pp_r_entries').html(alertBox('danger', esc(e.message))));
}

function renderCatalogue() {
    const r = state.catalogue;
    const sp = asList(r.species);
    $('#pp_r_species_list').html(sp.map(x => '<option value="' + esc(x.species) + '">').join(''));
    if (!$('#pp_r_species_in').val() && sp.length) $('#pp_r_species_in').val(sp[0].species);
    $('#pp_r_species').html(!sp.length ? 'No species found in the database.'
        : sp[0].preferred ? 'This database is for <b><i>' + esc(sp[0].species) + '</i></b> (preferred species of the site): maps of this species and genus are offered.'
        : 'This database holds accessions of ' + sp.slice(0, 5).map(x => '<i>' + esc(x.species) + '</i> (' + x.n_accessions + ')').join(', ') + ': maps of these species and genera are offered.');
    const entries = asList(r.entries);
    const card = e => '<label class="bb-option' + (state.refEntry === e.id ? ' on' : '') + (e.available ? '' : ' disabled') + '"><input type="radio" name="pp_r_entry" value="' + esc(e.id) + '"' + (e.available ? '' : ' disabled') + (state.refEntry === e.id ? ' checked' : '') + ' />'
        + '<span class="bb-option-title">' + esc(e.name) + ' <span class="pp-muted">' + asList(e.species).map(x => '<i>' + esc(x) + '</i>').join(', ') + esc(ploidyText(e)) + '</span>'
        + (e.match === 'species' ? ' <span class="bb-pill bb-pill-ok">your species</span>' : e.match === 'genus' ? ' <span class="bb-pill">same genus</span>' : '')
        + (e.stored_map_id ? ' <span class="bb-pill bb-pill-open">already stored</span>' : '') + '</span>'
        + '<span class="bb-option-text">' + esc(e.population || '') + (e.n_markers ? ' &middot; ' + e.n_markers + ' markers, ' + e.n_groups + ' groups' : '')
        + (e.markers ? '<br>Markers: ' + esc(e.markers) : '') + '<br>' + esc(e.citation || '') + (e.doi ? ' <a href="https://doi.org/' + esc(e.doi) + '" target="_blank">doi:' + esc(e.doi) + '</a>' : '')
        + '<br><span class="pp-muted pp-r-src">Source: ' + (/^https?:\/\//.test(e.source_label || '') ? '<a href="' + esc(e.source_label) + '" target="_blank" title="' + esc(e.source_label) + '">' + esc(e.source_label.replace(/^https?:\/\/([^/]+).*$/, '$1')) + '</a>' : esc(e.source_label || ''))
            + (e.license ? ' &middot; ' + esc(e.license) : '') + '</span>'
        + (e.warning ? '<br><span class="text-warning"><span class="glyphicon glyphicon-warning-sign"></span> ' + esc(e.warning) + '</span>' : '')
        + (e.stored_map_id ? '<br><a href="/cview/map.pl?map_id=' + e.stored_map_id + '" target="_blank">Open the stored copy</a>' : '')
        + (e.available ? '' : '<br><b>Not available on this server.</b>') + '</span></label>';
    // only maps of the species (or genus) of this database are offered
    const h = entries.length ? '<div class="bb-options pp-r-list">' + entries.map(card).join('') + '</div>'
        : alertBox('info', 'No published map in the catalogue is for the species of this database. Upload a map from a paper or a colleague with the template (<i>Upload a map</i>).');
    $('#pp_r_entries').html(h);
    renderSummary();
}

/** results of a reference map run: what was read and changed, then store */
/** how the maps and the genotypes were joined, chromosome by chromosome */
function combineHtml(runId, res) {
    const c = res.combine, ch = rows(c.chromosomes), conf = rows(c.conflicts), skip = rows(c.skipped);
    const table = (cols, body) => '<div class="bb-table-wrap" style="margin-bottom:12px"><table class="bb-table"><thead><tr>' + cols.map(x => '<th>' + x + '</th>').join('') + '</tr></thead><tbody>'
        + body.map(r => '<tr>' + r.map(x => '<td>' + (x === null || x === undefined ? '' : x) + '</td>').join('') + '</tr>').join('') + '</tbody></table></div>';
    return '<div class="bb-card"><h3>How the maps were combined</h3><div class="bb-stats">' + stat(c.from_maps, 'markers of the maps') + stat(c.between, 'added between them')
        + stat(c.beyond, 'added beyond the maps') + stat(c.n_conflicts, 'conflicts') + '</div>'
        + '<p class="bb-help"><b>Added</b> markers get their cM from their base pairs. <b>Beyond</b> the first or last mapped marker of a chromosome the cM are a guess, from the average rate. A <b>conflict</b> is a marker whose place on a map differs from the genome by more than 5 cM: the genome position is used.</p>'
        + table(['Map', 'Markers', 'With position', 'Same names as the genotypes', 'Groups used'], rows(c.maps).map(x => [esc(x.map) + (x.other_assembly ? ' <span class="bb-pill bb-pill-bad">other assembly</span>' : ''), x.markers, x.with_position, c.genotypes ? x.shared_names : '-', x.groups_used + ' of ' + x.groups]))
        + table(['Chromosome', 'Maps', 'Markers', 'Of the maps', 'Added', 'Beyond', 'Order agrees with the genome', 'Length (cM)'], ch.map(x => [esc(x.chrom), '<span title="' + esc(x.groups) + '">' + x.maps + '</span>', x.markers, x.from_maps, x.between, x.beyond, pct(x.agree), fmt(x.length_cM, 1)]))
        + (skip.length ? '<details><summary>' + skip.length + ' linkage group(s) not used</summary>' + table(['Map', 'Group', 'Markers', 'Reason'], skip.map(x => [esc(x.map), esc(x.group), x.markers, esc(x.reason)])) + '</details>' : '')
        + (conf.length ? '<details><summary>Conflicts' + (c.n_conflicts > conf.length ? ' (the ' + conf.length + ' largest of ' + c.n_conflicts + ')' : '') + '</summary>' + table(['Marker', 'Map', 'Group', 'cM on the map', 'Chromosome', 'Base pair', 'Difference (cM)', 'Problem'], conf.map(x => [esc(x.marker), esc(x.map), esc(x.group), fmt(x.map_cM, 1), esc(x.chrom), x.bp, x.difference_cM === null || x.difference_cM === undefined ? '' : fmt(x.difference_cM, 1), esc(x.problem)])) + '</details>' : '')
        + ((res.files || {}).conflicts ? '<div class="pp-files">' + fileLink(runId, res.files.conflicts, 'All conflicts (CSV)') + '</div>' : '') + '</div>';
}

function refmapHtml(runId, res, meta) {
    const m = res.map || {};
    const ref = res.reference || {};
    const notes = m.notes || {};
    const cols = m.columns || {};
    const groups = rows(m.groups);
    const head = rows(m.head);
    let h = (res.combine ? combineHtml(runId, res) : '') + '<div class="bb-card"><h3>' + (res.combine ? 'Combined linkage map' : 'Reference linkage map') + '</h3><div class="bb-stats">' + stat(m.n_markers, 'markers') + stat(m.n_groups, 'linkage groups')
        + stat(fmt(m.length_cM, 0) + ' cM', 'total length') + stat(m.with_physical, 'with physical position') + '</div>'
        + (res.combine ? '' : '<p class="bb-help">Columns read: ' + ['marker', 'group', 'cM', 'chrom', 'bp'].filter(k => cols[k]).map(k => '<b>' + esc(k) + '</b> &larr; <code>' + esc(cols[k]) + '</code>').join(', ')
        + '. ' + (notes.rows_in ? notes.rows_in + ' rows in the file' : '') + (notes.duplicated_markers ? ', ' + notes.duplicated_markers + ' duplicated marker(s) kept once' : '')
        + (notes.rows_without_position ? ', ' + notes.rows_without_position + ' row(s) without a position left out' : '')
        + (notes.positions_from_names ? ', chromosome and position read from ' + notes.positions_from_names + ' marker name(s)' : '')
        + (notes.group_names ? '; group names normalised (' + asList(notes.group_names).slice(0, 6).map(esc).join(', ') + (asList(notes.group_names).length > 6 ? ', ...' : '') + ')' : '') + '.</p>')
        + '<div class="bb-table-wrap"><table class="bb-table"><thead><tr><th>Group</th><th>Markers</th><th>Length (cM)</th><th>Largest gap (cM)</th><th>With physical position</th></tr></thead><tbody>'
        + groups.map(g => '<tr><td>' + esc(g.group) + '</td><td>' + g.n_markers + '</td><td>' + fmt(g.length_cM, 1) + '</td><td>' + fmt(g.max_gap_cM, 1) + '</td><td>' + g.with_physical + '</td></tr>').join('')
        + '</tbody></table></div>'
        + (head.length ? '<details><summary>First rows</summary><div class="bb-table-wrap"><table class="bb-table"><thead><tr><th>group</th><th>marker</th><th>cM</th><th>chrom</th><th>bp</th></tr></thead><tbody>'
            + head.map(x => '<tr><td>' + esc(x.group) + '</td><td>' + esc(x.marker) + '</td><td>' + esc(x.cM) + '</td><td>' + esc(x.chrom) + '</td><td>' + esc(x.bp) + '</td></tr>').join('') + '</tbody></table></div></details>' : '')
        + '<div class="pp-files">' + fileLink(runId, (res.files || {}).map, 'Normalised map (CSV)') + '</div></div>';
    const saved = (meta || {}).saved_map_id;
    h += '<div class="bb-card"><h3>Store the map in Breedbase</h3><div id="pp_r_save_box">'
        + (saved ? alertBox('success', 'Stored as map ' + saved + ': <a href="/cview/map.pl?map_id=' + saved + '" target="_blank">open it in the map viewer</a>.')
            : '<p class="bb-help">Stored as a genetic map (map viewer, BrAPI /maps), with the normalised table archived. It then appears under <i>Group and order by a reference linkage map</i> in <b>Linkage map &amp; QTL</b>.</p>'
            + '<div class="form-inline pp-form-row"><label>Name <input class="form-control" id="pp_r_save_name" size="40" value="' + esc(ref.name || '') + '" /></label></div>'
            + '<label style="width:100%">Description <input class="form-control" id="pp_r_save_desc" style="width:100%" placeholder="optional: written from the citation and source when empty" /></label>'
            + '<p><button class="btn btn-primary" id="pp_r_save" data-run="' + esc(runId) + '"><span class="glyphicon glyphicon-floppy-disk"></span> Store the map</button></p>')
        + '<div id="pp_r_save_msg"></div></div></div>';
    return h;
}

// ---------------------------------------------------------------------------
// plan a mapping cross
// ---------------------------------------------------------------------------

// status of a cross: label, pill, letter and colour of the matrix cell
const X_STATUS = {
    works: ['Set seed before', 'bb-pill-ok', '+', '#bbe5c8'],
    expected: ['Expected to work', 'bb-pill-open', '(+)', '#e3f4e8'],
    unknown: ['Unknown', '', '?', '#f3f4f6'],
    few: ['Too few pollinations', 'bb-pill-warn', 'few', '#fef3c7'],
    same_group: ['Same group: expected to fail', 'bb-pill-bad', '(S)', '#fbd5d5'],
    fertility: ['Fertility problem', 'bb-pill-bad', 'F', '#fde2c8'],
    failed: ['Failed', 'bb-pill-bad', '\u2013', '#f8c9a4'],
    incompatible: ['Incompatible (S)', 'bb-pill-bad', 'S', '#f3a6a6'],
    ebn: ['Different EBN', 'bb-pill-bad', 'E', '#d9c8f0'],
    ploidy: ['Different ploidy', 'bb-pill-bad', 'P', '#cbd5e1']
};

function loadParentLists() {
    if (state.parentLists) return Promise.resolve();
    state.parentLists = true;
    return get('/list/available').then(lists => {
        const ok = asList(lists).filter(l => l[5] === 'accessions');
        $('.pp-x-lists').html('<option value="">' + (ok.length ? 'Choose a list' : 'no accession list yet') + '</option>'
            + ok.map(l => '<option value="' + l[0] + '">' + esc(l[1]) + ' (' + l[3] + ')</option>').join(''));
        renderSummary();
    }).catch(() => { state.parentLists = false; $('.pp-x-lists').html('<option value="">lists could not be loaded</option>'); });
}

function pct(x) { return x === null || x === undefined ? '' : fmt(100 * x, 0) + '%'; }

function xPill(s) { const x = X_STATUS[s] || [s, '']; return '<span class="bb-pill ' + x[1] + '">' + esc(x[0]) + '</span>'; }

/** selfing of a parent: what the records show, then what the S rule expects */
export function selfText(p, ploidy) {
    const level = p.ploidy || ploidy;
    if (p.self === 'compatible') return 'self-compatible (set seed when selfed)' + (level === 2 ? ', e.g. Sli' : '');
    if (p.self === 'incompatible') return 'self-incompatible (no seed when selfed)' + (p.self_conflict ? '; the S alleles would allow ' + pct(p.self_pollen) + ' of the pollen: check fertility' : '');
    if (level === 2) return 'not tested; expected self-incompatible, unless it carries Sli';
    if (p.self_pollen !== null && p.self_pollen !== undefined) return 'not tested; ' + pct(p.self_pollen) + ' of its own pollen accepted by the S alleles';
    return level === 4 ? 'not tested; usually self-compatible at 4x' : 'not tested';
}

/** results of a crossplan run: ranked crosses, female x male matrix, parents, family size */
export function crossPlanHtml(runId, res) {
    const pairs = rows(res.pairs);
    const parents = rows(res.parents);
    const dirs = rows(res.directions);
    const groups = asList(res.groups);
    const k = res.counts || {};
    const fam = res.family || {};
    const geno = pairs.some(p => p.markers !== null && p.markers !== undefined);
    // pairs of different ploidy are no mapping family: only in the matrix
    const shown = pairs.filter(p => p.status !== 'ploidy');
    const withS = pairs.some(p => p.pollen !== null && p.pollen !== undefined);
    const traits = asList(res.traits);
    const idx = {};
    parents.forEach((p, i) => { idx[p.name] = i; });
    const good = pairs.filter(p => p.rank <= 2).length;
    const traitCell = (p, t) => {
        const a = asList(t.values)[idx[p.female_name]];
        const b = asList(t.values)[idx[p.male_name]];
        return a === null || a === undefined || b === null || b === undefined ? '' : fmt(a, 1) + ' / ' + fmt(b, 1);
    };
    let h = '<div class="bb-card"><h3>Crosses for a mapping family (' + esc(res.ploidy) + 'x)</h3><div class="bb-stats">' + stat(parents.length, 'parents') + stat(res.n_pairs, 'possible crosses')
        + stat(good, 'worked or expected to work') + stat(k.used || 0, 'crossing records used') + stat(k.no_result || 0, 'records without a result') + '</div>'
        + '<p class="bb-help">Each pair is shown in its better direction (female &times; male). Order: whether the cross can be made'
        + (res.n_targets ? ', then your markers that segregate' : '') + (geno ? ', then the share of the genome where both parents segregate, then the less similar parents.' : ', then by name.') + '</p>'
        + '<div class="bb-table-wrap"><table class="bb-table"><thead><tr><th>#</th><th>Female &times; male</th><th>Can it be made?</th>' + (withS ? '<th title="Share of the pollen accepted, from the S alleles">Pollen accepted</th>' : '') + (res.n_s_markers ? '<th title="S-locus markers with another dosage / compared">S markers different</th>' : '') + '<th>Related</th>'
        + (res.n_targets ? '<th>Your markers segregating</th>' : '')
        + (geno ? '<th title="Share of the 5 Mb windows with a segregating marker, female / male">Genome covered (F / M)</th><th title="Segregating in the female only / in the male only / in both">Segregating markers (F / M / both)</th><th>Similarity</th>' : '')
        + traits.map(t => '<th>' + esc(t.trait.replace(/\|.*$/, '')) + ' (F / M)</th>').join('') + '<th title="Flowers to pollinate for the progeny wanted">Flowers needed</th></tr></thead><tbody>'
        + shown.slice(0, 50).map(p => '<tr><td>' + p.order + '</td><td><b>' + esc(p.female_name) + ' &times; ' + esc(p.male_name) + '</b></td><td>' + xPill(p.status) + '<div class="pp-muted">' + esc(p.reason)
            + (p.flowers || p.seeds ? ' ' + esc(p.seeds || 0) + ' seeds from ' + esc(p.flowers || '?') + ' flowers.' : '') + '</div></td>'
            + (withS ? '<td>' + pct(p.pollen) + '</td>' : '') + (res.n_s_markers ? '<td>' + (p.s_compared ? p.s_different + ' / ' + p.s_compared : '') + '</td>' : '')
            + '<td>' + esc(p.relation === 'none' ? 'no' : p.relation === 'unknown' ? '' : p.relation) + '</td>'
            + (res.n_targets ? '<td title="' + esc(p.target_text || '') + '">' + (p.targets === null || p.targets === undefined ? '' : p.targets + ' / ' + res.n_targets) + '</td>' : '')
            + (geno ? '<td>' + (p.coverage_p1 === null || p.coverage_p1 === undefined ? '' : pct(p.coverage_p1) + ' / ' + pct(p.coverage_p2)) + '</td><td>'
                + (p.markers ? p.seg_p1 + ' / ' + p.seg_p2 + ' / ' + p.seg_both : '<span class="pp-muted">no genotypes</span>') + '</td><td>' + pct(p.similarity) + '</td>' : '')
            + traits.map(t => '<td>' + traitCell(p, t) + '</td>').join('')
            + '<td>' + (p.flowers_needed ? p.flowers_needed + (p.rate_source === 'all records' ? '<div class="pp-muted">from the mean of all records</div>' : '') : '') + '</td></tr>').join('')
        + '</tbody></table></div>' + (shown.length > 50 || shown.length < pairs.length ? '<p class="pp-muted">' + (shown.length > 50 ? 'The first 50 crosses. ' : '') + (shown.length < pairs.length ? 'Pairs of different ploidy are left out here. ' : '') + 'The CSV has all ' + res.n_pairs + '.</p>' : '')
        + (traits.length ? '<p class="pp-muted">Trait values do not change the order: two parents with the same value can still carry different QTL alleles, because both are heterozygous.</p>' : '')
        + '<div class="pp-files">' + fileLink(runId, (res.files || {}).crosses, 'Crosses (CSV)') + fileLink(runId, (res.files || {}).parents, 'Parents (CSV)') + fileLink(runId, 'records.csv', 'Crossing records used (CSV)') + '</div></div>';

    // matrix female x male
    const cell = {};
    dirs.forEach(d => { cell[d.female + '_' + d.male] = d; });
    const selfTxt = { compatible: 'SC', incompatible: 'SI', unknown: '' };
    h += '<div class="bb-card"><h3>Which parents cross</h3><p>' + Object.keys(X_STATUS).map(s => '<span class="pp-x-key"><span class="pp-x-cell" style="background:' + X_STATUS[s][3] + '">' + X_STATUS[s][2] + '</span> ' + esc(X_STATUS[s][0]) + '</span>').join(' ')
        + ' <span class="pp-x-key"><span class="pp-x-cell">SC</span> self-compatible</span> <span class="pp-x-key"><span class="pp-x-cell">SI</span> self-incompatible (in brackets: expected, not tested)</span></p>'
        + '<div class="bb-table-wrap pp-x-matrix"><table><thead><tr><th>Female \\ male</th>' + parents.map(p => '<th><span>' + esc(p.name) + '</span></th>').join('') + '</tr></thead><tbody>'
        + parents.map(f => '<tr><th>' + esc(f.name) + '</th>' + parents.map(m => {
            if (f.stock_id === m.stock_id) return '<td class="pp-x-self" title="' + esc(f.name + ' selfed: ' + selfText(f, res.ploidy)) + '">' + (selfTxt[f.self] || ((f.ploidy || res.ploidy) === 2 ? '(SI)' : '')) + '</td>';
            const d = cell[f.stock_id + '_' + m.stock_id] || {};
            const x = X_STATUS[d.status] || ['', '', '', '#fff'];
            return '<td style="background:' + x[3] + '" title="' + esc(f.name + ' x ' + m.name + ': ' + (d.reason || '')) + '">' + x[2] + '</td>';
        }).join('') + '</tr>').join('') + '</tbody></table></div>';
    if (groups.length) {
        h += '<h4>Incompatibility groups</h4><p class="bb-help">Parents that probably carry the same S genotype. Cross between groups, not inside one.</p><ul>'
            + groups.map(g => '<li><b>' + esc(g.id) + '</b>: ' + asList(g.members).map(esc).join(', ')
                + (asList(g.conflict).length ? ' <span class="pp-warn">Contradictory: ' + asList(g.conflict).map(esc).join(', ') + ' set seed. Check these records (names, contamination); the group is not used to predict other crosses.</span>' : '') + '</li>').join('') + '</ul>';
    }
    h += '</div>';

    // parents
    const st = { proven: 'fertile', suspect: 'possible sterility', unknown: 'no evidence' };
    h += '<div class="bb-card"><h3>Parents</h3><div class="bb-table-wrap"><table class="bb-table"><thead><tr><th>Parent</th><th>Ploidy</th><th>EBN</th><th>S alleles</th><th>As female</th><th>As male</th><th>Self-incompatibility</th>' + (groups.length ? '<th>Group</th>' : '')
        + (geno ? '<th>Heterozygous markers</th>' : '') + '</tr></thead><tbody>' + parents.map(p => '<tr><td><a href="/stock/' + p.stock_id + '/view" target="_blank">' + esc(p.name) + '</a>' + (p.source ? '<div class="pp-muted">dihaploid of ' + esc(p.source) + '</div>' : '') + '</td><td>' + (p.ploidy ? esc(p.ploidy) + 'x' : '<span class="pp-muted">not recorded</span>') + '</td><td>' + (p.ebn ? esc(p.ebn) : '<span class="pp-muted">unknown</span>') + '</td><td>' + esc(p.s_genotype || '') + '</td>'
            + [p.female, p.male].map(x => '<td class="' + (x === 'suspect' ? 'pp-warn' : x === 'proven' ? 'pp-okc' : 'pp-muted') + '">' + st[x] + '</td>').join('')
            + '<td>' + esc(selfText(p, res.ploidy)) + '</td>' + (groups.length ? '<td>' + esc(p.group || '') + '</td>' : '') + (geno ? '<td>' + pct(p.heterozygous) + '</td>' : '') + '</tr>').join('')
        + '</tbody></table></div></div>';

    // family size
    const sizes = asList(fam.sizes);
    h += '<div class="bb-card"><h3>How many progeny</h3><p>For <b>' + esc(fam.n_progeny) + '</b> progeny you need about <b>' + esc(fam.seeds_needed) + '</b> seeds, if ' + pct(fam.germination) + ' of them become a plant in the trial.</p>'
        + '<div class="bb-table-wrap"><table class="bb-table"><thead><tr><th>QTL explains</th>' + sizes.map(n => '<th>' + n + ' progeny</th>').join('') + '<th>Progeny for 80% power</th></tr></thead><tbody>'
        + asList(fam.power).map(p => '<tr><td>' + pct(p.h2) + ' of the variance</td>' + asList(p.power).map(v => '<td' + (v >= 0.8 ? ' class="pp-okc"' : '') + '>' + pct(v) + '</td>').join('') + '<td><b>' + esc(p.needed || '> 2000') + '</b></td></tr>').join('')
        + '</tbody></table></div><p class="pp-muted">Approximate chance to detect one QTL at p = 0.0001 per position (about genome-wide 5%), with markers that follow it fully; real power is lower where the genome is not covered. The variance is that of the accession means, so better replication makes the same QTL explain more.</p></div>';
    return h;
}

/** results of a dihaploid run: clones, S alleles of the dihaploids, records, next steps */
export function dihaploidHtml(runId, res) {
    const clones = rows(res.clones);
    const targets = asList(res.targets);
    const types = asList(res.s_types);
    const recs = asList(res.records);
    const nt = res.n_targets || 0;
    const het = clones.some(c => c.heterozygous_dh !== null && c.heterozygous_dh !== undefined);
    const ind = asList(res.inducers).map(i => esc(i.name)).join(', ');
    const ebn = asList(res.ebn);
    let h = '<div class="bb-card"><h3>4x clones &times; ' + ind + '</h3><p class="bb-help">To get <b>' + esc(res.n_parents) + '</b> good dihaploids per clone with 95% confidence'
        + (nt ? ', all with the wanted alleles' : '') + (res.usable < 1 ? ', when ' + pct(res.usable) + ' of the dihaploids are good enough as parents' : '') + '. Clones that need fewer flowers come first.</p>'
        + '<div class="bb-table-wrap"><table class="bb-table"><thead><tr><th>4x clone (female)</th>' + (nt ? '<th>Dihaploids with all wanted alleles</th>' : '')
        + '<th>Dihaploids to produce</th><th>Flowers to pollinate</th>' + (het ? '<th title="Expected share of heterozygous markers in a dihaploid">Heterozygosity expected (4x now)</th>' : '') + '</tr></thead><tbody>'
        + clones.map((c, i) => '<tr><td><a href="/stock/' + c.stock_id + '/view" target="_blank"><b>' + esc(c.name) + '</b></a></td>'
            + (nt ? '<td>' + (c.carry === null || c.carry === undefined ? '<span class="pp-muted">not genotyped</span>' : pct(c.carry)) + '<div class="pp-muted">'
                + rows(targets[i]).filter(t => t.dosage !== null && t.dosage !== undefined).map(t => esc(t.marker + ' ' + t.allele) + ': ' + t.dosage + ' of 4 copies, ' + pct(t.carry)).join('<br>') + '</div></td>' : '')
            + '<td>' + (c.dihaploids ? c.dihaploids : c.carry === 0 ? '<span class="pp-warn">a wanted allele is missing</span>' : '?') + '</td><td>'
            + (c.flowers ? '<b>' + c.flowers + '</b><div class="pp-muted">' + fmt(100 * c.rate, 2) + ' per 100 flowers, from ' + esc(c.rate_source) + '</div>' : '<span class="pp-muted">no rate</span>') + '</td>'
            + (het ? '<td>' + pct(c.heterozygous_dh) + (c.heterozygous_4x !== null && c.heterozygous_4x !== undefined ? ' <span class="pp-muted">(' + pct(c.heterozygous_4x) + ')</span>' : '') + '</td>' : '') + '</tr>').join('')
        + '</tbody></table></div><div class="pp-files">' + fileLink(runId, (res.files || {}).clones, 'Clones (CSV)') + fileLink(runId, 'records.csv', 'Induction crosses (CSV)') + '</div></div>';
    if (ebn.length) {
        const pill = { works: ['Seed can develop', 'bb-pill-ok'], hybrids: ['Hybrids develop too', 'bb-pill-warn'], fails: ['Expected to fail', 'bb-pill-bad'], unknown: ['EBN unknown', ''] };
        h += '<div class="bb-card"><h3>Will the cross work? (EBN)</h3><div class="bb-table-wrap"><table class="bb-table"><thead><tr><th>Clone &times; inducer</th><th>EBN</th><th>Expected</th><th>Why</th></tr></thead><tbody>'
            + ebn.map(e => '<tr><td>' + esc(e.clone) + ' &times; ' + esc(e.inducer) + '</td><td>' + esc(e.clone_ebn || '?') + ' &times; ' + esc(e.inducer_ebn || '?') + '</td><td><span class="bb-pill ' + pill[e.status][1] + '">' + pill[e.status][0]
                + '</span></td><td>' + esc(e.reason) + '</td></tr>').join('') + '</tbody></table></div></div>';
    }
    h += '<div class="bb-card"><h3>S alleles of the dihaploids</h3>' + (types.length
        ? '<div class="bb-table-wrap"><table class="bb-table"><thead><tr><th>4x clone</th><th>S genotypes of its dihaploids</th><th>Two of them with the same S genotype</th></tr></thead><tbody>'
            + types.map(t => '<tr><td>' + esc(t.clone) + ' <span class="pp-muted">' + esc(t.alleles) + '</span></td><td>' + asList(t.types).map(x => '<b>' + esc(x.type) + '</b> ' + pct(x.share)).join(', ') + '</td><td>' + pct(t.same) + '</td></tr>').join('')
            + '</tbody></table></div><p class="bb-help">Two dihaploids with the same S genotype do not cross. Pairs that share no allele accept all the pollen.</p>'
        : '<p class="bb-help">No S genotype is recorded for these clones (<code>s_locus_genotype</code>, e.g. S1S2S3S4). Two dihaploids of one clone have the same S genotype in at least 17% of the pairs, and then do not cross: keep several per clone, and cross dihaploids of different clones.</p>') + '</div>';
    if (recs.length) {
        h += '<div class="bb-card"><h3>Induction crosses already made</h3><div class="bb-table-wrap"><table class="bb-table"><thead><tr><th>Clone &times; inducer</th><th>Crosses</th><th>Flowers</th><th>Fruits</th><th>Seeds</th><th>Dihaploids (2x)</th><th>Hybrids</th><th>Not screened</th><th>Dihaploids per 100 flowers</th></tr></thead><tbody>'
            + recs.map(r => '<tr><td>' + esc(r.clone) + ' &times; ' + esc(r.inducer) + '</td>' + ['crosses', 'flowers', 'fruits', 'seeds', 'dihaploids', 'hybrids', 'unscreened'].map(k => '<td>' + esc(r[k]) + '</td>').join('')
                + '<td>' + (r.per_flower === null || r.per_flower === undefined ? '' : fmt(100 * r.per_flower, 2)) + '</td></tr>').join('') + '</tbody></table></div></div>';
    }
    h += '<div class="bb-card"><h3>From the seed to a 2x parent</h3><ol>'
        + '<li><b>Embryo spot:</b> with an inducer homozygous for the spot (e.g. IVP101), discard the spotted seeds: they are hybrids. Seeds without a spot are only putative dihaploids.</li>'
        + '<li><b>Ploidy:</b> confirm 2x (flow cytometry or chloroplast counts).</li>'
        + '<li><b>Breedbase:</b> add each dihaploid as progeny of the cross, with <code>ploidy_level</code> 2. The next plan then uses your own rate.</li>'
        + '<li><b>Fertility:</b> most dihaploids are male sterile: check the pollen, and use them as females first. Most are also self-incompatible.</li>'
        + '<li><b>Selection:</b> genotype them with 2x calls and open <b>Select dihaploids</b>: inducer DNA, <i>Sli</i> and your wanted alleles.</li>'
        + '<li><b>2x crosses:</b> the selected ones go to the planner as a list.</li></ol>'
        + '<button type="button" class="btn btn-default" data-wf="dhselect" data-go="2"><span class="glyphicon glyphicon-filter"></span> Select dihaploids</button> '
        + '<button type="button" class="btn btn-default" data-wf="crossplan" data-go="2" data-ploidy="2"><span class="glyphicon glyphicon-grain"></span> Plan 2x crosses</button></div>';
    return h;
}

// result of the test of a putative dihaploid
const DH_STATUS = {
    clean: ['No foreign DNA found', 'bb-pill-ok'],
    untested: ['Not tested', ''],
    partial: ['Some inducer DNA', 'bb-pill-warn'],
    foreign: ['Alleles not of the clone', 'bb-pill-warn'],
    hybrid: ['Hybrid with the inducer', 'bb-pill-bad'],
    mismatch: ['Not from this cross', 'bb-pill-bad'],
    no_genotype: ['No genotypes', '']
};
const SLI_TEXT = { yes: ['Carrier', 'bb-pill-ok'], no: ['No', ''], part: ['Markers disagree', 'bb-pill-warn'], unknown: ['No call', ''] };

/** copies of the wanted alleles; one that the clone lacks came from elsewhere */
function copiesHtml(list) {
    return rows(list).map(m => esc(m.marker + ' ' + m.allele) + ': ' + (m.copies === null || m.copies === undefined ? 'no call' : m.copies + ' of 2')
        + (m.copies > 0 && m.clone === 0 ? ' <span class="pp-warn">(not in the clone)</span>' : '')).join('<br>');
}

/** results of a dhselect run: the dihaploids, tested and ranked, to choose from */
export function dhSelectHtml(runId, res) {
    const dh = rows(res.dihaploids);
    const count = s => dh.filter(d => d.status === s).length;
    const sli = res.n_sli > 0;
    const nt = res.n_targets || 0;
    const has = v => v !== null && v !== undefined;
    let h = '<div class="bb-card"><h3>Dihaploids</h3><div class="bb-stats">' + stat(dh.length, 'putative dihaploids') + stat(count('clean'), 'no foreign DNA')
        + stat(count('partial') + count('foreign'), 'some foreign DNA') + stat(count('hybrid') + count('mismatch'), 'hybrids or mixed samples')
        + (sli ? stat(dh.filter(d => d.sli === 'yes').length, 'Sli carriers') : '') + stat(dh.filter(d => d.proposed).length, 'proposed') + '</div>'
        + '<p class="bb-help">Ticked: nothing against them' + (sli || nt ? ', and they carry every allele you asked for' : '') + '. Change the selection as you like.'
        + (sli ? ' A marker only predicts <i>Sli</i>: confirm self-compatibility by selfing, and record the selfs in Breedbase, where the planner reads them.' : '') + '</p>'
        + '<div class="bb-table-wrap"><table class="bb-table" id="pp_dh_table"><thead><tr><th></th><th>Dihaploid</th><th>4x clone &times; inducer</th><th>Origin</th>' + (sli ? '<th><i>Sli</i></th>' : '')
        + (nt ? '<th>Wanted alleles</th>' : '') + '<th>EBN</th><th>S alleles</th><th>Heterozygous</th><th>Markers called</th></tr></thead><tbody>'
        + dh.map((d, i) => {
            const st = DH_STATUS[d.status] || [d.status, ''];
            const why = [];
            if (has(d.inducer_dna)) why.push('inducer allele at ' + fmt(100 * d.inducer_dna, 1) + '% of ' + d.n_inducer + ' markers');
            else if (has(d.not_from_clone)) why.push('another allele at ' + fmt(100 * d.not_from_clone, 1) + '% of ' + d.n_clone + ' markers');
            if (d.chromosomes) why.push('chromosomes: ' + d.chromosomes);
            const sl = SLI_TEXT[d.sli] || SLI_TEXT.unknown;
            return '<tr><td><input type="checkbox" class="pp-dh-cb" value="' + esc(d.name) + '"' + (d.proposed ? ' checked' : '') + ' /></td><td><a href="/stock/' + d.stock_id + '/view" target="_blank"><b>' + esc(d.name) + '</b></a>'
                + (has(d.ploidy) ? '' : '<div class="pp-warn">ploidy not recorded</div>') + '</td><td>' + esc(d.clone || '?') + ' &times; ' + esc(d.inducer || '?') + '</td><td><span class="bb-pill ' + st[1] + '">' + esc(st[0]) + '</span><div class="pp-muted">' + why.map(esc).join('<br>') + '</div></td>'
                + (sli ? '<td><span class="bb-pill ' + sl[1] + '">' + sl[0] + '</span><div class="pp-muted">' + copiesHtml(asList(res.sli_detail)[i]) + '</div></td>' : '')
                + (nt ? '<td>' + (has(d.targets) ? '<b>' + d.targets + ' of ' + nt + '</b>' : '') + '<div class="pp-muted">' + copiesHtml(asList(res.target_detail)[i]) + '</div></td>' : '')
                + '<td>' + esc(d.ebn) + '</td><td>' + esc(d.s_genotype) + '</td><td>' + pct(d.heterozygous) + '</td><td>' + pct(d.called) + '</td></tr>';
        }).join('') + '</tbody></table></div><div class="pp-files">' + fileLink(runId, (res.files || {}).dihaploids, 'Dihaploids (CSV)') + '</div></div>';
    return h + '<div class="bb-card"><h3>Plan crosses with the selected dihaploids</h3><p class="bb-help">Saves them as an accession list and opens the planner at 2x, which checks ploidy, EBN, S alleles and the crosses already made. It takes 2 to 60 parents.</p>'
        + '<div class="form-inline pp-form-row"><label>List name <input class="form-control" id="pp_dh_list" size="40" value="' + esc('Selected dihaploids ' + String(runId || '').replace(/^pp_/, '')) + '" /></label> '
        + '<button type="button" class="btn btn-primary" id="pp_dh_save"><span class="glyphicon glyphicon-grain"></span> Save list and plan 2x crosses (<span id="pp_dh_n"></span>)</button></div><div id="pp_dh_msg"></div></div>';
}

function countSelected() {
    const n = $('.pp-dh-cb:checked').length;
    $('#pp_dh_n').text(n);
    $('#pp_dh_save').prop('disabled', n < 2 || n > 60);
}

/** a new list of accessions; resolves to its id, with the lists of the page read again */
function newAccessionList(name, desc, names) {
    let id = null;
    return post('/list/new', { name: name, desc: desc }).then(r => {
        id = r.list_id;
        if (!id) throw new Error('The list could not be created: is there one with this name already?');
        return post('/list/add/bulk', { list_id: id, elements: names.join('\t') });
    }).then(() => get('/list/type/' + id + '/accessions')).then(() => {
        state.parentLists = false;
        return loadParentLists();
    }).then(() => id);
}

// ---------------------------------------------------------------------------
// marker-assisted selection and the trait marker catalogue
// ---------------------------------------------------------------------------

const TM_STATUS = {
    candidate: ['Candidate', ''], published: ['Published', 'bb-pill-warn'], validated: ['Validated here', 'bb-pill-ok'], unreliable: ['Not reliable here', 'bb-pill-bad']
};
const TM_FIELDS = [
    ['name', 'Marker name *', 'as in the publication or the assay'], ['species', 'Species *', 'Solanum tuberosum'], ['gene', 'Gene', 'e.g. Sli'], ['trait', 'Trait *', 'e.g. self-compatibility'],
    ['favorable_allele', 'Allele to select', 'nucleotide, or band'], ['assay', 'Assay', 'KASP, SCAR, SNP array...'], ['primers', 'Primers', 'F: ACGT...; R: ACGT... (KASP: allele 1, allele 2, common)', 1], ['sequence', 'Sequence around the SNP', 'ACGT[A/G]ACGT', 1], ['ploidy', 'Works at ploidy', '2, 4'],
    ['chrom', 'Chromosome', ''], ['position', 'Position (bp)', ''], ['reference_genome', 'Reference genome', 'e.g. DM v6.1'],
    ['citation', 'Citation', 'authors, year, journal'], ['doi', 'DOI', '10.xxxx/...'], ['germplasm', 'Tested in', 'germplasm where it was shown to work'], ['notes', 'Notes', '']
];

function tmPill(s) { const x = TM_STATUS[s] || [s, '']; return s ? '<span class="bb-pill ' + x[1] + '">' + esc(x[0]) + '</span>' : ''; }
function pval(p) { return p === null || p === undefined ? '' : p < 0.001 ? Number(p).toExponential(1) : fmt(p, 3); }
const bareTrait = bare;

/** results of a mas run: markers, their tests, accessions by copies of the wanted alleles */
export function masHtml(runId, res) {
    const mk = rows(res.markers);
    const acc = rows(res.accessions);
    const tests = rows(res.tests);
    const need = x => x.need || asList(res.min_copies)[0] || 1;    // older runs: one number for every marker
    const nReq = res.n_required || mk.length;
    const nPref = mk.length - nReq;
    const near = acc.filter(a => a.called && a.required_ok === nReq - 1).length;
    const name = x => esc(x.marker) + ' <span class="pp-muted">' + esc(x.nucleotide || x.allele) + '</span>';
    let h = '<div class="bb-card"><h3>Markers</h3><div class="bb-table-wrap"><table class="bb-table pp-mk-table"><thead><tr><th>Marker and wanted allele</th><th>Gene</th><th>Trait</th><th>Status</th><th>Position</th><th>Rule</th><th>Accessions with enough copies</th></tr></thead><tbody>'
        + mk.map(x => '<tr><td>' + name(x) + '</td><td>' + esc(x.gene) + '</td><td>' + esc(x.trait) + '</td><td>' + (tmPill(x.status) || '<span class="pp-muted">not in the catalogue</span>') + '</td><td>' + esc(x.chrom) + ':' + esc(x.pos) + '</td><td>' + need(x) + ' or more' + (x.required === false ? ', preferred' : ', required') + '</td><td>' + esc(x.carriers) + ' of ' + esc(x.genotyped) + '</td></tr>').join('')
        + '</tbody></table></div></div>';
    if (tests.length) {
        h += '<div class="bb-card"><h3>Do the markers follow the trait here?</h3><p class="bb-help">Effect: change of the trait for each copy of the wanted allele, in the units of the trait. For a disease score where low is resistant, a useful marker has a negative effect. The corrected p-value takes the population structure into account: use it when it is there. One dataset is evidence, not proof: a small or unbalanced panel can miss a good marker.</p>'
            + '<div class="bb-table-wrap"><table class="bb-table pp-mk-table"><thead><tr><th>Marker</th><th>Trait</th><th>Accessions (with the allele)</th><th>Mean with / without</th><th>Effect of a copy</th><th>Variance explained</th><th>p-value</th><th>p corrected</th></tr></thead><tbody>'
            + tests.map(t => '<tr><td>' + esc(t.marker) + '</td><td>' + esc(bareTrait(t.trait)) + '</td><td>' + esc(t.n) + ' (' + esc(t.n_carriers) + ')</td><td>' + fmt(t.mean_carriers) + ' / ' + (fmt(t.mean_others) || '-') + '</td>'
                + (t.note ? '<td colspan="4" class="pp-muted">Not tested: ' + esc(t.note) + '</td>' : '<td>' + fmt(t.effect, 3) + '</td><td>' + pct(t.r2) + '</td><td>' + pval(t.p_value) + '</td><td>' + (pval(t.p_adjusted) || '<span class="pp-muted">not available</span>') + '</td>') + '</tr>').join('')
            + '</tbody></table></div><div class="pp-files">' + fileLink(runId, (res.files || {}).tests, 'Tests (CSV)')
            + (tests.some(t => t.trait_marker_id && !t.note) ? '<button type="button" class="btn btn-default btn-sm" id="pp_mas_tests" data-run="' + esc(runId) + '"><span class="glyphicon glyphicon-tags"></span> Keep these tests in the catalogue</button>' : '') + '</div><div id="pp_mas_tests_msg"></div></div>';
    }
    const shown = acc.slice(0, 500);
    const copies = asList(res.copies);
    return h + '<div class="bb-card"><h3>Accessions</h3><div class="bb-stats">' + stat(acc.length, 'accessions') + stat(acc.filter(a => a.selected).length, 'have every required marker') + (nReq > 1 ? stat(near, 'one required marker short') : '') + stat(acc.filter(a => !a.called).length, 'without calls') + '</div>'
        + '<p class="bb-help">Copies of the wanted allele at each marker. Green: enough copies. Ticked: enough at every required marker.' + (nPref ? ' The preferred markers only change the order.' : '') + (acc.length > shown.length ? ' The first ' + shown.length + ' are shown; the CSV has all.' : '') + '</p>'
        + '<div class="bb-table-wrap" style="max-height:640px;overflow:auto"><table class="bb-table pp-mk-table"><thead><tr><th></th><th>Accession</th><th>Required</th>' + (nPref ? '<th>Preferred</th>' : '') + mk.map(x => '<th>' + name(x) + '<div class="pp-muted">' + need(x) + '+' + (x.required === false ? ', preferred' : '') + '</div></th>').join('') + '</tr></thead><tbody>'
        + shown.map((a, i) => '<tr><td><input type="checkbox" class="pp-mas-cb" value="' + esc(a.name) + '"' + (a.selected ? ' checked' : '') + ' /></td><td><a href="/stock/' + a.stock_id + '/view" target="_blank">' + esc(a.name) + '</a></td><td>' + (a.called ? esc(a.required_ok === undefined ? a.carried : a.required_ok) + ' of ' + nReq + (a.short ? '<div class="pp-muted">short: ' + esc(a.short) + '</div>' : '') : '') + '</td>' + (nPref ? '<td>' + (a.called ? esc(a.preferred_ok) + ' of ' + nPref : '') + '</td>' : '')
            + mk.map((x, j) => { const v = asList(copies[i])[j]; return '<td>' + (v === null || v === undefined ? '<span class="pp-muted">no call</span>' : v >= need(x) ? '<b class="pp-okc">' + v + '</b>' : v) + '</td>'; }).join('') + '</tr>').join('')
        + '</tbody></table></div><div class="pp-files">' + fileLink(runId, (res.files || {}).accessions, 'Accessions (CSV)') + '</div>'
        + '<div class="form-inline pp-form-row"><label>List name <input class="form-control" id="pp_mas_list" size="40" value="' + esc('Marker selection ' + String(runId || '').replace(/^pp_/, '')) + '" /></label> '
        + '<button type="button" class="btn btn-primary" id="pp_mas_save">Save the ticked accessions as a list (<span id="pp_mas_n"></span>)</button></div><div id="pp_mas_msg"></div></div>';
}

/** markers of the field, with the copies and the rule of the table */
function masMarkers() {
    const out = {};
    ($('#pp_k_markers').val() || '').split(/[\s,;]+/).filter(x => x).forEach(x => {
        const name = x.replace(/=(REF|ALT)$/i, '');
        out[name] = Object.assign({ copies: 1, rule: 'required' }, (state.masRules || {})[name], { marker: name, wanted: /=REF$/i.test(x) ? 'REF' : 'ALT' });
    });
    return Object.values(out);
}

// saved sets of markers, copies and rules. A set in use is read again when the
// protocol or the ploidy changes; a change by hand lets it go
function loadMasSets() {
    const protocol = $('#pp_k_protocol').val();
    return get('/ajax/polyploid/marker_sets', { protocol_id: protocol }).then(r => {
        if ($('#pp_k_protocol').val() !== protocol) return;    // changed meanwhile: that change reads them again
        state.masSets = asList(r.sets);
        state.masSetsProtocol = protocol;
        renderMasSets();
    }).catch(e => $('#pp_k_set_msg').html(alertBox('warning', 'Saved sets: ' + esc(e.message))));
}

function renderMasSets() {
    const opt = s => '<option value="' + s.trait_marker_set_id + '">' + esc(s.name + (s.is_default ? ' (default)' : '') + (s.mine ? '' : ' - ' + s.owner)) + '</option>';
    const sets = state.masSets || [];
    const mine = sets.filter(s => s.mine);
    const other = sets.filter(s => !s.mine);
    $('#pp_k_set').html('<option value="">None</option>' + mine.map(opt).join('') + (other.length ? '<optgroup label="Shared">' + other.map(opt).join('') + '</optgroup>' : '')).val(String(state.masSet || ''));
    const s = sets.find(x => x.trait_marker_set_id === state.masSet);
    $('#pp_k_set_del').toggle(!!(s && s.mine));
}

function useMasSet(id) {
    const s = (state.masSets || []).find(x => x.trait_marker_set_id === Number(id));
    state.masSet = s ? s.trait_marker_set_id : null;
    if (s) {
        const list = asList(s.rules);
        const protocol = state.masSetsProtocol;
        state.masRules = {};
        state.masInfo = Object.assign({}, state.masInfo);
        list.forEach(r => {
            state.masRules[r.marker] = { copies: r.copies, rule: r.rule };
            state.masInfo[r.marker] = { id: r.trait_marker_id, gene: r.gene, trait: r.trait, band: r.band, missing: r.missing ? protocol : null };
        });
        $('#pp_k_markers').val(list.map(r => r.marker + (r.wanted === 'REF' ? '=REF' : '')).join(', '));
        $('#pp_k_set_name').val(s.mine ? s.name : '');
        $('#pp_k_set_default').prop('checked', !!s.is_default);
        $('#pp_k_set_public').prop('checked', !!(s.mine && s.is_public));
    }
    renderMasSets();
    renderMasRules();
    renderSummary();
}

/** the default set, when nothing was written yet */
function defaultMasSet() {
    const s = (state.masSets || []).find(x => x.is_default);
    if (s && !$('#pp_k_markers').val().trim()) useMasSet(s.trait_marker_set_id);
}

function saveMasSet() {
    const rules = masMarkers().map(m => Object.assign(m, { trait_marker_id: ((state.masInfo || {})[m.marker] || {}).id }));
    const name = $('#pp_k_set_name').val().trim();
    const old = (state.masSets || []).find(s => s.mine && s.name.toLowerCase() === name.toLowerCase());
    if (old && old.trait_marker_set_id !== state.masSetLoaded && !window.confirm('Replace your set "' + old.name + '"?')) return;
    post('/ajax/polyploid/save_marker_set', { name: name, rules: JSON.stringify(rules), protocol_id: $('#pp_k_protocol').val(), is_default: $('#pp_k_set_default').is(':checked') ? 1 : 0, is_public: $('#pp_k_set_public').is(':checked') ? 1 : 0 }).then(r => {
        state.masSet = state.masSetLoaded = r.trait_marker_set_id;
        return loadMasSets();
    }).then(() => $('#pp_k_set_msg').html(alertBox('success', 'Set <b>' + esc(name) + '</b> saved.' + ($('#pp_k_set_default').is(':checked') ? ' It will be there the next time you choose this workflow.' : ''))))
        .catch(e => $('#pp_k_set_msg').html(alertBox('danger', esc(e.message))));
}

function renderMasRules() {
    const ploidy = Number($('#pp_k_ploidy').val());
    const list = masMarkers();
    // a lower ploidy cannot ask for more copies than it has
    list.filter(m => m.copies > ploidy).forEach(m => { state.masRules[m.marker].copies = m.copies = ploidy; });
    const sel = (cls, opts, v) => '<select class="form-control input-sm ' + cls + '">' + opts.map(o => '<option value="' + o[0] + '"' + (String(o[0]) === String(v) ? ' selected' : '') + '>' + o[1] + '</option>').join('') + '</select>';
    const copies = Array.from({ length: ploidy }, (x, i) => [i + 1, (i + 1) + (i + 1 < ploidy ? ' or more' : '')]);
    $('#pp_k_set_save').toggle(!!list.length);
    $('#pp_k_rules').html(!list.length ? '' : '<div class="bb-table-wrap"><table class="bb-table pp-mk-table"><thead><tr><th>Marker</th><th>Gene and trait</th><th>Wanted allele</th><th>Copies</th><th>Rule</th><th></th></tr></thead><tbody>'
        + list.map(m => {
            const i = (state.masInfo || {})[m.marker] || {};
            const missing = i.missing && i.missing === $('#pp_k_protocol').val();
            return '<tr data-marker="' + esc(m.marker) + '"><td><b>' + esc(m.marker) + '</b>' + (missing ? '<div class="pp-warn">not usable in the chosen protocol</div>' : '') + '</td><td>' + (i.gene ? '<i>' + esc(i.gene) + '</i> ' : '') + esc(i.trait) + '</td><td>' + sel('pp-k-wanted', [['ALT', 'ALT'], ['REF', 'REF']], m.wanted)
                + '</td><td>' + sel('pp-k-copies', copies, m.copies) + (m.copies > 1 && i.band ? '<div class="pp-warn">a band does not count copies: use 1</div>' : '') + '</td><td>' + sel('pp-k-rule', [['required', 'Required'], ['preferred', 'Preferred']], m.rule)
                + '</td><td><a href="#" class="pp-k-del">Remove</a></td></tr>';
        }).join('') + '</tbody></table></div>' + (list.some(m => m.rule === 'required') ? '' : '<div class="pp-warn">Make at least one marker required.</div>'));
}

/** a change in a row of the table: the allele goes to the field, copies and rule to the state */
function changeMasRule(el) {
    const tr = $(el).closest('tr');
    const name = String(tr.attr('data-marker'));
    const list = masMarkers().filter(m => !($(el).hasClass('pp-k-del') && m.marker === name));
    const m = list.find(x => x.marker === name);
    if (m) {
        m.wanted = tr.find('.pp-k-wanted').val();
        state.masRules = Object.assign({}, state.masRules, { [name]: { copies: Number(tr.find('.pp-k-copies').val()), rule: tr.find('.pp-k-rule').val() } });
    } else if (state.masRules) delete state.masRules[name];
    $('#pp_k_markers').val(list.map(x => x.marker + (x.wanted === 'REF' ? '=REF' : '')).join(', '));
    state.masSet = null;
    renderMasSets();
    renderMasRules();
    renderSummary();
}

function countMas() {
    const n = $('.pp-mas-cb:checked').length;
    $('#pp_mas_n').text(n);
    $('#pp_mas_save').prop('disabled', !n);
}

function saveMas() {
    const name = $('#pp_mas_list').val().trim();
    if (!name) { $('#pp_mas_msg').html(alertBox('danger', 'Give the list a name.')); return; }
    $('#pp_mas_save').prop('disabled', true);
    newAccessionList(name, 'Marker-assisted selection, Tools for polyploids', $('.pp-mas-cb:checked').map(function() { return this.value; }).get())
        .then(() => $('#pp_mas_msg').html(alertBox('success', 'List <b>' + esc(name) + '</b> saved.')))
        .catch(e => { $('#pp_mas_msg').html(alertBox('danger', esc(e.message))); countMas(); });
}

/** table of the catalogue; with target, the markers that the protocol has can be ticked */
export function traitMarkersHtml(list, opt) {
    const o = opt || {};
    const q = String(o.q || '').toLowerCase();
    const shown = list.filter(m => !q || [m.name, m.gene, m.trait, m.species].join(' ').toLowerCase().includes(q));
    if (!shown.length) return '<p class="pp-muted">' + (list.length ? 'No marker matches.' : 'The catalogue is empty.' + (o.canAdd ? ' Add the markers that you use, or want to test.' : '')) + '</p>';
    return '<div class="bb-table-wrap"><table class="bb-table pp-mk-table"><thead><tr>' + (o.target ? '<th></th>' : '') + '<th>Marker</th><th>Gene and trait</th><th>Allele to select</th><th>Position</th><th>Evidence</th>' + (o.protocol ? '<th>In the protocol</th>' : '') + '<th></th></tr></thead><tbody>'
        + shown.map(m => {
            const t = asList(m.tests);
            const p = m.in_protocol;
            return '<tr>' + (o.target ? '<td><input type="checkbox" class="pp-cat-cb" value="' + m.trait_marker_id + '"' + (p ? '' : ' disabled title="not usable in the chosen protocol"') + ' /></td>' : '')
                + '<td><b>' + esc(m.name) + '</b><div class="pp-muted">' + esc([m.assay, m.species, m.ploidy ? 'ploidy ' + m.ploidy : ''].filter(x => x).join(', ')) + '</div>' + (m.primers || m.sequence ? '<details><summary>' + (m.primers && m.sequence ? 'Primers and sequence' : m.primers ? 'Primers' : 'Sequence') + '</summary>'
                    + [m.primers, m.sequence].filter(x => x).map(x => '<div class="pp-seq">' + esc(x) + '</div>').join('') + '</details>' : '') + '</td>'
                + '<td>' + (m.gene ? '<i>' + esc(m.gene) + '</i><br>' : '') + esc(m.trait) + '</td><td>' + esc(m.favorable_allele) + '</td>'
                + '<td>' + (m.chrom ? esc(m.chrom) + (m.position ? ':' + esc(m.position) : '') + '<div class="pp-muted">' + esc(m.reference_genome) + '</div>' : '') + '</td>'
                + '<td>' + tmPill(m.status) + ' ' + (m.doi ? '<a href="https://doi.org/' + esc(encodeURI(m.doi)) + '" target="_blank" rel="noopener">' + esc(m.citation || m.doi) + '</a>' : esc(m.citation)) + (m.germplasm ? '<div class="pp-muted">Tested in: ' + esc(m.germplasm) + '</div>' : '') + (m.notes ? '<div class="pp-muted">' + esc(m.notes) + '</div>' : '')
                + (t.length ? '<details><summary>' + t.length + ' test(s) in this database</summary>' + t.map(x => '<div class="pp-muted">' + esc(x.date + ' ' + bareTrait(x.trait) + ', ' + (x.source || '') + ': n ' + x.n + ', effect ' + fmt(x.effect, 3) + ', p ' + pval(x.p_value) + (x.p_adjusted === null ? '' : ', corrected ' + pval(x.p_adjusted))) + '</div>').join('') + '</details>' : '') + '</td>'
                + (o.protocol ? '<td>' + (p ? esc(p.marker_name) + ' = ' + esc(p.wanted) : '<span class="' + (m.problem ? 'pp-warn' : 'pp-muted') + '">' + esc(m.problem || 'no') + '</span>') + (o.canAdd ? '<br><a href="#" class="pp-cat-link" data-id="' + m.trait_marker_id + '">' + (p && p.linked ? 'change' : 'link by hand') + '</a>' : '') + '</td>' : '')
                + '<td>' + (m.can_edit ? '<a href="#" class="pp-cat-edit" data-id="' + m.trait_marker_id + '">Edit</a><br><a href="#" class="pp-cat-del" data-id="' + m.trait_marker_id + '">Delete</a>' : '') + '</td></tr>';
        }).join('') + '</tbody></table></div>';
}

function catMsg(e) { $('#pp_cat_msg').html(e ? alertBox('danger', esc(e.message || e)) : ''); }

function renderTraitMarkers() {
    const c = state.cat || {};
    $('#pp_cat_list').html(traitMarkersHtml(c.markers || [], { q: $('#pp_cat_q').val(), target: c.target, protocol: $('#pp_cat_protocol').val(), canAdd: c.canAdd }));
    $('.pp-cat-cb:not(:disabled)').each(function() { this.checked = !!(c.ticked || {})[this.value]; });
}

function loadTraitMarkers() {
    catMsg();
    const wanted = $('#pp_cat_protocol').val();
    return get('/ajax/polyploid/trait_markers', { protocol_id: wanted }).then(r => {
        if ($('#pp_cat_protocol').val() !== wanted) return;    // another protocol was chosen meanwhile
        Object.assign(state.cat, { markers: asList(r.markers), canAdd: r.can_add });
        $('#pp_cat_add, #pp_cat_upload').toggle(!!r.can_add);
        renderTraitMarkers();
    }).catch(e => { $('#pp_cat_list').html(''); catMsg(e); });
}

/** opens the catalogue; from a field, the ticked markers are written in it */
function openTraitMarkers(btn) {
    const target = btn.data('target') || null;
    state.cat = { target: target, plain: !!btn.data('plain'), markers: [], ticked: {} };
    if (target) $('#pp_cat_protocol').val($(btn.data('protocol')).val() || '');
    $('#pp_cat_form, #pp_cat_list').html('');
    $('#pp_cat_use').toggle(!!target);
    $('#pp_cat_modal').modal('show');
    loadTraitMarkers().then(() => { if (target && !$('#pp_cat_protocol').val()) catMsg('Choose the genotyping protocol to see which markers it has.'); });
}

function useTraitMarkers() {
    const c = state.cat;
    const box = $(c.target);
    const bare = x => x.replace(/=(REF|ALT)$/i, '');
    const chosen = c.markers.filter(m => c.ticked[m.trait_marker_id] && m.in_protocol).map(m => m.in_protocol)
        .map(p => p.marker_name + (!c.plain && p.wanted === 'REF' ? '=REF' : ''));
    if (!chosen.length) { catMsg('Tick at least one marker.'); return; }
    // a marker that is already there takes the allele of the catalogue
    const kept = box.val().split(/[\s,;]+/).filter(x => x && !chosen.some(y => bare(y) === bare(x)));
    box.val(kept.concat(chosen).join(', '));
    c.markers.filter(m => m.in_protocol).forEach(m => {
        state.masInfo = Object.assign({}, state.masInfo, { [m.in_protocol.marker_name]: { id: m.trait_marker_id, gene: m.gene, trait: m.trait, band: !!m.favorable_allele && !/^[ACGT]$/.test(m.favorable_allele) } });
    });
    // the markers were read in this protocol
    const btn = $('.pp-cat-open[data-target="' + c.target + '"]');
    $(btn.data('protocol')).val($('#pp_cat_protocol').val()).trigger('change');
    box.trigger('change');
    $('#pp_cat_modal').modal('hide');
}

function traitMarkerForm(m) {
    const v = m || {};
    $('#pp_cat_form').html('<div class="bb-card"><h3>' + (m ? 'Change ' + esc(m.name) : 'Add a marker') + '</h3><div class="row">'
        + TM_FIELDS.filter(f => !f[3]).map(f => '<div class="col-sm-4"><label class="pp-label">' + esc(f[1]) + '</label><input class="form-control pp-cat-f" data-f="' + f[0] + '" placeholder="' + esc(f[2]) + '" value="' + esc(v[f[0]]) + '" /></div>').join('')
        + '<div class="col-sm-4"><label class="pp-label">Status</label><select class="form-control pp-cat-f" data-f="status">' + Object.keys(TM_STATUS).map(k => '<option value="' + k + '"' + (k === (v.status || 'candidate') ? ' selected' : '') + '>' + esc(TM_STATUS[k][0]) + '</option>').join('') + '</select></div>'
        + '</div><div class="row">' + TM_FIELDS.filter(f => f[3]).map(f => '<div class="col-sm-6"><label class="pp-label">' + esc(f[1]) + '</label><textarea class="form-control pp-cat-f pp-seq" rows="3" data-f="' + f[0] + '" placeholder="' + esc(f[2]) + '">' + esc(v[f[0]]) + '</textarea></div>').join('')
        + '</div><div class="pp-files"><button type="button" class="btn btn-primary" id="pp_cat_save" data-id="' + esc(v.trait_marker_id) + '">Save</button> <button type="button" class="btn btn-default" id="pp_cat_cancel">Cancel</button></div></div>');
    $('#pp_cat_modal').scrollTop(0);
}

function uploadForm() {
    $('#pp_cat_form').html('<div class="bb-card"><h3>Load markers from a template</h3><p class="bb-help">1. Download the template and fill in one marker per row: name, species and trait are needed; the second sheet explains each column. 2. Choose the file and check it. Nothing is stored until you load it.</p>'
        + '<div class="form-inline pp-form-row"><a class="btn btn-default" href="/ajax/polyploid/trait_marker_template"><span class="glyphicon glyphicon-download-alt"></span> Download the template (Excel)</a> '
        + '<input type="file" class="form-control" id="pp_cat_file" accept=".xlsx,.xls,.csv,.txt,.tsv" /> <button type="button" class="btn btn-primary" id="pp_cat_check">Check the file</button> <button type="button" class="btn btn-default" id="pp_cat_cancel">Cancel</button></div><div id="pp_cat_report"></div></div>');
}

/** what a filled in template would add, or what is wrong in it */
export function uploadReportHtml(r) {
    const errors = asList(r.errors);
    const fresh = asList(r.new);
    const known = asList(r.existing);
    let h = '';
    if (errors.length) h += alertBox('danger', '<b>Correct the file and check it again. Nothing was stored.</b><ul>' + errors.slice(0, 50).map(e => '<li>' + esc(e) + '</li>').join('') + '</ul>' + (errors.length > 50 ? (errors.length - 50) + ' more...' : ''));
    if (known.length) h += alertBox('info', known.length + ' already in the catalogue, left as they are: ' + esc(known.slice(0, 20).join(', ')) + (known.length > 20 ? '...' : ''));
    if (!errors.length && !fresh.length) h += alertBox('warning', 'There is no new marker in the file.');
    if (!errors.length && fresh.length) {
        h += '<div class="bb-table-wrap" style="max-height:300px;overflow:auto"><table class="bb-table pp-mk-table"><thead><tr><th>Marker</th><th>Gene</th><th>Trait</th><th>Allele to select</th><th>Position</th><th>Status</th></tr></thead><tbody>'
            + fresh.map(m => '<tr><td>' + esc(m.name) + '</td><td>' + esc(m.gene) + '</td><td>' + esc(m.trait) + '</td><td>' + (m.favorable_allele ? esc(m.favorable_allele) : '<span class="pp-warn">not given</span>') + '</td><td>' + esc(m.chrom) + (m.position ? ':' + esc(m.position) + ' (' + esc(m.reference_genome) + ')' : '') + '</td><td>' + tmPill(m.status) + '</td></tr>').join('')
            + '</tbody></table></div><div class="pp-files"><button type="button" class="btn btn-primary" id="pp_cat_load">Load ' + fresh.length + ' marker(s)</button></div>';
    }
    return h;
}

function sendTemplate(confirm) {
    const file = ($('#pp_cat_file')[0].files || [])[0];
    if (!file) { $('#pp_cat_report').html(alertBox('danger', 'Choose the file.')); return; }
    const fd = new FormData();
    fd.append('file', file);
    if (confirm) fd.append('confirm', 1);
    $('#pp_cat_check, #pp_cat_load').prop('disabled', true);
    post('/ajax/polyploid/upload_trait_markers', fd, true).then(r => {
        if (!r.saved) { $('#pp_cat_report').html(uploadReportHtml(r)); return null; }
        $('#pp_cat_form').html('');
        return loadTraitMarkers().then(() => $('#pp_cat_msg').html(alertBox('success', r.saved + ' marker(s) added to the catalogue.')));
    }).catch(e => $('#pp_cat_report').html(alertBox('danger', esc(e.message)))).then(() => $('#pp_cat_check').prop('disabled', false));
}

function linkForm(m) {
    const p = m.in_protocol || {};
    $('#pp_cat_form').html('<div class="bb-card"><h3>' + esc(m.name) + ' in ' + esc($('#pp_cat_protocol option:selected').text()) + '</h3><p class="bb-help">The name of the marker in this protocol and the allele to select there. Check the strand: a C/T marker can be written G/A in another protocol. Leave the name empty to remove the link.</p>'
        + '<div class="form-inline pp-form-row"><label>Name in the protocol <input class="form-control" id="pp_cat_ln" value="' + esc(p.marker_name || '') + '" /></label> <label>Wanted allele <select class="form-control" id="pp_cat_lw"><option value="">Choose</option><option' + (p.wanted === 'REF' ? ' selected' : '') + '>REF</option><option' + (p.wanted === 'ALT' ? ' selected' : '') + '>ALT</option></select></label> '
        + '<button type="button" class="btn btn-primary" id="pp_cat_lsave" data-id="' + m.trait_marker_id + '">Save</button> <button type="button" class="btn btn-default" id="pp_cat_cancel">Cancel</button></div></div>');
    $('#pp_cat_modal').scrollTop(0);
}

function catEvents() {
    const find = el => (state.cat.markers || []).find(m => m.trait_marker_id === Number($(el).data('id')));
    const done = p => p.then(() => { $('#pp_cat_form').html(''); return loadTraitMarkers(); }).catch(catMsg);
    $(document).on('click', '.pp-cat-open', function() { openTraitMarkers($(this)); });
    $(document).on('input', '#pp_cat_q', renderTraitMarkers);
    $(document).on('change', '#pp_cat_protocol', () => { $('#pp_cat_form').html(''); loadTraitMarkers(); });
    $(document).on('change', '.pp-cat-cb', function() { state.cat.ticked[this.value] = this.checked; });
    $(document).on('click', '#pp_cat_add', () => traitMarkerForm());
    $(document).on('click', '#pp_cat_upload', () => { catMsg(); uploadForm(); });
    $(document).on('change', '#pp_cat_file', () => $('#pp_cat_report').html(''));    // another file: check it first
    $(document).on('click', '#pp_cat_check', () => sendTemplate(false));
    $(document).on('click', '#pp_cat_load', () => sendTemplate(true));
    $(document).on('click', '#pp_cat_cancel', () => { $('#pp_cat_form').html(''); catMsg(); });
    $(document).on('click', '#pp_cat_use', useTraitMarkers);
    $(document).on('click', '.pp-cat-edit', function(e) { e.preventDefault(); traitMarkerForm(find(this)); });
    $(document).on('click', '.pp-cat-link', function(e) { e.preventDefault(); linkForm(find(this)); });
    $(document).on('click', '.pp-cat-del', function(e) {
        e.preventDefault();
        const m = find(this);
        if (window.confirm('Delete ' + m.name + ' from the catalogue, with its tests and links?')) done(post('/ajax/polyploid/delete_trait_marker', { trait_marker_id: m.trait_marker_id }));
    });
    $(document).on('click', '#pp_cat_save', function() {
        const d = { trait_marker_id: $(this).data('id') };
        $('.pp-cat-f').each(function() { d[$(this).data('f')] = $(this).val(); });
        done(post('/ajax/polyploid/save_trait_marker', d));
    });
    $(document).on('click', '#pp_cat_lsave', function() {
        done(post('/ajax/polyploid/link_trait_marker', { trait_marker_id: $(this).data('id'), protocol_id: $('#pp_cat_protocol').val(), marker_name: $('#pp_cat_ln').val(), wanted: $('#pp_cat_lw').val() }));
    });
    $(document).on('change', '#pp_k_list', renderSummary);
    $(document).on('change', '#pp_k_markers', () => { state.masSet = null; renderMasSets(); renderMasRules(); renderSummary(); });
    $(document).on('change', '#pp_k_ploidy', () => { if (state.masSet) useMasSet(state.masSet); else { renderMasRules(); renderSummary(); } });
    $(document).on('change', '#pp_k_protocol', () => {
        renderMasRules();
        renderSummary();
        loadMasSets().then(() => { if (state.masSet) useMasSet(state.masSet); });
    });
    $(document).on('change', '#pp_k_set', function() { $('#pp_k_set_msg').html(''); state.masSetLoaded = Number(this.value) || null; useMasSet(this.value); });
    $(document).on('click', '#pp_k_set_store', saveMasSet);
    $(document).on('click', '#pp_k_set_del', e => {
        e.preventDefault();
        const s = (state.masSets || []).find(x => x.trait_marker_set_id === state.masSet);
        if (!s || !window.confirm('Delete the set "' + s.name + '"? The markers stay in the catalogue.')) return;
        post('/ajax/polyploid/delete_marker_set', { trait_marker_set_id: s.trait_marker_set_id }).then(() => { state.masSet = state.masSetLoaded = null; return loadMasSets(); })
            .catch(x => $('#pp_k_set_msg').html(alertBox('danger', esc(x.message))));
    });
    $(document).on('change', '.pp-k-wanted, .pp-k-copies, .pp-k-rule', function() { changeMasRule(this); });
    $(document).on('click', '.pp-k-del', function(e) { e.preventDefault(); changeMasRule(this); });
    $(document).on('change', '.pp-mas-cb', countMas);
    $(document).on('click', '#pp_mas_save', saveMas);
    $(document).on('click', '#pp_mas_tests', function() {
        const btn = $(this).prop('disabled', true);
        post('/ajax/polyploid/save_marker_tests', { run_id: btn.data('run') })
            .then(r => $('#pp_mas_tests_msg').html(alertBox('success', r.saved ? r.saved + ' test(s) kept in the catalogue. Set the status of a marker there when you are convinced.' : 'These tests were already in the catalogue.')))
            .catch(e => { $('#pp_mas_tests_msg').html(alertBox('danger', esc(e.message))); btn.prop('disabled', false); });
    });
}

/** the ticked dihaploids as a list, then the planner of 2x crosses with it */
function saveSelected() {
    const names = $('.pp-dh-cb:checked').map(function() { return this.value; }).get();
    const name = $('#pp_dh_list').val().trim();
    if (!name) { $('#pp_dh_msg').html(alertBox('danger', 'Give the list a name.')); return; }
    const btn = $('#pp_dh_save').prop('disabled', true);
    const protocol = state.protocolId;
    $('#pp_dh_msg').html('<span class="bb-spin"></span> Saving the list...');
    newAccessionList(name, 'Dihaploids selected with the Tools for polyploids', names).then(id => {
        $('#pp_x_ploidy').val('2');
        $('#pp_x_list').val(String(id));
        if (protocol) $('#pp_x_protocol').val(String(protocol));
        if (window.history && window.history.replaceState) window.history.replaceState(null, '', '/tools/polyploid');
        setWorkflow('crossplan');
        goTo(2);
    }).catch(e => { $('#pp_dh_msg').html(alertBox('danger', esc(e.message))); btn.prop('disabled', false); });
}

/** linkage map: built in the run, or stored in Breedbase */
/** genotypes of a new map: dosage calls, read counts (called in the run) or a VCF to load */
function genoFrom() { return state.wf === 'linkage_qtl' ? $('#pp_geno_from .bb-seg.on').data('v') || 'calls' : 'calls'; }

/** reference maps stored in Breedbase: pick the one that orders the markers */
export function refPickHtml(maps, chosen, match) {
    const hits = {};
    asList(match).forEach(x => { hits[x.map_id] = x; });
    const placed = m => (hits[m.map_id] ? hits[m.map_id].placed : 0);
    const refs = maps.filter(m => m.kind === 'reference').sort((a, b) => placed(b) - placed(a) || String(a.species).localeCompare(String(b.species)) || a.name.localeCompare(b.name));
    if (!refs.length) return alertBox('info', 'No reference map is available on this site.');
    return '<div class="bb-options">' + refs.map(m => {
        const on = String(chosen) === String(m.map_id);
        return '<label class="bb-option' + (on ? ' on' : '') + '"><input type="radio" name="pp_ref_map" value="' + m.map_id + '"' + (on ? ' checked' : '') + ' />'
            + '<span class="bb-option-title">' + esc(m.name) + '</span>'
            + (hits[m.map_id] ? '<span class="bb-pill ' + (placed(m) >= 20 ? 'bb-pill-ok' : 'bb-pill-bad') + '">' + (placed(m) >= 20 ? placed(m) + ' of ' + hits[m.map_id].markers + ' of your markers' : 'Does not fit: ' + placed(m) + ' of your ' + hits[m.map_id].markers + ' markers') + '</span>' : '')
            + '<span class="bb-option-text"><i>' + esc(m.species || '') + '</i>' + esc(ploidyText(m)) + ' &middot; '
            + esc(m.n_markers) + ' markers, ' + esc(m.n_groups) + ' groups &middot; <a href="/cview/map.pl?map_id=' + m.map_id + '" target="_blank">view</a>'
            + (m.citation ? '<br>' + esc(m.citation) : '')
            + (m.warning ? '<br><span class="text-warning"><span class="glyphicon glyphicon-warning-sign"></span> ' + esc(m.warning) + '</span>' : '') + '</span></label>';
    }).join('') + '</div>';
}

function renderRefPick() { $('#pp_ref_pick').html(refPickHtml(state.maps || [], $('#pp_m_refmap').val(), state.mapMatch)); }

/** how many markers of the chosen protocol are on each reference map */
function loadMapMatch() {
    const id = state.wf === 'linkage_qtl' ? $('#pp_protocol').val() : '';
    if (id && id === state.matchFor) return;
    state.matchFor = id;
    state.mapMatch = null;
    renderRefPick();
    if (!id) return;
    get('/ajax/polyploid/map_match', { protocol_id: id }).then(r => { if (state.matchFor === id) { state.mapMatch = asList(r.maps); renderRefPick(); } }).catch(() => { state.matchFor = null; });
}

function mapSource() { return $('#pp_map_source .bb-seg.on').data('v') || 'new'; }

/** a reference map is the default; a site without one starts from a new map */
function defaultMapSource() {
    if (state.mapSourceTouched || !state.maps) return;
    const hasRef = state.maps.some(m => m.kind === 'reference');
    $('#pp_map_source .bb-seg').removeClass('on').filter('[data-v=' + (hasRef ? 'reference' : 'new') + ']').addClass('on');
    $('input[name=pp_grouping][value=' + (hasRef ? 'reference' : 'chromosome') + ']').prop('checked', true);
    refreshOptionCards(); renderSummary();
}

function loadStoredMaps() {
    return get('/ajax/polyploid/maps').then(r => {
        state.maps = asList(r.maps);
        state.canSaveMaps = !!r.can_save;
        fillRefMapSelect();
        renderRefPick();
        // QTL starts from a MAPpoly result; reference maps only order markers
        const qtlMaps = state.maps.filter(m => m.kind !== 'reference');
        if (state.storedMap && !qtlMaps.find(m => m.map_id === state.storedMap)) state.storedMap = null;
        if (!qtlMaps.length) {
            $('#pp_stored_maps').html(alertBox('info', 'No MAPpoly map is stored yet. Build one ("Build a new map"), then use <b>Save map</b> on its results.'
                + (state.maps.length ? ' Reference maps (' + state.maps.length + ') hold no genotype probabilities: they order the markers of a new map.' : '')));
            return;
        }
        $('#pp_stored_maps').html('<div class="bb-table-wrap"><table class="bb-table"><thead><tr><th></th><th>Map</th><th>Parents (P1 &times; P2)</th><th>Family</th><th>Ploidy</th><th>Groups / markers</th><th>Progeny</th><th>Protocol</th><th>Saved</th><th></th></tr></thead><tbody>'
            + qtlMaps.map(m => '<tr><td><input type="radio" name="pp_stored_map" value="' + m.map_id + '"' + (state.storedMap === m.map_id ? ' checked' : '') + ' /></td>'
                + '<td><b>' + esc(m.name) + '</b>' + (m.description ? '<div class="pp-muted">' + esc(m.description) + '</div>' : '') + '</td>'
                + '<td>' + esc((m.parent1 || '?') + ' \u00d7 ' + (m.parent2 || '?')) + '</td><td>' + esc(m.population || '') + '</td><td>' + esc(m.ploidy) + '</td>'
                + '<td>' + m.n_groups + ' / ' + m.n_markers + '</td><td>' + m.n_progeny + '</td><td>' + esc(m.protocol || '') + '</td><td>' + esc(m.date || '') + '</td>'
                + '<td><a class="btn btn-default btn-xs" href="/cview/map.pl?map_id=' + m.map_id + '" target="_blank">Viewer</a>'
                + (m.can_delete ? ' <button class="btn btn-default btn-xs pp-del-map" data-id="' + m.map_id + '" title="Delete the stored map"><span class="glyphicon glyphicon-trash"></span></button>' : '') + '</td></tr>').join('')
            + '</tbody></table></div>');
    }).catch(e => $('#pp_stored_maps, #pp_ref_pick').html(alertBox('danger', esc(e.message))));
}

/** TubAR: the plots of a list or a dataset, and their photos in Breedbase */
function tubarSource() { return $('#pp_t_source .bb-seg.on').data('v') || 'list'; }

function tubarSelection() {
    const src = tubarSource();
    const id = $(src === 'list' ? '#pp_t_list' : '#pp_t_dataset').val();
    if (!id) return null;
    const sel = src === 'list' ? { list_id: id } : { dataset_id: id };
    sel.tag = $('#pp_t_tag').val().trim();
    sel.exclude = Object.keys(state.tubarExcluded || {}).join(',');
    return sel;
}

function loadTubarSources() {
    if (state.tubarLoaded) return;
    state.tubarLoaded = true;
    get('/list/available').then(lists => {
        const ok = asList(lists).filter(l => ['plots', 'plants', 'subplots'].includes(l[5]));
        $('#pp_t_list').html('<option value="">' + (ok.length ? 'choose a list' : 'no plot list yet') + '</option>'
            + ok.map(l => '<option value="' + l[0] + '">' + esc(l[1]) + ' (' + l[3] + ' ' + esc(l[5]) + ')</option>').join(''));
    }).catch(() => $('#pp_t_list').html('<option value="">lists could not be loaded</option>'));
    get('/ajax/dataset/by_user').then(r => {
        const ds = asList(r);
        $('#pp_t_dataset').html('<option value="">choose a dataset</option>' + ds.map(d => '<option value="' + d[0] + '">' + esc(d[1]) + '</option>').join(''));
    }).catch(() => $('#pp_t_dataset').html('<option value="">datasets could not be loaded</option>'));
}

let tubarTimer = null;
/** looks up the photos again (new list, dataset or tag): the selection restarts */
function previewTubar() {
    state.tubarExcluded = {};
    loadTubarPhotos();
}

function loadTubarPhotos() {
    clearTimeout(tubarTimer);
    state.tubar = null;
    const sel = tubarSelection();
    if (!sel) { $('#pp_t_preview').html(''); renderSummary(); return; }
    sel.exclude = '';    // every photo, to draw the selection
    $('#pp_t_preview').html('<span class="bb-spin"></span> Looking for the photos of these plots...');
    tubarTimer = setTimeout(() => get('/ajax/polyploid/tubar_images', sel).then(r => {
        state.tubar = r;
        state.tubarPhotos = asList(r.photos);
        renderTubarPhotos();
    }).catch(e => $('#pp_t_preview').html(alertBox('danger', esc(e.message)))), 300);
}

function tubarCounts() {
    const ph = state.tubarPhotos || [];
    const ex = state.tubarExcluded || {};
    const usable = ph.filter(x => x.state !== 'skipped');
    const chosen = usable.filter(x => !ex[x.image_id]);
    const plots = new Set(chosen.map(x => x.unit));
    return { usable: usable.length, chosen: chosen.length, plots: plots.size, skipped: ph.length - usable.length };
}

function renderTubarPhotos() {
    const r = state.tubar;
    if (!r) return;
    const ex = state.tubarExcluded || {};
    const k = tubarCounts();
    const tags = Object.keys(r.tags || {});
    let h = '<div class="bb-stats">' + stat(r.n_units, 'plots') + stat(r.n_units_with_images, 'with photos') + stat(k.chosen + ' / ' + k.usable, 'photos chosen')
        + stat(k.plots, 'plots to measure') + '</div>';
    if (k.skipped) h += '<p class="pp-muted">' + k.skipped + ' photo(s) cannot be measured (not JPEG, or the file is missing on the server): shown greyed.</p>';
    if (!k.usable) h += alertBox('warning', 'None of these plots has a JPEG photo' + (r.tag ? ' tagged "' + esc(r.tag) + '"' : '') + '.');
    if (r.truncated) h += alertBox('info', 'The first 3000 of ' + r.truncated + ' photos are shown; the others are used unless you filter by tag.');
    if (tags.length) h += '<p class="pp-muted">Tags on these photos: ' + tags.map(t => '<a href="#" class="pp-t-usetag" data-tag="' + esc(t) + '">' + esc(t) + '</a> (' + r.tags[t] + ')').join(', ') + '</p>';
    if (k.usable) {
        h += '<div class="btn-group btn-group-xs"><button class="btn btn-default pp-t-pick" data-v="all">All photos</button>'
            + '<button class="btn btn-default pp-t-pick" data-v="none">None</button>'
            + '<button class="btn btn-default pp-t-pick" data-v="latest">Latest photo of each plot</button>'
            + '<button class="btn btn-default pp-t-pick" data-v="first">Oldest photo of each plot</button></div>';
        const byUnit = {};
        state.tubarPhotos.forEach(x => { (byUnit[x.unit] = byUnit[x.unit] || []).push(x); });
        h += '<div class="pp-tphotos">' + Object.keys(byUnit).map(u => '<div class="pp-tplot"><b>' + esc(u) + ' <span class="pp-muted">(' + byUnit[u].length + ' photo' + (byUnit[u].length > 1 ? 's' : '') + ')</span></b>'
            + byUnit[u].map(x => {
                const bad = x.state === 'skipped';
                const on = !bad && !ex[x.image_id];
                return '<label class="pp-tph ' + (bad ? 'bad' : on ? 'on' : 'off') + '" title="' + esc((x.filename || '') + (x.tags ? ' [' + x.tags + ']' : '') + (bad ? ' - ' + x.reason : '')) + '">'
                    + '<img loading="lazy" src="' + esc(x.thumb || '') + '" alt="" onerror="this.style.visibility=\'hidden\'" />'
                    + '<input type="checkbox" class="pp-t-photo" value="' + x.image_id + '"' + (on ? ' checked' : '') + (bad ? ' disabled' : '') + ' />'
                    + esc((x.created || '').slice(0, 10)) + ' <a href="/image/view/' + x.image_id + '" target="_blank" title="open the photo">&#8599;</a>'
                    + (bad ? '<div class="pp-muted">' + esc(x.reason) + '</div>' : '') + '</label>';
            }).join('') + '</div>').join('') + '</div>';
    }
    $('#pp_t_preview').html(h);
    $('.pp-t-overwrite-row').toggle(!!(r.overwrite && r.overwrite.allowed));
    if (!(r.overwrite && r.overwrite.allowed)) $('#pp_t_autosave_overwrite').prop('checked', false);
    renderSummary();
}

/** quick selections: all, none, latest / oldest photo of each plot */
function pickTubar(mode) {
    const ex = {};
    const ph = (state.tubarPhotos || []).filter(x => x.state !== 'skipped');
    if (mode === 'none') ph.forEach(x => { ex[x.image_id] = 1; });
    if (mode === 'latest' || mode === 'first') {
        const keep = {};
        ph.forEach(x => {
            const k = keep[x.unit];
            const newer = !k || (x.created || '') > (k.created || '') || ((x.created || '') === (k.created || '') && x.image_id > k.image_id);
            if (!k || (mode === 'latest' ? newer : !newer)) keep[x.unit] = x;
        });
        ph.forEach(x => { if (keep[x.unit] !== x) ex[x.image_id] = 1; });
    }
    state.tubarExcluded = ex;
    renderTubarPhotos();
}

/** optional check of the mapping population: pedigree and dosages */
function populationHtml(runId, res) {
    const pc = res.population;
    if (!pc) return '';
    const ind = rows(pc.individuals);
    const removed = ind.filter(x => x.removed);
    const ped = pc.pedigree || {};
    const types = ped.cross_types || {};
    const excl = asList(ped.excluded);
    let h = '<div class="bb-card"><h3>Mapping population check</h3><div class="bb-stats">'
        + stat(pc.n_checked, 'progeny tested') + stat(pc.n_removed, 'removed by dosages') + stat(excl.length, 'left out by pedigree')
        + stat(fmt(100 * pc.max_incompatible, 1) + '%', 'limit') + '</div>';
    if (Object.keys(types).length) h += '<p>Cross type recorded: ' + Object.keys(types).map(t => esc(t) + ' (' + types[t] + ')').join(', ') + '.</p>';
    if (pc.most_incompatible) h += alertBox('warning', 'Most progeny do not fit these parents: check the parents (wrong or swapped samples, another cross). Nobody was removed.');
    if (excl.length) {
        h += '<h4>Left out by pedigree</h4><div class="bb-table-wrap"><table class="bb-table"><thead><tr><th>Progeny</th><th>Reason</th></tr></thead><tbody>'
            + excl.map(x => '<tr><td>' + esc(x.name) + '</td><td>' + esc(x.reason) + '</td></tr>').join('') + '</tbody></table></div>';
    }
    const show = removed.length ? removed : [];
    if (show.length) {
        h += '<h4>Removed by their dosages</h4><div class="bb-table-wrap"><table class="bb-table"><thead><tr><th>Progeny</th><th>Informative markers</th><th>Incompatible</th><th>vs P1 &times; P1</th><th>vs P2 &times; P2</th><th>Likely</th></tr></thead><tbody>'
            + show.map(x => '<tr><td>' + esc(x.individual) + '</td><td>' + esc(x.informative) + '</td><td>' + fmt(100 * x.rate, 1) + '%</td><td>' + fmt(100 * x.rate_self_P1, 1)
                + '%</td><td>' + fmt(100 * x.rate_self_P2, 1) + '%</td><td>' + esc(x.likely) + '</td></tr>').join('') + '</tbody></table></div>';
    } else if (!pc.most_incompatible) {
        h += '<p class="pp-muted">Every tested progeny fits an F1 of P1 &times; P2.</p>';
    }
    return h + '<div class="pp-files">' + fileLink(runId, (res.files || {}).population, 'Every progeny (CSV)') + '</div></div>';
}

/** results of a new map: store it in Breedbase */
function saveMapHtml(runId, r) {
    const meta = r.meta || {};
    const prm = meta.params || {};
    if (prm.stored_map) {
        return '<div class="bb-card"><h3>Stored map used</h3><p>This run mapped QTL on the stored map <b>' + esc(prm.stored_map.name) + '</b> ('
            + esc(prm.stored_map.n_groups) + ' groups, ' + esc(prm.stored_map.n_markers) + ' markers, saved ' + esc(prm.stored_map.date || '') + ').</p></div>';
    }
    if (!((r.results || {}).files || {}).genoprob) return '';
    let h = '<div class="bb-card" id="pp_save_map_card"><h3>Save map in Breedbase</h3>';
    if (meta.saved_map_id) {
        return h + savedMapMsg(meta.saved_map_id, '') + '</div>';
    }
    const par = prm.parents || {};
    const inp = prm.inputs || {};
    const def = (inp.family_name || (par.p1 + ' x ' + par.p2)) + ' MAPpoly ' + (meta.created || '').slice(0, 10);
    return h + '<p class="bb-help">Stores the map as a Breedbase genetic map (map viewer, BrAPI /maps and /markerpositions) with parents ' + esc(par.p1) + ' &times; ' + esc(par.p2)
        + (inp.family_name ? ' and family ' + esc(inp.family_name) : '') + ', and archives the complete MAPpoly result (phases and genotype probabilities): later QTL runs choose it under <b>Use a map stored in Breedbase</b> and skip building the map. Needs a submitter or curator account.</p>'
        + '<div class="form-inline pp-form-row"><label>Name <input class="form-control" id="pp_map_name" size="40" value="' + esc(def) + '" /></label></div>'
        + '<div class="pp-form-row"><label style="width:100%">Description <textarea class="form-control" id="pp_map_desc" rows="2" placeholder="optional: population, year, notes (a description is written from the run otherwise)"></textarea></label></div>'
        + '<button class="btn btn-primary" id="pp_save_map" data-run="' + esc(runId) + '"><span class="glyphicon glyphicon-floppy-disk"></span> Save map</button> <span id="pp_save_map_msg"></span></div>';
}

function savedMapMsg(mapId, name) {
    return alertBox('success', 'Saved' + (name ? ' as <b>' + esc(name) + '</b>' : '') + ' (map ' + esc(mapId) + '). <a href="/cview/map.pl?map_id=' + esc(mapId)
        + '" target="_blank">Open in the map viewer</a>. Start a QTL run from it with <b>Use a map stored in Breedbase</b>.');
}

/** mapping population: a cross / family, or two parents + the dataset */
function popSource() { return $('#pp_pop_source .bb-seg.on').data('v') || 'family'; }

let accTimer = null;
function suggestAccessions(term) {
    clearTimeout(accTimer);
    if (!term || term.length < 2) return;
    accTimer = setTimeout(() => $.getJSON('/ajax/stock/accession_autocomplete', { term: term }).done(list =>
        $('#pp_acc_list').html(asList(list).slice(0, 30).map(x => '<option value="' + esc(x) + '"></option>').join(''))), 250);
}

/** updog reading the read counts of a stored genotyping protocol */
function dosageSource() { return $('#pp_d_source .bb-seg.on').data('v') || 'protocol'; }
function dosageFromProtocol() {
    return $('input[name=pp_dosage_engine]:checked').val() === 'updog' && dosageSource() === 'protocol';
}

// ---------------------------------------------------------------------------
// data step
// ---------------------------------------------------------------------------

function searchFamilies() {
    const q = $('#pp_family_q').val().trim();
    if (q.length < 2) { $('#pp_family_results').html('<span class="pp-muted">Type at least 2 characters.</span>'); return; }
    $('#pp_family_results').html('<span class="bb-spin"></span> Searching...');
    get('/ajax/polyploid/families', { q: q }).then(r => {
        const f = asList(r.families);
        if (!f.length) { $('#pp_family_results').html('<span class="pp-muted">No cross or family name matches.</span>'); return; }
        $('#pp_family_results').html(f.map(x =>
            '<div class="pp-family" data-id="' + x.stock_id + '"><b>' + esc(x.name) + '</b> <span class="pp-muted">' + esc(x.type === 'family_name' ? 'family' : 'cross')
            + ' - ' + esc(x.female || '?') + ' &times; ' + esc(x.male || '?') + ' - ' + x.n_progeny + ' progeny</span></div>').join(''));
    }).catch(e => $('#pp_family_results').html(alertBox('danger', esc(e.message))));
}

/**
 * the family of a dataset: the one with most progeny in it. It is sure when
 * every family has the same two parents (a family name and its crosses, or
 * reciprocal crosses); a family name without recorded parents is ignored.
 */
export function familyOfDataset(fams) {
    const known = fams.filter(x => x.type !== 'family_name' || (x.female && x.male));
    const pairs = new Set(known.map(x => [x.female || '', x.male || ''].sort().join('\n')));
    const f = known[0];
    if (!f) return { family: fams[0] || null, sure: false };
    return { family: f, sure: pairs.size === 1 && !!f.female && !!f.male && f.female !== f.male };
}

/** a family filled from the previous dataset does not stay with the next one */
function clearAutoFamily() {
    if (!state.familyAuto) return;
    state.family = null; state.familyAuto = null; state.familyReq = null; state.popOpen = false;
    $('#pp_p1, #pp_p2').val('');
    $('#pp_family_card').html('');
}

function autoFamily() {
    const pick = familyOfDataset(asList((state.dataset || {}).families));
    if (pick.family) chooseFamily(pick.family.stock_id, { sure: pick.sure, n: pick.family.n_in_list });
}

/** with a reference map, a family known from the dataset is one line */
function renderPopulation() {
    const f = state.family;
    const auto = state.familyAuto;
    const ref = state.wf === 'linkage_qtl' && mapSource() === 'reference';
    const closed = !!(ref && f && f.female && f.male && auto && auto.sure && !state.popOpen && popSource() === 'family');
    $('#pp_pop_full').toggle(!closed);
    $('#pp_pop_line').toggle(closed).html(closed ? '<b>' + esc(f.name) + '</b>: ' + esc(f.female.name) + ' &times; ' + esc(f.male.name) + ', ' + asList(f.progeny).length + ' progeny ('
        + esc(auto.n) + ' in the dataset)' + ($('#pp_popcheck').is(':checked') ? ', population check on' : '')
        + ' <button type="button" class="btn btn-link btn-sm" id="pp_pop_change">Change or check the population</button>' : '');
    $('#pp_pop_note').html(f && auto && !auto.sure && popSource() === 'family' ? alertBox('info', 'The family could not be told for certain from the dataset. <b>' + esc(f.name) + '</b> has the most progeny in it: confirm it or choose another.') : '');
}

/** auto: filled from the dataset ({sure, n}), not chosen by the user */
function chooseFamily(id, auto) {
    state.familyReq = id;
    state.familyAuto = auto || null;
    $('.pp-family').removeClass('on');
    $('.pp-family[data-id=' + id + ']').addClass('on');
    $('#pp_family_card').html('<span class="bb-spin"></span>');
    get('/ajax/polyploid/family', { stock_id: id }).then(r => {
        if (state.familyReq !== id) return;
        const f = r.family;
        state.family = f;
        if (f.ploidy) $('#pp_ploidy').val(String(f.ploidy));
        $('#pp_p1').val(f.female ? f.female.name : '');
        $('#pp_p2').val(f.male ? f.male.name : '');
        $('#pp_family_card').html('<div class="bb-stats">'
            + stat(esc(f.female ? f.female.name : '-'), 'parent 1 (female)')
            + stat(esc(f.male ? f.male.name : '-'), 'parent 2 (male)')
            + stat(asList(f.progeny).length, 'progeny')
            + stat(f.ploidy || '?', 'ploidy recorded') + '</div>'
            + ((!f.female || !f.male) ? alertBox('warning', 'A parent is not recorded in the pedigree: type it below.') : ''));
        renderPopulation();
        renderSummary();
    }).catch(e => $('#pp_family_card').html(alertBox('danger', esc(e.message))));
}

function stat(v, l) { return '<div class="bb-stat"><div class="v">' + v + '</div><div class="l">' + l + '</div></div>'; }

function loadDataset() {
    const id = $('input[name=pp_dataset_checkbox]:checked').val();
    clearAutoFamily();
    renderPopulation();
    if (!id) { state.dataset = null; state.traits = []; renderTraits(); renderSummary(); $('#pp_dataset_info').html(''); return; }
    $('#pp_dataset_info').html('<span class="bb-spin"></span> Reading the dataset...');
    get('/ajax/polyploid/dataset', { dataset_id: id }).then(d => {
        state.dataset = d;
        state.traits = asList(d.traits).map(t => Object.assign({ on: false }, t));
        const pl = d.accession_ploidy || {};
        const plTxt = Object.keys(pl).length ? Object.keys(pl).map(k => pl[k] + ' with ploidy ' + k).join(', ') : 'no ploidy recorded';
        const trials = asList(d.trials);
        const nVal = trials.filter(t => asList(t.validated_traits).length).length;
        $('#pp_dataset_info').html('<div class="bb-stats">' + stat(d.n_accessions, 'accessions') + stat(trials.length, 'trials')
            + stat(state.traits.length, 'traits') + stat(nVal + ' / ' + trials.length, 'trials validated (QC)') + '</div><div class="pp-muted">Accessions: ' + esc(plTxt) + '.</div>'
            + '<details' + (nVal ? ' open' : '') + '><summary>Trials and their validated traits</summary><table class="bb-table"><thead><tr><th>Trial</th><th>Traits validated in Quality Control</th></tr></thead><tbody>'
            + trials.map(t => '<tr><td><a href="/breeders/trial/' + t.id + '" target="_blank">' + esc(t.name) + '</a></td><td>'
                + (asList(t.validated_traits).length ? asList(t.validated_traits).map(x => '<span class="label label-success">' + esc(x) + '</span>').join(' ') : '<span class="pp-muted">none</span>') + '</td></tr>').join('')
            + '</tbody></table></details>');
        if (nVal && !state.validatedTouched) $('#pp_validated').prop('checked', true);
        // families with progeny in the dataset (linkage)
        const fams = asList(d.families);
        $('#pp_family_from_dataset').html(fams.length ? '<label class="pp-label">Families with progeny in the dataset</label>' + fams.slice(0, 12).map(x =>
            '<div class="pp-family" data-id="' + x.stock_id + '"><b>' + esc(x.name) + '</b> <span class="pp-muted">' + esc(x.type === 'family_name' ? 'family' : 'cross')
            + ' - ' + esc(x.female || '?') + ' &times; ' + esc(x.male || '?') + ' - ' + x.n_in_list + ' progeny in the dataset</span></div>').join('')
            + '<label class="pp-label">Or search all families</label>' : '');
        if (state.wf === 'linkage_qtl' && fams.length && !state.family) autoFamily();
        // the dataset's genotyping protocol first
        const dp = asList(d.protocols);
        if (dp.length) $('#pp_protocol').val(String(dp[0].id)).trigger('change');
        const keys = Object.keys(pl);
        if (keys.length && state.wf === 'gwas') {
            const top = keys.sort((a, b) => pl[b] - pl[a])[0];
            $('#pp_ploidy').val(String(top));
        }
        renderTraits();
        renderSummary();
    }).catch(e => $('#pp_dataset_info').html(alertBox('danger', esc(e.message))));
}

function renderTraits() {
    renderDatasetAsk();
    const shown = state.traits.filter(t => state.traitFilter === 'all' || t.source === state.traitFilter);
    $('#pp_traits').html(shown.length ? shown.map(t =>
        '<label class="pp-trait' + (t.on ? ' on' : '') + '"><input type="checkbox" class="pp-trait-cb" value="' + esc(t.name) + '"' + (t.on ? ' checked' : '') + ' />'
        + '<span>' + esc(t.name.replace(/\|.*$/, '')) + ' <span class="pp-src pp-src-' + esc(t.source) + '">' + esc(SRC_LABEL[t.source] || t.source) + '</span></span></label>').join('')
        : '<span class="pp-muted">No trait of this kind in the dataset.</span>');
}

function loadProtocols() {
    return get('/ajax/polyploid/protocols').then(r => {
        state.protocols = asList(r.protocols);
        // a reload keeps what was chosen
        const lists = $('#pp_protocol, #pp_h_protocol, #pp_x_protocol, #pp_s_protocol, #pp_s_protocol4, #pp_k_protocol, #pp_cat_protocol, #pp_d_counts_protocol, #pp_d_pos_protocol');
        const chosen = lists.get().map(x => x.value);
        const opts = state.protocols.map(p =>
            '<option value="' + p.protocol_id + '">' + esc(p.name) + ' (' + p.n_markers + ' markers, ' + p.n_samples + ' samples)</option>').join('');
        $('#pp_protocol').html('<option value="">Choose a protocol</option>' + opts);
        $('#pp_h_protocol').html('<option value="">None</option>' + opts);
        $('#pp_k_protocol').html('<option value="">Choose a protocol</option>' + opts);
        $('#pp_cat_protocol').html('<option value="">Any</option>' + opts);
        $('#pp_s_protocol').html('<option value="">Choose a protocol</option>' + opts);
        $('#pp_s_protocol4').html('<option value="">None: inducer DNA is not tested</option>' + opts);
        $('#pp_x_protocol').html('<option value="">None: crossing records only</option>' + opts);
        $('#pp_d_counts_protocol').html('<option value="">Choose a protocol</option>' + opts);
        $('#pp_d_pos_protocol').html('<option value="">None: chromosome 0 and the row number</option>' + state.protocols.filter(p => p.n_markers > 0).map(p =>
            '<option value="' + p.protocol_id + '">' + esc(p.name) + ' (' + p.n_markers + ' markers' + (p.reference_genome ? ', ' + esc(p.reference_genome) : '') + ')</option>').join(''));
        lists.each((i, x) => { if (chosen[i] && Array.from(x.options).some(o => o.value === chosen[i])) x.value = chosen[i]; });
    }).catch(e => $('#pp_protocol').html('<option value="">' + esc(e.message) + '</option>'));
}

function protocolInfo() {
    const p = state.protocols.find(x => String(x.protocol_id) === $('#pp_protocol').val());
    $('#pp_protocol_info').html(p ? 'Reference genome: <b>' + esc(p.reference_genome || 'not recorded') + '</b> - species: ' + esc(p.species || '?') : '');
    loadMapMatch();
    renderSummary();
}

// ---------------------------------------------------------------------------
// parameters, summary, checks
// ---------------------------------------------------------------------------

function params() {
    const p = {
        workflow: state.wf,
        protocol_id: $('#pp_protocol').val(),
        ploidy: Number($('#pp_ploidy').val()),
        dataset_id: (usedDataset() || {}).dataset_id || null,
        family_id: popSource() === 'family' && state.family ? state.family.stock_id : null,
        stored_map_id: state.wf === 'linkage_qtl' && mapSource() === 'stored' ? state.storedMap : null,
        population_check: { on: $('#pp_popcheck').is(':checked') ? 1 : 0, max_incompatible: num('pp_pop_max', 5) / 100 },
        progeny_source: popSource(),
        parents: { p1: $('#pp_p1').val().trim(), p2: $('#pp_p2').val().trim() },
        traits: usedTraits().map(t => t.name),
        validated: $('#pp_validated').is(':checked') ? 1 : 0,
        pheno_summary: $('#pp_pheno_summary .bb-seg.on').data('v') || 'mean',
        filters: { marker_missing: num('pp_f_marker_missing', 0.2), ind_missing: num('pp_f_ind_missing', 0.2), maf: num('pp_f_maf', 0.05),
                   seg_pval: $('#pp_f_seg').is(':checked') ? 'bonferroni' : 'none' }
    };
    if (state.wf === 'linkage_qtl') {
        p.dosage = { from: genoFrom(), min_prob: num('pp_m_minp', 0.95) };
        const grp = $('input[name=pp_grouping]:checked').val();
        p.map = { grouping: grp, order: grp === 'rf' ? 'mds' : grp === 'reference' ? 'reference' : 'genome',
                  reference_map_id: grp === 'reference' ? $('#pp_m_refmap').val() : null,
                  max_markers: num('pp_m_max', 150), error: num('pp_m_error', 0.05), expected_groups: $('#pp_m_groups').val(),
                  chromosomes: $('#pp_m_chroms').val().split(/[\s,;]+/).filter(x => x) };
        p.qtl = { engine: $('input[name=pp_qtl_engine]:checked').val(), strategy: $('input[name=pp_q_strategy]:checked').val(),
                  threshold: $('#pp_q_threshold .bb-seg.on').data('v'), n_sim: num('pp_q_nsim', 1000),
                  w_size: num('pp_q_w', 15), sig_fwd: num('pp_q_fwd', 0.01), sig_bwd: num('pp_q_bwd', 1e-4),
                  n_rounds: Number($('#pp_q_rounds').val()), optimize: $('#pp_q_optimize').is(':checked') ? 1 : 0,
                  d_sint: num('pp_q_dsint', 1.5), probs: $('#pp_q_probs').val(),
                  polygenes_search: $('#pp_q_polysearch').is(':checked') ? 1 : 0, polygenes: $('#pp_q_polygenes').val(),
                  perm: num('pp_q_perm', 100), alpha: num('pp_q_alpha', 0.05), cofactors: $('#pp_q_cofactors').is(':checked') ? 1 : 0 };
    }
    if (state.wf === 'gwas') {
        p.gwas = { models: $('#pp_g_models input:checked').map(function() { return this.value; }).get(),
                   kinship: $('input[name=pp_g_kinship]:checked').val(), loco: $('#pp_g_loco').is(':checked'),
                   n_pc: num('pp_g_pc', 0), threshold: $('#pp_g_thr').val(), level: num('pp_g_level', 0.05) };
    }
    if (state.wf === 'crossplan') {
        p.ploidy = Number($('#pp_x_ploidy').val());
        p.protocol_id = $('#pp_x_protocol').val() || null;
        p.crossplan = { list_id: $('#pp_x_list').val() || null, min_flowers: num('pp_x_min', 10), n_progeny: num('pp_x_n', 200),
                        germination: num('pp_x_germ', 70) / 100, targets: $('#pp_x_targets').val(), s_markers: p.ploidy === 2 ? $('#pp_x_smarkers').val() : '' };
    }
    if (state.wf === 'dihaploid') {
        p.ploidy = 4;
        p.traits = [];
        p.dataset_id = null;
        p.protocol_id = $('#pp_h_protocol').val() || null;
        p.dihaploid = { list_id: $('#pp_h_list').val() || null, inducers: $('#pp_h_inducers').val(), n_parents: num('pp_h_n', 5),
                        usable: num('pp_h_usable', 100) / 100, per_100: $('#pp_h_rate').val().trim(), targets: $('#pp_h_targets').val() };
    }
    if (state.wf === 'dhselect') {
        p.ploidy = 2;
        p.traits = [];
        p.protocol_id = $('#pp_s_protocol').val() || null;
        p.dhselect = { list_id: $('#pp_s_list').val() || null, inducers: $('#pp_s_inducers').val(), protocol4_id: $('#pp_s_protocol4').val() || null,
                       max_inducer: num('pp_s_max', 5) / 100, sli: $('#pp_s_sli').val(), targets: $('#pp_s_targets').val() };
    }
    if (state.wf === 'mas') {
        p.ploidy = Number($('#pp_k_ploidy').val());
        p.protocol_id = $('#pp_k_protocol').val() || null;
        p.mas = { list_id: $('#pp_k_list').val() || null, markers: masMarkers() };
    }
    return p;
}

function renderSummary() {
    if (!state.wf) return;
    const items = [['Workflow', WF_LABEL[state.wf]]];
    if (state.wf === 'linkage_qtl' || state.wf === 'gwas') {
        const sm = state.wf === 'linkage_qtl' && mapSource() === 'stored' ? (state.maps || []).find(m => m.map_id === state.storedMap) : null;
        if (state.wf === 'linkage_qtl' && mapSource() === 'stored') {
            items.push(['Stored map', sm ? sm.name : '-']);
            if (sm) items.push(['Parents', (sm.parent1 || '?') + ' \u00d7 ' + (sm.parent2 || '?')], ['Genotyping protocol', sm.protocol || '-'], ['Ploidy', sm.ploidy]);
            items.push(['Dataset', usedDataset() ? usedDataset().name + ($('#pp_validated').is(':checked') ? ' (validated trials)' : '') : '-']);
            const trs = usedTraits().map(t => t.name.replace(/\|.*$/, ''));
            items.push(['Traits', trs.length ? trs.join(', ') : '-']);
            $('#pp_summary').html('<dl>' + items.map(i => '<dt>' + esc(i[0]) + '</dt><dd>' + esc(i[1]) + '</dd>').join('') + '</dl>');
            return;
        }
        if (state.wf === 'linkage_qtl') {
            items.push(['Population', popSource() === 'dataset' ? 'progeny of the dataset' : (state.family ? state.family.name : '-')]);
            items.push(['Parents', ($('#pp_p1').val() || '?') + ' \u00d7 ' + ($('#pp_p2').val() || '?')]);
            items.push(['Population check', $('#pp_popcheck').is(':checked') ? 'on (max ' + num('pp_pop_max', 5) + '% incompatible)' : 'off']);
            const grp = $('input[name=pp_grouping]:checked').val();
            items.push(['Groups and order', grp === 'rf' ? 'from recombination' : grp === 'reference' ? 'reference map: ' + ($('#pp_m_refmap').val() ? $('#pp_m_refmap option:selected').text() : '-') : 'reference genome']);
        }
        items.push(['Dataset', usedDataset() ? usedDataset().name + ($('#pp_validated').is(':checked') ? ' (validated trials)' : '') : '-']);
        const pr = state.protocols.find(x => String(x.protocol_id) === $('#pp_protocol').val());
        items.push(['Genotyping protocol', pr ? pr.name : '-']);
        if (state.wf === 'linkage_qtl') items.push(['Dosages', { calls: 'calls of the protocol', counts: 'called from the reads (updog F1), phased by MAPpoly', newvcf: 'new VCF: not loaded yet' }[genoFrom()]]);
        items.push(['Reference genome', pr ? (pr.reference_genome || 'not recorded') : '-']);
        items.push(['Ploidy', $('#pp_ploidy').val()]);
        const tr = usedTraits().map(t => t.name.replace(/\|.*$/, ''));
        items.push(['Traits', tr.length ? tr.join(', ') : (state.wf === 'linkage_qtl' ? 'none (map only)' : '-')]);
    } else if (state.wf === 'crossplan') {
        const tr = usedTraits().map(t => t.name.replace(/\|.*$/, ''));
        items.push(['Candidate parents', $('#pp_x_list').val() ? 'list ' + $('#pp_x_list option:selected').text() : usedDataset() ? 'dataset ' + usedDataset().name : '-'],
                   ['Ploidy', $('#pp_x_ploidy').val() + 'x'],
                   ['Genotyping protocol', $('#pp_x_protocol').val() ? $('#pp_x_protocol option:selected').text() : 'none (crossing records only)'],
                   ['Traits', tr.length ? tr.join(', ') : 'none'], ['Progeny wanted', $('#pp_x_n').val()]);
    } else if (state.wf === 'dihaploid') {
        items.push(['4x clones', $('#pp_h_list').val() ? 'list ' + $('#pp_h_list option:selected').text() : '-'],
                   ['Inducer(s)', $('#pp_h_inducers').val() || '-'], ['Genotyping protocol', $('#pp_h_protocol').val() ? $('#pp_h_protocol option:selected').text() : 'none'],
                   ['Dihaploids wanted', $('#pp_h_n').val() + ' per clone']);
    } else if (state.wf === 'dhselect') {
        const text = s => $(s).val() ? $(s + ' option:selected').text() : '-';
        items.push(['Dihaploids', $('#pp_s_list').val() ? 'list ' + text('#pp_s_list') : usedDataset() ? 'dataset ' + usedDataset().name : '-'],
                   ['2x protocol', text('#pp_s_protocol')], ['4x protocol', $('#pp_s_protocol4').val() ? text('#pp_s_protocol4') : 'none (inducer DNA not tested)'],
                   ['Sli markers', $('#pp_s_sli').val().trim() || 'none'], ['Other alleles', $('#pp_s_targets').val().trim() || 'none']);
    } else if (state.wf === 'mas') {
        const tr = usedTraits().map(t => t.name.replace(/\|.*$/, ''));
        items.push(['Accessions', $('#pp_k_list').val() ? 'list ' + $('#pp_k_list option:selected').text() : usedDataset() ? 'dataset ' + usedDataset().name : '-'],
                   ['Ploidy', $('#pp_k_ploidy').val() + 'x'], ['Genotyping protocol', $('#pp_k_protocol').val() ? $('#pp_k_protocol option:selected').text() : '-'],
                   ['Markers', masMarkers().map(m => m.marker + ' ' + m.copies + '+' + (m.rule === 'preferred' ? ' (preferred)' : '')).join(', ') || '-'], ['Test with traits', tr.length ? tr.join(', ') : 'none']);
    } else if (state.wf === 'dosage') {
        items.push(['Engine', $('input[name=pp_dosage_engine]:checked').val()]);
        if (dosageFromProtocol()) {
            items.push(['Read counts', $('#pp_d_counts_protocol option:selected').val() ? $('#pp_d_counts_protocol option:selected').text() : '-']);
            items.push(['Accessions', usedDataset() ? usedDataset().name : 'every sample of the protocol']);
        } else {
            items.push(['File', ($('#pp_dosage_file')[0].files[0] || {}).name || '-']);
        }
    } else if (state.wf === 'refmap') {
        if (refSource() === 'catalogue') {
            const e = asList((state.catalogue || {}).entries).find(x => x.id === state.refEntry);
            items.push(['Map', e ? e.name : '-'], ['Source', e ? e.source_label : '-']);
        } else if (refSource() === 'combine') {
            const on = combineMaps();
            items.push(['Maps', asList(state.maps).filter(m => on.includes(String(m.map_id))).map(m => m.name).join(', ') || '-'],
                       ['Markers added', $('#pp_r_protocol').val() ? $('#pp_r_protocol option:selected').text() : 'none'], ['Name', $('#pp_r_combine_name').val() || '-']);
        } else {
            items.push(['File', ($('#pp_r_file')[0].files[0] || {}).name || '-'], ['Name', $('#pp_r_name').val() || '-'],
                       ['Species', $('#pp_r_species_in').val() || '-'], ['Ploidy', $('#pp_r_ploidy').val()]);
        }
    } else if (state.wf === 'tubar') {
        const src = tubarSource();
        items.push([src === 'list' ? 'Plot list' : 'Dataset', $(src === 'list' ? '#pp_t_list' : '#pp_t_dataset').find('option:selected').val() ? $(src === 'list' ? '#pp_t_list' : '#pp_t_dataset').find('option:selected').text() : '-']);
        if ($('#pp_t_tag').val()) items.push(['Image tag', $('#pp_t_tag').val()]);
        const k = tubarCounts();
        items.push(['Photos', state.tubar ? k.chosen + ' photo(s) of ' + k.plots + ' plot(s)' : '-']);
        items.push(['Several photos of a plot', $('input[name=pp_t_combine]:checked').val() === 'mean' ? 'average the photos' : 'pool the tubers']);
        const am = autosaveMapping();
        items.push(['Save in Breedbase', $('#pp_t_autosave').is(':checked') ? Object.keys(am).length + ' trait(s) when finished' + ($('#pp_t_autosave_overwrite').is(':checked') ? ', replacing stored values' : '') : 'no (choose on the results)']);
    }
    $('#pp_summary').html('<dl>' + items.map(i => '<dt>' + esc(i[0]) + '</dt><dd>' + esc(i[1]) + '</dd>').join('') + '</dl>');
}

function runCheck() {
    const box = $('#pp_check');
    $('#pp_run').prop('disabled', true);
    if (state.wf === 'refmap') {
        const errs = [];
        if (state.catalogue && !state.catalogue.can_save) errs.push('Storing a reference map needs a submitter or curator account.');
        if (refSource() === 'catalogue') {
            if (!state.refEntry) errs.push('Choose a map of the list (step 2).');
        } else if (refSource() === 'combine') {
            const n = combineMaps().length;
            if (!n) errs.push('Choose the maps to combine (step 2).');
            if (n > 6) errs.push('Choose at most 6 maps (step 2).');
            if (n === 1 && !$('#pp_r_protocol').val()) errs.push('Choose a second map, or the protocol with your markers (step 2).');
            if (!$('#pp_r_combine_name').val().trim()) errs.push('Give the combined map a name (step 2).');
        } else {
            if (!$('#pp_r_file')[0].files[0]) errs.push('Choose the map file (step 2).');
            if (!$('#pp_r_name').val().trim()) errs.push('Give the map a name (step 2).');
            if (!$('#pp_r_species_in').val().trim()) errs.push('Give the species (step 2).');
            const pl = Number($('#pp_r_ploidy').val());
            if (!(pl >= 2 && pl <= 16)) errs.push('Set the ploidy (2 to 16).');
        }
        box.html(checkList(errs, [], {}));
        $('#pp_run').prop('disabled', errs.length > 0);
        return;
    }
    if (state.wf === 'dosage' || state.wf === 'tubar') {
        const file = state.wf === 'dosage' ? $('#pp_dosage_file')[0].files[0] : null;
        const errs = [];
        if (state.wf === 'tubar') {
            if (!tubarSelection()) errs.push('Choose a plot list or a dataset (step 2).');
            else if (state.tubar && !tubarCounts().usable) errs.push('None of the plots has a JPEG photo' + (state.tubar.tag ? ' tagged "' + state.tubar.tag + '"' : '') + '.');
            else if (state.tubar && !tubarCounts().chosen) errs.push('Every photo is unticked: tick the photos to measure (step 2).');
            if ($('#pp_t_autosave').is(':checked')) {
                const am = autosaveMapping();
                if (state.tubar && !state.tubar.can_store) errs.push('Saving phenotypes needs a submitter or curator account: untick "Save the plot values in Breedbase" (step 3).');
                if (!Object.keys(am).length) errs.push('Choose the trait of at least one measurement to save (step 3), or untick the automatic save.');
                const bad = Object.keys(am).filter(k => !/\S\|\S+:\S+/.test(am[k]));
                if (bad.length) errs.push('Pick the trait from the suggestions (name|ONTOLOGY:id) for: ' + bad.join(', ') + ' (step 3).');
                const vals = Object.values(am);
                if (new Set(vals).size !== vals.length) errs.push('One trait per measurement: the same trait is chosen twice (step 3).');
            }
        } else if (state.wf === 'dosage' && dosageFromProtocol()) {
            const pr = state.protocols.find(x => String(x.protocol_id) === $('#pp_d_counts_protocol').val());
            if (!pr) errs.push('Choose the genotyping protocol with the read counts (step 2).');
            else if (!pr.n_markers) errs.push('This protocol has no marker details (old format): its read counts cannot be exported. Upload the VCF instead.');
        } else if (state.wf === 'dosage' && $('input[name=pp_dosage_engine]:checked').val() === 'updog') {
            errs.push('Load the new VCF into Breedbase first (step 2), then choose its protocol under "A genotyping protocol in Breedbase".');
        } else if (!file) {
            errs.push('Choose the file to upload (step 2).');
        }
        const de = $('input[name=pp_dosage_engine]:checked').val();
        if (state.wf === 'dosage' && de === 'clustercall' && (!$('#pp_d_p1').val() || !$('#pp_d_p2').val())) errs.push('ClusterCall needs the names of both parent samples.');
        if (state.wf === 'dosage' && de === 'updog' && ['f1', 's1'].includes($('#pp_d_model').val()) && !$('#pp_d_p1').val()) errs.push('The F1 / S1 models need the parent sample name(s).');
        const pkg = { updog: 'updog', fitpoly: 'fitPoly', clustercall: 'ClusterCall' }[de];
        if (state.wf === 'dosage' && state.packages[pkg] === null) errs.push(pkg + ' is not installed on this server.');
        if (state.wf === 'tubar' && state.packages.TubAR === null) errs.push('TubAR is not installed on this server.');
        box.html(checkList(errs, [], {}));
        $('#pp_run').prop('disabled', errs.length > 0);
        return;
    }
    const early = state.wf === 'linkage_qtl' && mapSource() !== 'stored' ? [
        genoFrom() === 'newvcf' ? 'Load the new VCF first (step 2), then choose its protocol under "Read counts" or "Dosage calls".' : '',
        mapSource() === 'reference' && !(p => p.grouping === 'reference' && p.reference_map_id)(params().map) ? 'Choose the reference map (step 2).' : ''].filter(x => x) : [];
    if (early.length) { box.html(checkList(early, [], {})); $('#pp_run').prop('disabled', true); return; }
    box.html('<span class="bb-spin"></span> ' + (state.wf === 'crossplan' || state.wf === 'dihaploid' ? 'Reading the crossing records of the parents...' : state.wf === 'dhselect' ? 'Checking the pedigree and the genotypes of the dihaploids...' : state.wf === 'mas' ? 'Checking the markers and the genotypes...' : 'Checking the family, the samples and the ploidy of the calls...'));
    post('/ajax/polyploid/check', { params: JSON.stringify(params()) }).then(r => {
        state.check = r;
        box.html(checkList(asList(r.errors), asList(r.warnings), r.facts || {}));
        $('#pp_run').prop('disabled', !r.ok);
    }).catch(e => box.html(alertBox('danger', esc(e.message))));
}

function checkList(errors, warnings, f) {
    let h = '<ul class="pp-check-list">';
    errors.forEach(e => { h += '<li class="pp-err"><span class="glyphicon glyphicon-remove-circle"></span>' + esc(e) + '</li>'; });
    warnings.forEach(w => { h += '<li class="pp-warn"><span class="glyphicon glyphicon-warning-sign"></span>' + esc(w) + '</li>'; });
    if (!errors.length) h += '<li class="pp-okc"><span class="glyphicon glyphicon-ok-circle"></span>Ready to run.</li>';
    h += '</ul>';
    const facts = [];
    if (f.candidates !== undefined) facts.push(stat(f.candidates, 'candidate parents'), stat((f.crossing_records || {}).used || 0, 'crosses with a result'), stat(f.with_ebn, 'with EBN'), stat(f.with_s_genotype, 'with S alleles'));
    if (f.clones !== undefined) facts.push(stat(f.clones, '4x clones'), stat(f.inducers, 'inducers'), stat(f.induction_crosses, 'induction crosses recorded'), stat(f.dihaploids, 'dihaploids recorded'));
    if (f.putative_dihaploids !== undefined) facts.push(stat(f.putative_dihaploids, 'putative dihaploids'), stat(f.clones_genotyped + ' / ' + f.source_clones, '4x clones genotyped'), stat(f.inducers_genotyped, 'inducers genotyped'));
    if (f.n_mas_markers !== undefined) facts.push(stat(f.n_mas_markers, 'markers to use'));
    if (f.samples !== undefined) facts.push(stat(f.genotyped + ' / ' + f.samples, 'genotyped'));
    if (f.progeny_genotyped !== undefined) facts.push(stat(f.progeny_genotyped, 'progeny genotyped'));
    if (f.n_markers) facts.push(stat(f.n_markers, 'markers in protocol'));
    if (f.alleles_per_call) {
        const a = f.alleles_per_call;
        facts.push(stat(Object.keys(a).map(k => k + ':' + a[k]).join(' '), 'alleles per call (sample)'));
    }
    if (facts.length) h += '<div class="bb-stats">' + facts.join('') + '</div>';
    if (f.n_unmatched) h += '<details><summary>' + f.n_unmatched + ' accession(s) without genotypes</summary><p class="pp-muted">' + asList(f.unmatched).map(esc).join(', ') + (f.n_unmatched > 50 ? ' ...' : '') + '</p></details>';
    return h;
}

// ---------------------------------------------------------------------------
// run and status
// ---------------------------------------------------------------------------

function startRun() {
    $('#pp_run').prop('disabled', true);
    const notify = $('#pp_notify').is(':checked') ? 1 : 0;
    let req;
    if (state.wf === 'refmap') {
        const fd = new FormData();
        if (refSource() === 'catalogue') {
            fd.append('catalogue_id', state.refEntry);
        } else if (refSource() === 'combine') {
            fd.append('map_ids', combineMaps().join(','));
            fd.append('protocol_id', $('#pp_r_protocol').val() || '');
            fd.append('name', $('#pp_r_combine_name').val().trim());
        } else {
            fd.append('file', $('#pp_r_file')[0].files[0]);
            const f = { name: '#pp_r_name', species: '#pp_r_species_in', ploidy: '#pp_r_ploidy', population: '#pp_r_population', parents: '#pp_r_parents', citation: '#pp_r_citation', doi: '#pp_r_doi', sheet: '#pp_r_sheet' };
            Object.keys(f).forEach(k => fd.append(k, $(f[k]).val().trim()));
            $('.pp-r-col').each(function() { fd.append('col_' + $(this).data('k'), $(this).val().trim()); });
        }
        fd.append('notify', notify);
        req = post(refSource() === 'combine' ? '/ajax/polyploid/combine_run' : '/ajax/polyploid/reference_run', fd, true);
    } else if (state.wf === 'dosage' || state.wf === 'tubar') {
        const fd = new FormData();
        const tool = state.wf === 'tubar' ? 'tubar' : $('input[name=pp_dosage_engine]:checked').val();
        fd.append('tool', tool);
        if (state.wf === 'tubar') {
            const sel = tubarSelection();
            Object.keys(sel).forEach(k => fd.append(k, sel[k]));
            fd.append('combine', $('input[name=pp_t_combine]:checked').val() || 'pool');
            if ($('#pp_t_autosave').is(':checked')) {
                const am = autosaveMapping();
                const k = tubarCounts();
                const over = $('#pp_t_autosave_overwrite').is(':checked');
                const ok = window.confirm('Save the TubAR values in Breedbase when the job finishes?\n\n'
                    + k.plots + ' plot(s), ' + k.chosen + ' photo(s)\n'
                    + Object.keys(am).map(c => '  ' + c + '  \u2192  ' + am[c]).join('\n') + '\n\n'
                    + (over ? 'Values already stored for these plots and traits will be REPLACED.' : 'Values already stored for these plots and traits are kept (the new ones are skipped).'));
                if (!ok) { $('#pp_run').prop('disabled', false); return; }
                try { window.localStorage.setItem(TUBAR_TRAITS_KEY, JSON.stringify(am)); } catch (e) { /* private mode */ }
                fd.append('auto_save', 1);
                fd.append('mapping', JSON.stringify(am));
                fd.append('overwrite', over ? 1 : 0);
            }
        } else if (state.wf === 'dosage' && dosageFromProtocol()) {
            fd.append('source', 'protocol');
            fd.append('counts_protocol_id', $('#pp_d_counts_protocol').val());
            if (usedDataset()) fd.append('dataset_id', usedDataset().dataset_id);
        } else {
            fd.append('file', $('#pp_dosage_file')[0].files[0]);
        }
        if (state.wf === 'dosage' && (tool === 'fitpoly' || tool === 'clustercall')) fd.append('positions_protocol_id', $('#pp_d_pos_protocol').val());
        fd.append('ploidy', $('#pp_d_ploidy').val());
        fd.append('model', $('#pp_d_model').val());
        fd.append('min_prob', $('#pp_d_minp').val());
        fd.append('p1', $('#pp_d_p1').val());
        fd.append('p2', $('#pp_d_p2').val());
        fd.append('colorcard', $('#pp_t_card').val());
        fd.append('notify', notify);
        req = post('/ajax/polyploid/upload_run', fd, true);
    } else {
        req = post('/ajax/polyploid/run', { params: JSON.stringify(params()), notify: notify });
    }
    req.then(r => openRun(r.run_id)).catch(e => {
        $('#pp_check').append(alertBox('danger', esc(e.message)));
        $('#pp_run').prop('disabled', false);
    });
}

function openRun(runId) {
    state.runId = runId;
    if (window.history && window.history.replaceState) window.history.replaceState(null, '', '/tools/polyploid?run_id=' + encodeURIComponent(runId));
    goTo(5);
    $('#pp_results').html('');
    pollStatus();
    loadRuns();
}

function pollStatus() {
    clearTimeout(state.poll);
    const runId = state.runId;
    get('/ajax/polyploid/status', { run_id: runId }).then(s => {
        if (runId !== state.runId) return;
        renderStatus(runId, s);
        if (s.state === 'queued' || s.state === 'running') state.poll = setTimeout(pollStatus, 5000);
        else if (s.state === 'stopped') $('#pp_results').html(stoppedHtml());
        else loadResults(runId, s);
    }).catch(e => {
        if (runId !== state.runId) return;
        // a short interruption (server restart, sleeping laptop) does not lose the page
        if ($('#pp_run_body').length && (state.pollFails = (state.pollFails || 0) + 1) < 12) {
            $('#pp_run_net').text('The server did not answer; trying again.');
            state.poll = setTimeout(pollStatus, 8000);
        } else $('#pp_status').html(alertBox('danger', esc(e.message)));
    });
}

/** the card of a run: steps, elapsed time, log. Only what changed is redrawn. */
function renderStatus(runId, s) {
    const running = s.state === 'queued' || s.state === 'running';
    const linkage = s.workflow === 'linkage_qtl';
    state.pollFails = 0;
    if ($('#pp_run_body').data('run') !== runId) {
        $('#pp_status').html('<div class="bb-card pp-run"><div class="pp-run-head"><div><h3>' + esc(s.name || runId) + '</h3><div class="pp-muted" id="pp_run_sub"></div></div>'
            + '<div class="pp-run-clock"><span id="pp_run_pill"></span><b id="pp_run_clock"></b><span class="pp-muted" id="pp_run_clock_l"></span><div id="pp_run_stop"></div></div></div>'
            + '<div id="pp_run_body" aria-live="polite"></div><div class="pp-muted" id="pp_run_net"></div>'
            + '<details class="pp-run-log"><summary>Log</summary><div class="pp-log" id="pp_run_log"></div>'
            + '<a href="/ajax/polyploid/file?run_id=' + encodeURIComponent(runId) + '&name=log">Download the full log</a></details></div>');
        $('#pp_run_body').data('run', runId);
    }
    $('#pp_run_net').text('');
    $('#pp_run_pill').html(pill(s.state));
    if (!running) $('#pp_run_stop').html('');
    else if (!$('#pp_run_stop').html()) $('#pp_run_stop').html(STOP_BTN);
    $('#pp_run_sub').html((s.started ? 'Started ' + esc(new Date(s.started * 1000).toLocaleString()) + '. ' : '')
        + (running ? 'It runs on the server: you can close this page and come back from <b>My runs</b> or the email.' : ''));
    const body = running ? (linkage ? progressHtml(s) : '<div class="ppv-now"><b>' + esc(s.state === 'queued' ? 'Waiting in the job queue' : s.progress || 'Running') + '</b></div><div class="ppv-any"><em></em></div>') : (linkage && (s.state === 'failed' || s.state === 'stopped') ? progressHtml(s) : '');
    if (state.runBody !== body || !$('#pp_run_body').html()) { $('#pp_run_body').html(body); state.runBody = body; }
    const log = $('#pp_run_log')[0], atEnd = log.scrollHeight - log.scrollTop - log.clientHeight < 30;
    log.textContent = s.log || '(empty)';
    if (atEnd) log.scrollTop = log.scrollHeight;
    // the clock goes on between two answers of the server
    clearInterval(state.clock);
    const end = running ? null : s.ended, t0 = Date.now(), at = (end || s.now) - s.started;
    const known = s.started && (running || end);
    const tick = () => $('#pp_run_clock').text(known ? clock(at + (running ? (Date.now() - t0) / 1000 : 0)) : '');
    $('#pp_run_clock_l').text(known ? (running ? 'elapsed' : 'total time') : '');
    tick();
    if (running && known) state.clock = setInterval(tick, 1000);
}

const STOP_BTN = '<button type="button" class="btn btn-default btn-sm" id="pp_stop"><span class="glyphicon glyphicon-stop"></span> Stop run</button>';

function stoppedHtml() {
    return '<div class="bb-card"><h3>You stopped this run</h3><p class="bb-help">It has no results. Start it again when you want: the run does not go on from where it was.</p>'
        + (state.wf ? '<button class="btn btn-primary pp-next" data-goto="3">Change the settings</button>' : '') + '</div>';
}

function pill(s) {
    const cls = { finished: 'bb-pill-ok', failed: 'bb-pill-bad', running: 'bb-pill-open', queued: 'bb-pill-open' }[s] || '';
    return '<span class="bb-pill ' + cls + '">' + esc(s) + '</span>';
}

function fileLink(runId, f, label) {
    if (!f) return '';
    const name = f.replace(/^pp_[0-9]{8}_[0-9]{6}_[A-Za-z0-9]{6}\./, '');
    return '<a class="btn btn-default btn-sm" href="/ajax/polyploid/file?run_id=' + encodeURIComponent(runId) + '&name=' + encodeURIComponent(name) + '"><span class="glyphicon glyphicon-download-alt"></span> ' + esc(label) + '</a> ';
}

// ---------------------------------------------------------------------------
// results
// ---------------------------------------------------------------------------

function loadResults(runId, status) {
    $('#pp_results').html('<span class="bb-spin"></span> Loading the results...');
    get('/ajax/polyploid/results', { run_id: runId }).then(r => {
        if (runId !== state.runId) return;
        renderResults(runId, r);
        if (!status || status.workflow !== 'linkage_qtl') return;
        const bar = status.state === 'finished' ? timeBarHtml((r.results || {}).diagnostics) : '';
        if (bar) $('#pp_run_body').html(bar);
    })
        .catch(e => {
            const res = e.response || {};
            $('#pp_results').html(alertBox('danger', '<b>The analysis did not finish.</b> ' + esc(e.message)) + diagnosticsHtml(res.results));
        });
}

/** stage by stage table + the hint of the failed stage */
export function diagnosticsHtml(res, noHint) {
    if (!res) return '';
    const d = asList(res.diagnostics);
    let h = '';
    if (!noHint && (res.status === 'failed' || res.hint)) {
        h += '<div class="pp-hint"><b>What to do:</b> ' + esc(res.hint || 'Download the log and send it to the site administrator with the run id.') + '</div>';
    }
    if (!d.length) return h;
    h += '<div class="bb-card"><h3>Diagnostics</h3><p class="bb-help">Each stage of the analysis, how long it took and, for a stage that failed, the message of the R package and what to change.</p>'
        + '<div class="bb-table-wrap"><table class="bb-table pp-diag"><thead><tr><th>Stage</th><th>Time</th><th>Result</th></tr></thead><tbody>'
        + d.map(x => '<tr><td>' + esc(x.label) + '</td><td>' + fmt(x.seconds, 1) + ' s</td>'
            + (x.ok ? '<td class="pp-okc">ok</td>' : '<td class="fail">' + esc(x.error) + '<div class="pp-muted">' + esc(x.hint) + '</div></td>') + '</tr>').join('')
        + '</tbody></table></div></div>';
    return h;
}

function warningsHtml(res) {
    const w = asList(res.warnings);
    if (!w.length) return '';
    return '<div class="alert alert-warning"><b>Notes</b><ul>' + w.map(x => '<li>' + esc(x) + '</li>').join('') + '</ul></div>';
}

function manifestHtml(runId, r) {
    const m = r.manifest || {};
    const v = m.versions || (r.results || {}).versions || {};
    const inp = m.inputs || {};
    const rows2 = [
        ['Dataset', inp.dataset_name ? inp.dataset_name + ' (id ' + inp.dataset_id + ')' : ''],
        ['Family', inp.family_name || ''],
        ['Genotyping protocol', inp.protocol_name ? inp.protocol_name + ' (id ' + inp.protocol_id + ')' : ''],
        ['Reference genome', m.reference_genome || inp.reference_genome || ''],
        ['Input file', m.input || ''],
        ['Ploidy', m.ploidy || ''],
        ['Filters', m.filters ? JSON.stringify(m.filters) : ''],
        ['Packages', Object.keys(v).map(k => k + ' ' + v[k]).join(', ')],
        ['Started / finished', (m.started || '') + ' / ' + (m.finished || '')]
    ].filter(x => x[1] !== '' && x[1] !== undefined);
    return '<div class="bb-card"><h3>Run record</h3><p class="bb-help">Saved with the run: inputs, reference assembly, filters, settings and package versions.</p>'
        + '<table class="bb-table">' + rows2.map(x => '<tr><td><b>' + esc(x[0]) + '</b></td><td>' + esc(x[1]) + '</td></tr>').join('') + '</table>'
        + '<div class="pp-files">' + fileLink(runId, 'manifest.json', 'Manifest (JSON)') + fileLink(runId, 'log', 'Log') + '</div></div>';
}

function renderResults(runId, r) {
    const res = r.results || {};
    const wf = res.workflow;
    state.protocolId = ((r.manifest || {}).genotyping_protocol || {}).id || ((((r.meta || {}).params || {}).inputs) || {}).protocol_id;
    if (res.status === 'failed') {
        $('#pp_results').html(failureHtml(res) + warningsHtml(res) + diagnosticsHtml(res, true) + manifestHtml(runId, r));
        return;
    }
    if (wf === 'linkage_qtl') { renderQtlRun(runId, r); return; }
    let h = warningsHtml(res);
    if (wf === 'gwas') h += gwasHtml(runId, res) + geneticsHtml(runId, res);
    else if (wf === 'tubar') h += tubarHtml(runId, res);
    else if (wf === 'refmap') h += refmapHtml(runId, res, r.meta);
    else if (wf === 'crossplan') h += crossPlanHtml(runId, res);
    else if (wf === 'dihaploid') h += dihaploidHtml(runId, res);
    else if (wf === 'dhselect') h += dhSelectHtml(runId, res);
    else if (wf === 'mas') h += masHtml(runId, res);
    else h += dosageHtml(runId, res);
    h += plotsHtml(runId, res) + diagnosticsHtml(res) + manifestHtml(runId, r);
    $('#pp_results').html(h);
    if (wf === 'gwas') drawGwas(res);
    if (wf === 'dhselect') countSelected();
    if (wf === 'mas') countMas();
    if (wf === 'tubar') loadTubarSave(runId);
}

/** a run that stopped: what happened, what to change, how far the markers got */
export function failureHtml(res) {
    const ref = res.reference_map;
    const f = Object.assign({}, res.filters || {}, ref ? { placed: ref.placed } : {});
    const fun = funnelHtml(f);
    return '<div class="bb-card pp-fail"><h3><span class="glyphicon glyphicon-exclamation-sign"></span> The analysis stopped</h3><p class="pp-fail-msg">' + esc(res.error) + '</p>'
        + '<div class="pp-hint"><b>What to do:</b> ' + esc(res.hint || 'Download the log and send it to the site administrator with the run id.') + '</div>'
        + (state.wf ? '<button class="btn btn-primary pp-next" data-goto="2">Change the data</button> <button class="btn btn-default pp-next" data-goto="3">Change the settings</button>' : '')
        + (fun ? '<h4>Markers before it stopped</h4>' + fun : '') + '</div>';
}

// ---------------------------------------------------------------------------
// linkage map and QTL results
// ---------------------------------------------------------------------------

/** headline of the run: the cross, the map and the QTL */
export function qtlHeadHtml(r) {
    const res = r.results || {}, prm = (r.meta || {}).params || {}, par = prm.parents || {};
    const q = res.qtl, qs = qtlList(res), groups = rows((res.map || {}).groups);
    const traits = asList((q || {}).traits);
    const n = asList((res.map || {}).individuals).length || (res.samples || {}).progeny_genotyped;
    let line;
    if (!q) line = 'Linkage map built. No QTL mapping was asked for.';
    else if (q.failed) line = 'The linkage map is complete; the QTL mapping did not finish.';
    else if (q.skipped) line = 'The linkage map is complete; QTL mapping was skipped.';
    else if (!qs.length) line = 'No QTL passed the threshold for ' + traits.map(bareTrait).join(', ') + '.';
    else {
        line = traits.slice(0, 4).map(t => {
            const a = qs.filter(x => x.trait === t), top = a.reduce((b, x) => (!b || (x.score || 0) > (b.score || 0) ? x : b), null);
            return a.length ? a.length + ' QTL for ' + bareTrait(t) + ', the strongest on linkage group ' + top.group + ' at ' + fmt(top.pos, 1) + ' cM' : 'no QTL for ' + bareTrait(t);
        }).join('; ') + (traits.length > 4 ? '; and ' + (traits.length - 4) + ' more traits' : '') + '.';
    }
    return '<div class="bb-card pp-qhead"><div class="pp-muted">' + esc(prm.ploidy || '') + (prm.ploidy ? 'x full-sib family' : '') + '</div><h3>' + esc(par.p1 || 'P1') + ' &times; ' + esc(par.p2 || 'P2') + '</h3>'
        + '<p class="pp-qline">' + esc(line.charAt(0).toUpperCase() + line.slice(1)) + '</p><div class="bb-stats">'
        + (q && !q.failed && !q.skipped ? stat(qs.length, 'QTL') : '') + stat(esc(n || ''), 'progeny') + stat(groups.reduce((a, g) => a + g.n_markers, 0), 'markers mapped')
        + stat(groups.length, 'linkage groups') + stat(fmt(groups.reduce((a, g) => a + (g.length_cM || 0), 0), 0) + ' <small>cM</small>', 'map length') + '</div></div>';
}

function renderQtlRun(runId, r) {
    const res = r.results || {}, q = res.qtl;
    const ok = q && !q.failed && !q.skipped;
    const nw = asList(res.warnings).length;
    const gen = geneticsHtml(runId, res), pop = populationHtml(runId, res), plots = plotsHtml(runId, res);
    const tabs = [['qtl', 'QTL', q ? qtlTabHtml(runId, res) : ''], ['map', 'Linkage map', mapTabHtml(runId, r)], ['gen', 'Heritability & genes', gen],
        ['pop', 'Family check', pop], ['fig', 'R figures', plots], ['run', 'Run details' + (nw ? ' <span class="badge">' + nw + '</span>' : ''), warningsHtml(res) + diagnosticsHtml(res) + manifestHtml(runId, r)]].filter(t => t[2]);
    $('#pp_results').html(qtlHeadHtml(r) + '<div class="bb-tabs pp-qtabs" role="tablist">' + tabs.map((t, i) => '<button type="button" role="tab" class="bb-tab' + (i ? '' : ' on') + '" aria-selected="' + (i ? 'false' : 'true') + '" data-tab="' + t[0] + '">' + t[1] + '</button>').join('') + '</div>'
        + tabs.map((t, i) => '<div class="pp-qtab" role="tabpanel" data-tab="' + t[0] + '"' + (i ? ' style="display:none"' : '') + '>' + t[2] + '</div>').join(''));
    const qs = qtlList(res);
    state.view = { runId: runId, r: r, res: res, traits: ok ? asList(q.traits) : [], trait: null, qtl: null, w: 0 };
    // the trait with the strongest QTL first
    const best = qs.reduce((b, x) => (!b || (x.score || 0) > (b.score || 0) ? x : b), null);
    state.view.trait = best ? best.trait : state.view.traits[0] || null;
    state.view.qtl = best ? best.id : null;
    drawView();
}

function qtlTabHtml(runId, res) {
    const q = res.qtl, files = res.files || {};
    if (q.skipped) return '<div class="bb-card">' + alertBox('info', esc(q.reason)) + traitValuesHtml(res) + '</div>';
    if (q.failed) return '<div class="bb-card">' + alertBox('danger', '<b>QTL mapping failed at: ' + esc(q.stage) + '.</b><br/>' + esc(q.error)) + '<div class="pp-hint"><b>What to do:</b> ' + esc(q.hint) + '</div><p class="pp-muted">The linkage map is complete: save it (Linkage map) and start the QTL run from it.</p>' + traitValuesHtml(res) + '</div>';
    const traits = asList(q.traits);
    return '<div class="bb-card"><div class="bb-card-head"><h3>Genome scan</h3>' + svgButton('qtl_scan', '#pp_scan') + '</div>'
        + (traits.length > 1 ? '<div class="bb-segs" id="pp_q_traits">' + traits.map(t => '<button type="button" class="bb-seg" data-trait="' + esc(t) + '">' + esc(bareTrait(t)) + '</button>').join('') + '<button type="button" class="bb-seg" data-trait="">All traits</button></div>' : '')
        + '<div class="ppv-plot" id="pp_scan"></div>'
        + '<p class="pp-muted ppv-key"><span><i style="background:#2b7a4b;height:2px"></i>evidence for a QTL</span><span><i style="background:#f47230"></i>QTL peak and support interval</span><span><i class="dash"></i>threshold</span></p>'
        + '<p class="bb-help">The higher the line, the stronger the evidence that a gene for the trait is there.' + (q.engine === 'polyqtlR' ? '' : ' The profile of a linkage group with a QTL is computed with the other QTL in the model.') + ' Click a QTL to see which parental homologs carry it.</p></div>'
        + '<div id="pp_qtl_detail"></div>'
        + '<div class="bb-card"><h3>QTL found</h3><div id="pp_qtl_table"></div>' + cofactorHtml(res) + '<details><summary>Method and settings</summary>' + qtlSettingsHtml(res) + '</details>' + traitValuesHtml(res)
        + '<div class="pp-files">' + fileLink(runId, files.qtl, 'QTL (CSV)') + fileLink(runId, files.profile, 'Profile (CSV)') + fileLink(runId, files.qtl_model, 'Multiple-QTL model (CSV)') + '</div></div>';
}

function svgButton(name, target) { return '<button type="button" class="btn btn-default btn-xs pp-svg" data-name="' + name + '" data-target="' + target + '" title="Download this figure as SVG"><span class="glyphicon glyphicon-download-alt"></span> SVG</button>'; }

function cofactorHtml(res) {
    const cm = rows(res.qtl_cofactors);
    if (!cm.length) return '';
    const k = Object.keys(cm[0]);
    return '<h4>Multiple-QTL model (polyqtlR cofactors)</h4><div class="bb-table-wrap"><table class="bb-table"><thead><tr>' + k.map(x => '<th>' + esc(x) + '</th>').join('') + '</tr></thead><tbody>'
        + cm.map(x => '<tr>' + k.map(y => '<td>' + esc(typeof x[y] === 'number' ? fmt(x[y], 3) : x[y]) + '</td>').join('') + '</tr>').join('') + '</tbody></table></div>';
}

function traitValuesHtml(res) {
    const qi = asList(res.qtl_input);
    return qi.length ? '<details><summary>Trait values used</summary><table class="bb-table"><tr><th>Trait</th><th>Progeny with values</th><th>Mean</th><th>SD</th><th>Distinct values</th></tr>'
        + qi.map(x => '<tr><td>' + esc(bareTrait(x.trait)) + '</td><td>' + x.n_with_values + ' / ' + x.n_mapped + '</td><td>' + fmt(x.mean) + '</td><td>' + fmt(x.sd) + '</td><td>' + x.n_distinct + '</td></tr>').join('') + '</table></details>' : '';
}

/** one row per QTL, in words a breeder reads */
export function qtlTableHtml(res, traits, chosen) {
    const qs = qtlList(res).filter(q => traits.includes(q.trait)), sc = scoreOf(res);
    if (!qs.length) return alertBox('info', 'No QTL above the significance threshold.');
    const h2 = qs.some(q => q.h2 !== null), p = qs.some(q => q.p !== undefined), many = traits.length > 1;
    return '<div class="bb-table-wrap"><table class="bb-table pp-qtable"><thead><tr><th>QTL</th>' + (many ? '<th>Trait</th>' : '') + '<th>Linkage group</th><th>Peak (cM)</th><th>Support interval (cM)</th><th>' + esc(sc.label) + '</th>' + (p ? '<th>p</th>' : '')
        + (h2 ? '<th title="Share of the variance of the trait values explained by the QTL">Variance explained</th>' : '') + '<th>Closest marker</th><th>Genome interval</th></tr></thead><tbody>'
        + qs.map(q => '<tr class="pp-qrow' + (q.id === chosen ? ' on' : '') + '" data-q="' + q.id + '" tabindex="0"><td><b>' + q.id + '</b></td>' + (many ? '<td>' + esc(bareTrait(q.trait)) + '</td>' : '') + '<td>' + esc(q.group) + '</td><td>' + fmt(q.pos, 1) + '</td><td>' + (q.lo === null ? '' : fmt(q.lo, 1) + ' to ' + fmt(q.hi, 1))
            + '</td><td>' + fmt(q.score, 1) + '</td>' + (p ? '<td>' + esc(q.p) + '</td>' : '') + (h2 ? '<td>' + (q.h2 === null ? '' : pct(q.h2)) + '</td>' : '') + '<td>' + esc(q.marker) + '</td><td>'
            + (q.region ? esc(q.region.chrom) + ': ' + fmt(q.region.start / 1e6, 2) + ' to ' + fmt(q.region.end / 1e6, 2) + ' Mb' : '') + '</td></tr>').join('') + '</tbody></table></div>';
}

/** the chosen QTL: the parental homologs and their effects */
export function qtlDetailHtml(r, id, W) {
    const res = r.results, q = qtlList(res).find(x => x.id === id);
    if (!q) return '';
    const prm = (r.meta || {}).params || {}, ploidy = Number(prm.ploidy) || 4, par = prm.parents || {};
    const g = gametes(q.effects, ploidy);
    const hom = (a, name) => esc(name) + ': ' + a.map(x => '<span class="ppv-hom">' + x + '</span>').join('');
    const side = (s, label) => '<div class="ppv-gam"><b>' + label + '</b><div>' + hom(s.P1, par.p1 || 'P1') + '</div><div>' + hom(s.P2, par.p2 || 'P2') + '</div></div>';
    return '<div class="bb-card"><div class="bb-card-head"><h3>' + q.id + ': ' + esc(bareTrait(q.trait)) + ', linkage group ' + esc(q.group) + '</h3><span>'
        + (q.region ? '<button type="button" class="btn btn-default btn-xs pp-qgenes" data-region="' + q.id + '"><span class="glyphicon glyphicon-search"></span> Genes in the interval</button> ' : '') + svgButton('homologs_' + q.id, '#pp_homologs') + '</span></div>'
        + '<p class="bb-help">The ' + 2 * ploidy + ' parental homologs around the QTL, as phased by MAPpoly. ' + (q.effects.length ? 'The colour and the bar show how much each one raises or lowers the trait.' : 'polyqtlR draws the homolog effects under R figures.') + '</p>'
        + '<div class="ppv-plot" id="pp_homologs">' + homologSvg(res, q, ploidy, [par.p1, par.p2], W) + '</div>'
        + '<p class="pp-muted ppv-key"><span><i class="dot on"></i>ALT allele</span><span><i class="dot"></i>REF allele</span>'
        + (q.effects.length ? '<span><i style="background:' + effectColor(1, 1) + '"></i>raises the trait</span><span><i style="background:' + effectColor(-1, 1) + '"></i>lowers the trait</span>' : '') + '</p>'
        + (g ? '<div class="ppv-gams">' + side(g.high, 'To raise the trait, inherit') + side(g.low, 'To lower the trait, inherit') + '</div><p class="pp-muted">The best ' + ploidy / 2 + ' homologs of each parent by their additive effects at this QTL (QTLpoly). Interactions between homologs are not counted.</p>' : '') + '</div>';
}

function mapTabHtml(runId, r) {
    const res = r.results, m = res.map || {}, f = res.filters || {}, d = res.dosage, files = res.files || {};
    const groups = rows(m.groups);
    const ref = res.reference_map;
    const fun = funnelHtml(Object.assign({}, f, { placed: ref ? ref.placed : undefined, mapped: groups.reduce((a, g) => a + g.n_markers, 0) }));
    return '<div class="bb-card"><div class="bb-card-head"><h3>Linkage map</h3>' + svgButton('linkage_map', '#pp_map_plot') + '</div>'
        + '<div class="ppv-plot" id="pp_map_plot"></div><p class="pp-muted ppv-key"><span><i style="background:#2b7a4b;height:2px"></i>marker</span>' + (qtlList(res).length ? '<span><i style="background:#f47230"></i>QTL and support interval</span>' : '') + '</p>'
        + '<p class="pp-muted">Groups: ' + (ref ? 'reference map (' + esc(ref.name) + ')' : esc(m.grouping)) + '. Marker order: ' + esc(m.order) + '. Phased by MAPpoly.</p>'
        + (d ? '<p class="pp-muted">Dosages called from the reads with updog (F1 model): ' + d.markers_input + ' markers &rarr; ' + d.markers_called + ' called (' + d.few_reads + ' with too few reads, ' + d.misclassified + ' unreliable), call rate ' + pct(d.call_rate) + '.</p>' : '')
        + (fun ? '<h4>Markers kept at each step</h4>' + fun : '')
        + '<details><summary>Every linkage group</summary><div class="bb-table-wrap"><table class="bb-table"><thead><tr><th>Group</th><th>Markers mapped / tried</th><th>Length (cM)</th><th>Largest gap (cM)</th></tr></thead><tbody>'
        + groups.map(g => '<tr><td>' + esc(g.group) + '</td><td>' + g.n_markers + ' / ' + g.markers_in + '</td><td>' + fmt(g.length_cM, 1) + '</td><td>' + fmt(g.max_gap_cM, 1) + '</td></tr>').join('')
        + '</tbody></table></div></details>' + genoReportHtml(res)
        + '<div class="pp-files">' + fileLink(runId, files.map, 'Map and phases (CSV)') + fileLink(runId, files.genoprob, 'Genotype probabilities (RDS)') + fileLink(runId, files.calls, 'Called dosages (VCF)') + '</div></div>'
        + saveMapHtml(runId, r)
        + (d ? '<div class="bb-card"><h3>Load the called dosages into Breedbase</h3><p class="bb-help">Optional: stored as a new protocol with the standard genotype loader, so other runs start from the calls.</p><div id="pp_load"><button class="btn btn-default" id="pp_load_open" data-run="' + esc(runId) + '"><span class="glyphicon glyphicon-cloud-upload"></span> Load these genotypes</button><div id="pp_load_msg"></div></div></div>' : '');
}

/** draws the figures of the open tab at the width of the page */
function drawView() {
    const v = state.view;
    if (!v || v.runId !== state.runId || !$('.pp-qtabs').length) return;
    const W = Math.max(560, Math.floor(($('.pp-qtab:visible .ppv-plot').first().width()) || $('#pp_results').width() - 42 || 860));
    const shown = v.trait ? [v.trait] : v.traits;
    v.w = W;
    v.shown = shown;
    $('#pp_q_traits .bb-seg').each(function() { $(this).toggleClass('on', ($(this).data('trait') || null) === v.trait); });
    if (scanGroups(v.res).length) $('#pp_scan').html(scanSvg(v.res, shown, W, v.qtl) + '<div class="ppv-cross"></div>');
    else $('#pp_scan').html(alertBox('info', 'This run did not save its genome scan (runs before 30 December 2026). Run the QTL mapping again to see it.'));
    $('#pp_qtl_table').html(v.traits.length ? qtlTableHtml(v.res, shown, v.qtl) : '');
    $('#pp_qtl_detail').html(v.qtl ? qtlDetailHtml(v.r, v.qtl, W) : '');
    if (rows((v.res.map || {}).groups).length) $('#pp_map_plot').html(mapSvg(v.res, null, W, v.qtl));
}

function chooseQtl(id) {
    const v = state.view, q = qtlList(v.res).find(x => x.id === id);
    if (!q) return;
    v.qtl = id;
    if (v.trait && v.trait !== q.trait) v.trait = q.trait;
    const inMap = $('.pp-qtabs .bb-tab.on').data('tab') === 'map';
    drawView();
    if (inMap) openQtab('qtl');
    const el = $('#pp_qtl_detail')[0];
    if (el && el.scrollIntoView) el.scrollIntoView({ behavior: window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches ? 'auto' : 'smooth', block: 'nearest' });
}

function openQtab(id) {
    $('.pp-qtabs .bb-tab').each(function() { const on = $(this).data('tab') === id; $(this).toggleClass('on', on).attr('aria-selected', on ? 'true' : 'false'); });
    $('.pp-qtab').hide().filter('[data-tab=' + id + ']').show();
    drawView();
}

function tip(e, html) {
    if (!html) { $('#pp_tip').hide(); return; }
    if (!$('#pp_tip').length) $('body').append('<div id="pp_tip"></div>');
    const t = $('#pp_tip').html(html).show(), w = t.outerWidth();
    t.css({ left: Math.max(4, Math.min(e.clientX + 14, window.innerWidth - w - 8)), top: Math.max(4, e.clientY - t.outerHeight() - 10) });
}

function viewEvents() {
    $(document).on('click', '.pp-qtabs .bb-tab', function() { openQtab($(this).data('tab')); });
    $(document).on('click', '#pp_q_traits .bb-seg', function() {
        const v = state.view;
        v.trait = $(this).data('trait') || null;
        const mine = qtlList(v.res).filter(q => !v.trait || q.trait === v.trait);
        if (!mine.some(q => q.id === v.qtl)) v.qtl = mine.length ? mine.reduce((b, x) => ((x.score || 0) > (b.score || 0) ? x : b)).id : null;
        drawView();
    });
    $(document).on('click', '.ppv-peak, .pp-qrow', function() { tip(); chooseQtl(String($(this).data('q'))); });
    $(document).on('keydown', '.ppv-peak, .pp-qrow', function(e) { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); chooseQtl(String($(this).data('q'))); } });
    $(document).on('click', '.pp-qgenes', function() { const id = $(this).data('region'); openQtab('gen'); showGenes(state.runId, id); const el = document.getElementById('pp_region_' + id); if (el && el.scrollIntoView) el.scrollIntoView({ block: 'center' }); });
    // the scan reads the position under the pointer, not only the line
    $(document).on('mousemove', '#pp_scan', function(e) {
        const v = state.view, box = this.getBoundingClientRect(), x = e.clientX - box.left + this.scrollLeft;
        const p = v && v.shown ? scanAt(v.res, v.shown, v.w, x, e.clientY - box.top) : null;
        if (!p) { tip(); $('#pp_scan .ppv-cross').hide(); return; }
        const pk = $(e.target).closest('.ppv-peak').data('q');
        const q = qtlList(v.res).find(y => (pk ? y.id === pk : y.trait === p.trait && y.group === p.group && y.lo !== null && p.cM >= y.lo && p.cM <= y.hi));
        const thr = thresholdOf(v.res, p.trait);
        $('#pp_scan .ppv-cross').css({ left: p.x, top: p.top, height: p.height }).show();
        tip(e, '<b>Linkage group ' + esc(p.group) + ', ' + fmt(p.cM, 1) + ' cM</b><br/>' + esc(scoreOf(v.res).label) + ' ' + fmt(p.value, 2) + (thr ? ' (threshold ' + fmt(thr.value, 1) + ')' : '')
            + (v.shown.length > 1 ? '<br/>' + esc(bareTrait(p.trait)) : '') + (q ? '<br/>' + q.id + ', peak at ' + fmt(q.pos, 1) + ' cM' : ''));
    });
    $(document).on('mouseleave', '#pp_scan', () => { tip(); $('#pp_scan .ppv-cross').hide(); });
    $(document).on('mousemove', '#pp_homologs [data-tip]', function(e) { tip(e, esc($(this).attr('data-tip'))); });
    $(document).on('mousemove', '#pp_map_plot .ppv-hit', function(e) {
        const g = rows(state.view.res.map.groups).find(x => String(x.group) === String($(this).data('group')));
        if (g) tip(e, '<b>Linkage group ' + esc(g.group) + '</b><br/>' + g.n_markers + ' markers, ' + fmt(g.length_cM, 1) + ' cM<br/>largest gap ' + fmt(g.max_gap_cM, 1) + ' cM');
    });
    $(document).on('mouseleave', '#pp_homologs [data-tip], #pp_map_plot .ppv-hit', () => tip());
    let timer = null;
    $(window).on('resize', () => { clearTimeout(timer); timer = setTimeout(drawView, 150); });
}

/** heritability, loci per trait (number of genes) and candidate regions */
function geneticsHtml(runId, res) {
    const h2 = rows(res.heritability);
    const loci = rows(res.loci);
    const reg = rows(res.regions);
    if (!h2.length && !loci.length && !reg.length) return '';
    let h = '<div class="bb-card"><h3>Genetic architecture</h3>';
    if (h2.length || loci.length) {
        const byT = {};
        h2.forEach(x => { byT[x.trait] = Object.assign(byT[x.trait] || {}, { h2: x }); });
        loci.forEach(x => { byT[x.trait] = Object.assign(byT[x.trait] || {}, { loci: x }); });
        h += '<p class="bb-help">Broad-sense heritability (H&sup2;) from the plots: accession random, trial fixed. Loci detected are a lower bound of the number of genes: small-effect genes stay below the threshold. "Explained" is the share of the trait variance captured by the detected loci'
            + (res.workflow === 'linkage_qtl' ? ' (QTLpoly QTL heritabilities when available, otherwise the R&sup2; of the peak markers together)' : ' (R&sup2; of the peak markers together)') + '.</p>'
            + '<div class="bb-table-wrap"><table class="bb-table"><thead><tr><th>Trait</th><th>H&sup2;</th><th>Plots / accessions</th><th>Loci detected</th><th>Explained</th><th>Genetic, not explained</th><th>Interpretation</th></tr></thead><tbody>'
            + Object.keys(byT).map(t => {
                const a = byT[t].h2 || {}, l = byT[t].loci || {};
                return '<tr><td>' + esc(t) + '</td><td>' + (a.H2 !== null && a.H2 !== undefined ? fmt(a.H2) : '<span class="pp-muted" title="' + esc(a.note) + '">n/a</span>') + '</td><td>' + esc((a.n_plots || '') + ' / ' + (a.n_accessions || ''))
                    + '</td><td>' + esc(l.loci_detected) + '</td><td>' + fmt(l.variance_explained) + '</td><td>' + fmt(l.unexplained_genetic) + '</td><td class="pp-muted">' + esc(l.interpretation) + '</td></tr>';
            }).join('') + '</tbody></table></div>'
            + '<div class="pp-plot-wrap"><button class="btn btn-default btn-xs pp-svg" data-name="heritability">SVG</button><div class="pp-plot">' + h2Chart(byT) + '</div></div>';
    }
    if (reg.length) {
        h += '<h4>Candidate regions</h4><p class="bb-help">Physical interval of each ' + (res.workflow === 'gwas' ? 'locus (significant markers &plusmn; ' + esc(res.window) + ' bp)' : 'QTL (support interval on the map)')
            + ' on the reference genome. <b>Genes</b> lists the annotated genes of the interval; <b>Markers</b> lists the protocol markers of the interval through BrAPI v2 /markerpositions.</p>'
            + '<div class="bb-table-wrap"><table class="bb-table"><thead><tr><th>Region</th><th>Trait</th><th>Chrom</th><th>Start</th><th>End</th><th>Peak marker</th><th>R&sup2; peak</th><th></th></tr></thead><tbody>'
            + reg.map(x => '<tr><td>' + esc(x.region) + '</td><td>' + esc(x.trait) + '</td><td>' + esc(x.chrom) + '</td><td>' + esc(x.start) + '</td><td>' + esc(x.end) + '</td><td>' + esc(x.peak_marker)
                + '</td><td>' + fmt(x.r2_peak) + '</td><td><button class="btn btn-default btn-xs pp-genes" data-region="' + esc(x.region) + '">Genes</button> '
                + '<button class="btn btn-default btn-xs pp-markers" data-chrom="' + esc(x.chrom) + '" data-start="' + esc(x.start) + '" data-end="' + esc(x.end) + '" data-region="' + esc(x.region) + '">Markers</button></td></tr>'
                + '<tr class="pp-region-detail" id="pp_region_' + esc(x.region) + '" style="display:none"><td colspan="8"></td></tr>').join('')
            + '</tbody></table></div>' + '<div class="pp-files">' + fileLink(runId, (res.files || {}).regions, 'Regions (CSV)') + '</div>';
    }
    return h + '</div>';
}

/** bars: heritability and the share explained by the detected loci, per trait */
function h2Chart(byT) {
    const traits = Object.keys(byT);
    if (!traits.length) return '';
    const W = 640, rowH = 34, L = 190, T = 24, H = T + rowH * traits.length + 30, X = v => L + (W - L - 20) * Math.max(0, Math.min(1, v || 0));
    let g = '<svg xmlns="' + SVGNS + '" width="' + W + '" height="' + H + '" viewBox="0 0 ' + W + ' ' + H + '">'
        + '<rect x="' + L + '" y="6" width="12" height="10" fill="#2b7a4b"/><text x="' + (L + 16) + '" y="15">H&#178; (heritability)</text>'
        + '<rect x="' + (L + 150) + '" y="6" width="12" height="10" fill="#d97706"/><text x="' + (L + 166) + '" y="15">explained by the loci detected</text>';
    traits.forEach((t, i) => {
        const a = (byT[t].h2 || {}).H2, e = (byT[t].loci || {}).variance_explained, y = T + i * rowH;
        g += '<text x="' + (L - 6) + '" y="' + (y + 18) + '" text-anchor="end">' + esc(t.replace(/\|.*$/, '').slice(0, 30)) + '</text>'
            + '<rect x="' + L + '" y="' + (y + 4) + '" width="' + (X(a) - L) + '" height="12" fill="#2b7a4b"><title>H2 ' + fmt(a) + '</title></rect>'
            + '<rect x="' + L + '" y="' + (y + 17) + '" width="' + (X(e) - L) + '" height="12" fill="#d97706"><title>explained ' + fmt(e) + '</title></rect>';
    });
    [0, 0.25, 0.5, 0.75, 1].forEach(v => {
        g += '<line x1="' + X(v) + '" x2="' + X(v) + '" y1="' + T + '" y2="' + (H - 24) + '" stroke="#e5e7eb"/><text x="' + X(v) + '" y="' + (H - 8) + '" text-anchor="middle">' + v + '</text>';
    });
    return g + '</svg>';
}

function showGenes(runId, region) {
    const cell = $('#pp_region_' + region).show().find('td');
    cell.html('<span class="bb-spin"></span> Looking up the genes...');
    get('/ajax/polyploid/candidates', { run_id: runId, region: region }).then(r => {
        const g = asList(r.genes);
        let h = r.note ? alertBox('info', esc(r.note)) : '';
        asList(r.errors).forEach(e => { h += alertBox('warning', esc(e)); });
        if (g.length) {
            h += '<p class="pp-muted">' + g.length + ' gene(s) from ' + esc(asList(r.sources).join(', ')) + ' on ' + esc(r.reference_genome || '') + '.'
                + (r.sgn ? ' Solanaceae species: <b>SGN</b> opens the gene, its loci and annotation on solgenomics.net.' : '') + '</p>'
                + '<table class="bb-table"><thead><tr><th>Gene</th><th>Position</th><th>Strand</th><th>Biotype</th><th>Description</th></tr></thead><tbody>'
                + g.slice(0, 300).map(x => '<tr><td>' + (x.url ? '<a href="' + esc(x.url) + '" target="_blank" rel="noopener">' + esc(x.name) + '</a>' : esc(x.name)) + (x.name !== x.id ? ' <span class="pp-muted">' + esc(x.id) + '</span>' : '')
                    + (x.local_url ? ' <a class="label label-default" href="' + esc(x.local_url) + '">here</a>' : '')
                    + (x.sgn_url ? ' <a class="label label-success" href="' + esc(x.sgn_url) + '" target="_blank" rel="noopener" title="Gene, locus and annotation on solgenomics.net">SGN</a>' : '')
                    + '</td><td>' + esc(x.chrom) + ':' + esc(x.start) + '-' + esc(x.end) + '</td><td>' + esc(x.strand) + '</td><td>' + esc(x.biotype) + '</td><td>' + esc(x.description) + '</td></tr>').join('')
                + '</tbody></table>';
        } else if (!r.note) {
            h += '<p class="pp-muted">No annotated gene in this interval.</p>';
        }
        cell.html(h);
    }).catch(e => cell.html(alertBox('danger', esc(e.message))));
}

/** markers of a region from this Breedbase's BrAPI v2 (genotyping protocol = map) */
function showMarkers(btn) {
    const region = $(btn).data('region');
    const cell = $('#pp_region_' + region).show().find('td');
    cell.html('<span class="bb-spin"></span> BrAPI /markerpositions...');
    const q = { linkageGroupName: String($(btn).data('chrom')), minPosition: $(btn).data('start'), maxPosition: $(btn).data('end'), pageSize: 1000 };
    if (state.protocolId) q.mapDbId = state.protocolId;
    $.ajax({ url: '/brapi/v2/markerpositions', data: q, dataType: 'json' }).done(r => {
        const d = asList(((r || {}).result || {}).data);
        cell.html(d.length ? '<p class="pp-muted">' + d.length + ' marker(s) from BrAPI v2 /markerpositions.</p><table class="bb-table"><thead><tr><th>Marker</th><th>Chrom</th><th>Position</th></tr></thead><tbody>'
            + d.slice(0, 500).map(x => '<tr><td>' + esc(x.variantName || x.variantDbId) + '</td><td>' + esc(x.linkageGroupName) + '</td><td>' + esc(x.position) + '</td></tr>').join('') + '</tbody></table>'
            : '<p class="pp-muted">BrAPI returned no marker for this interval.</p>');
    }).fail(x => cell.html(alertBox('warning', 'BrAPI /markerpositions failed (' + x.status + ').')));
}

/** figures drawn by the R packages (PNG), grouped, each opens full size */
function plotsHtml(runId, res) {
    const pl = asList(res.plots);
    if (!pl.length) return '';
    const groups = [];
    pl.forEach(p => { if (!groups.includes(p.group)) groups.push(p.group); });
    const src = (f, dl) => '/ajax/polyploid/file?run_id=' + encodeURIComponent(runId) + '&name=' + encodeURIComponent(f.replace(runId + '.', '')) + (dl ? '&download=1' : '');
    return '<div class="bb-card"><h3>Figures</h3><p class="bb-help">Drawn by the R packages themselves (MAPpoly, QTLpoly, polyqtlR, GWASpoly, updog), as in their tutorials. Click a figure to open it full size.</p>'
        + groups.map(g => '<h4>' + esc(g) + '</h4><div class="pp-gallery">' + pl.filter(p => p.group === g).map(p =>
            '<figure><a href="' + src(p.file) + '" target="_blank" rel="noopener"><img loading="lazy" src="' + src(p.file) + '" alt="' + esc(p.title) + '"/></a>'
            + '<figcaption>' + esc(p.title) + ' <a href="' + src(p.file, 1) + '" title="Download PNG"><span class="glyphicon glyphicon-download-alt"></span></a></figcaption></figure>').join('') + '</div>').join('')
        + '</div>';
}

/** SVG of an interactive chart as a file */
function downloadSvg(el, name) {
    const svg = ($(el).data('target') ? $($(el).data('target')) : $(el).closest('.pp-plot-wrap')).find('svg')[0];
    if (!svg) return;
    const clone = svg.cloneNode(true);
    clone.setAttribute('xmlns', SVGNS);
    const blob = new Blob(['<?xml version="1.0"?>\n' + clone.outerHTML], { type: 'image/svg+xml' });
    const a = document.createElement('a');
    a.href = URL.createObjectURL(blob);
    a.download = name + '.svg';
    a.click();
    setTimeout(() => URL.revokeObjectURL(a.href), 1000);
}

function qtlSettingsHtml(res) {
    const q = res.qtl_settings;
    if (!q) return '';
    const items = [['Search', q.strategy === 'stepwise' ? 'step by step' : 'REMIM'], ['Thresholds', q.threshold], ['Forward', q.sig_fwd + ', window ' + q.window_cM + ' cM, ' + q.rounds + (typeof q.rounds === 'number' ? ' round(s)' : '')],
        ['Backward / optimization', q.optimization ? 'yes, ' + q.sig_bwd : 'no'], ['Support interval', 'LOP drop ' + q.support_interval_LOP_drop],
        ['Polygenes', (q.polygenes_search ? 'in the search, ' : '') + 'final model: ' + q.polygenes_fit], ['Probabilities', q.probs]];
    return '<p class="pp-muted">' + items.map(i => '<b>' + esc(i[0]) + ':</b> ' + esc(i[1])).join(' &middot; ') + '</p>';
}

function genoReportHtml(res) {
    const s = res.samples || {};
    const un = asList(s.unmatched_samples);
    return un.length ? '<details><summary>' + un.length + ' sample(s) without genotypes</summary><p class="pp-muted">'
        + un.slice(0, 200).map(x => esc(x.name || x)).join(', ') + '</p></details>' : '';
}

function gwasHtml(runId, res) {
    const s = res.samples || {};
    const sc = res.scores || {};
    const traits = Object.keys(sc);
    const set = res.settings || {};
    let h = '<div class="bb-card"><h3>GWAS (GWASpoly)</h3><div class="bb-stats">' + stat(s.used, 'accessions') + stat(((res.filters || {}).markers_after_missing) || '', 'markers')
        + stat(res.n_significant || 0, 'significant hits') + '</div>'
        + '<p class="pp-muted">Models: ' + esc(asList(set.models).join(', ')) + ' - kinship: ' + esc(set.kinship) + ' - threshold: ' + esc(set.threshold) + ' (' + esc(set.level) + ') - phenotypes: ' + esc(set.pheno_summary) + '.</p>'
        + '<div class="form-inline pp-form-row"><label>Trait <select class="form-control" id="pp_gw_trait">' + traits.map(t => '<option>' + esc(t) + '</option>').join('') + '</select></label>'
        + '<label>Model <select class="form-control" id="pp_gw_model"></select></label></div>'
        + '<div class="pp-plot-wrap"><button class="btn btn-default btn-xs pp-svg" data-name="manhattan">SVG</button><div class="pp-plot" id="pp_manhattan"></div></div>'
        + '<div class="pp-plot-wrap"><button class="btn btn-default btn-xs pp-svg" data-name="qq">SVG</button><div class="pp-plot" id="pp_qq"></div></div>' + genoReportHtml(res);
    const sig = rows(res.significant);
    h += sig.length ? '<h4>Significant markers</h4><div class="bb-table-wrap"><table class="bb-table"><thead><tr><th>Trait</th><th>Model</th><th>Marker</th><th>Chrom</th><th>Position</th><th>-log10(p)</th><th>Effect</th><th>Threshold</th></tr></thead><tbody>'
        + sig.slice(0, 200).map(x => '<tr><td>' + esc(x.trait) + '</td><td>' + esc(x.model) + '</td><td>' + esc(x.marker) + '</td><td>' + esc(x.chrom) + '</td><td>' + esc(x.pos) + '</td><td>' + fmt(x.score) + '</td><td>' + fmt(x.effect, 3) + '</td><td>' + fmt(x.threshold) + '</td></tr>').join('')
        + '</tbody></table></div>' : alertBox('info', 'No marker passed the threshold.');
    h += '<div class="pp-files">' + fileLink(runId, (res.files || {}).gwas, 'All markers (CSV)') + fileLink(runId, (res.files || {}).qtl, 'Significant (CSV)') + fileLink(runId, (res.files || {}).kinship, 'Kinship matrix (CSV)') + '</div></div>';
    return h;
}

function drawGwas(res) {
    const sc = res.scores || {};
    const fillModels = () => {
        const t = $('#pp_gw_trait').val();
        $('#pp_gw_model').html(Object.keys(sc[t] || {}).map(m => '<option>' + esc(m) + '</option>').join(''));
    };
    const draw = () => {
        const t = $('#pp_gw_trait').val(), m = $('#pp_gw_model').val();
        const thr = ((res.thresholds || {})[t] || {})[m];
        manhattan('#pp_manhattan', res.markers, asList((sc[t] || {})[m]), thr);
        qqPlot('#pp_qq', asList((sc[t] || {})[m]));
    };
    $('#pp_gw_trait').off('change').on('change', () => { fillModels(); draw(); });
    $('#pp_gw_model').off('change').on('change', draw);
    fillModels();
    draw();
}

/** Manhattan plot: chromosomes side by side, positions scaled within each */
export function manhattan(sel, markers, scores, thr) {
    const chrom = asList(markers.chrom), pos = asList(markers.pos);
    const chroms = [...new Set(chrom)];
    const maxPos = {};
    chrom.forEach((c, i) => { maxPos[c] = Math.max(maxPos[c] || 0, Number(pos[i]) || 0); });
    const total = chroms.reduce((a, c) => a + (maxPos[c] || 1), 0) || 1;
    const offs = {};
    let o = 0;
    chroms.forEach(c => { offs[c] = o; o += maxPos[c] || 1; });
    const W = 860, H = 260, L = 45, B = 30, T = 10;
    const valid = scores.filter(s => s !== null && !isNaN(s));
    const ymax = Math.max.apply(null, valid.concat([thr || 0, 1])) * 1.08;
    const svg = svgEl('svg', { width: W, height: H });
    chroms.forEach((c, i) => {
        const tx = svgEl('text', { x: L + (W - L - 10) * (offs[c] + (maxPos[c] || 1) / 2) / total, y: H - 12, 'text-anchor': 'middle' });
        tx.textContent = c;
        svg.appendChild(tx);
    });
    scores.forEach((s, i) => {
        if (s === null || isNaN(s)) return;
        const ci = chroms.indexOf(chrom[i]);
        svg.appendChild(svgEl('circle', { cx: L + (W - L - 10) * (offs[chrom[i]] + (Number(pos[i]) || 0)) / total, cy: T + (H - T - B) * (1 - s / ymax), r: 1.8,
                                          fill: thr && s >= thr ? '#dc2626' : (ci % 2 ? '#2b7a4b' : '#86b89a') }));
    });
    if (thr) {
        const y = T + (H - T - B) * (1 - thr / ymax);
        svg.appendChild(svgEl('line', { x1: L, x2: W - 10, y1: y, y2: y, stroke: '#dc2626', 'stroke-dasharray': '4 3' }));
    }
    axisY(svg, L, T, H - B, ymax, '-log10(p)');
    $(sel).empty().append(svg);
}

/** QQ plot of -log10(p) against the uniform expectation */
export function qqPlot(sel, scores) {
    const obs = scores.filter(s => s !== null && !isNaN(s)).sort((a, b) => b - a);
    const n = obs.length;
    if (!n) { $(sel).empty(); return; }
    const exp = obs.map((s, i) => -Math.log10((i + 0.5) / n));
    const S = 260, L = 45, B = 30, T = 10;
    const m = Math.max(obs[0], exp[0]) * 1.05;
    const svg = svgEl('svg', { width: S + 20, height: S });
    svg.appendChild(svgEl('line', { x1: L, y1: S - B, x2: L + (S - L - 10), y2: T, stroke: '#9ca3af', 'stroke-dasharray': '4 3' }));
    const step = Math.max(1, Math.floor(n / 3000));
    for (let i = 0; i < n; i += (i < 200 ? 1 : step)) {
        svg.appendChild(svgEl('circle', { cx: L + (S - L - 10) * exp[i] / m, cy: T + (S - T - B) * (1 - obs[i] / m), r: 1.8, fill: '#2b7a4b' }));
    }
    axisY(svg, L, T, S - B, m, 'observed');
    const tx = svgEl('text', { x: L + (S - L) / 2, y: S - 6, 'text-anchor': 'middle' });
    tx.textContent = 'expected -log10(p)';
    svg.appendChild(tx);
    $(sel).empty().append(svg);
}

function axisY(svg, L, T, Y1, ymax, label) {
    svg.appendChild(svgEl('line', { x1: L, x2: L, y1: T, y2: Y1, stroke: '#9ca3af' }));
    for (let k = 0; k <= 4; k++) {
        const v = ymax * k / 4, y = Y1 - (Y1 - T) * k / 4;
        const t = svgEl('text', { x: L - 4, y: y + 3, 'text-anchor': 'end' });
        t.textContent = v.toFixed(1);
        svg.appendChild(t);
    }
    const lab = svgEl('text', { x: 10, y: (T + Y1) / 2, transform: 'rotate(-90 10 ' + ((T + Y1) / 2) + ')', 'text-anchor': 'middle' });
    lab.textContent = label;
    svg.appendChild(lab);
}

function svgEl(name, attrs) {
    const e = document.createElementNS(SVGNS, name);
    Object.keys(attrs || {}).forEach(k => e.setAttribute(k, attrs[k]));
    return e;
}

function dosageHtml(runId, res) {
    const s = res.summary || {};
    const dc = s.dosage_counts || {};
    return '<div class="bb-card"><h3>' + esc(WF_LABEL[res.workflow] || 'Dosage calling') + '</h3><div class="bb-stats">' + stat(s.n_markers, 'markers') + stat(s.n_samples, 'samples')
        + stat(fmt(100 * (s.call_rate || 0), 1) + '%', 'call rate') + stat(s.markers_called_90, 'markers called in 90%+') + '</div>'
        + '<p class="pp-muted">Dosages (count of the ALT allele): ' + Object.keys(dc).map(k => k + ': ' + dc[k]).join(', ') + '.</p>'
        + (res.positions ? '<p class="pp-muted">Positions from the genotyping protocol: ' + esc(res.positions.matched) + ' marker(s) matched, ' + esc(res.positions.not_matched) + ' not found.</p>' : '')
        + '<div class="pp-files">' + fileLink(runId, (res.files || {}).vcf, 'VCF (GT 0/0/1/1 + DS)') + fileLink(runId, (res.files || {}).dosage, 'Dosage matrix (CSV)') + '</div></div>'
        + '<div class="bb-card"><h3>Load into Breedbase</h3>'
        + '<p class="bb-help">The calls go through the standard genotype loader (the same as Manage &gt; Genotyping Projects &gt; Upload): a genotyping project and a protocol, new or existing. GT keeps every allele (<code>0/0/1/1</code>), so the protocol is then available to the linkage and GWAS workflows. Sample names must be accessions of the database.</p>'
        + '<div id="pp_load"><button class="btn btn-primary" id="pp_load_open" data-run="' + esc(runId) + '"><span class="glyphicon glyphicon-cloud-upload"></span> Load these genotypes</button><div id="pp_load_msg"></div></div></div>';
}

// ---------------------------------------------------------------------------
// VCF loading: the Upload Genotypes wizard of Breedbase
// (upload_genotyping_data_dialogs.mas), with its project and protocol steps
// ---------------------------------------------------------------------------
const WIZARD = '#upload_genotypes_dialog';

/** the wizard at its first step, for a VCF; it is used several times without leaving the page */
function resetWizard() {
    const form = $('#upload_genotypes_form');
    form[0].reset();
    $('#upload_genotype_project_id, #upload_genotype_protocol_id').val('');
    form.find('input[name=upload_genotyping_data_project_select], input[name=upload_genotyping_data_protocol_select]').prop('checked', false);
    $('#upload_genotyping_data_project_details, #upload_genotype_data_protocol_details, #upload_genotypes_missing_stocks_div, #upload_genotypes_missing_marker_div,'
        + '#upload_genotypes_mismatched_marker_div, #upload_genotypes_errors_div, #upload_genotypes_warnings_div').hide();
    $('#upload_genotypes_errors_div, #upload_genotypes_warnings_html, #upload_genotypes_add_missing_stocks_html, #upload_genotypes_add_missing_marker_html, #upload_genotype_submit_complete').empty();
    $('#file_check_button').show();
    $('#genotyping_data_upload_next').hide().prop('disabled', true);
    $('#upload_genotypes_workflow').find('.workflow-prog > li, .workflow-content > li').removeClass('workflow-complete workflow-pending workflow-skipped');
    window.Workflow.focus('#upload_genotypes_workflow', 0);
    window.Workflow.check_complete('#upload_genotypes_workflow');
    $('#genotype_data_type_select').val('vcf').trigger('change');
    // the usual case here; tissue samples can still be chosen
    form.find('input[name=upload_genotype_vcf_observation_type][value=accession]').prop('checked', true);
}

/** opts: { msg: selector for messages, file, projectName, defaults } (file and names of called dosages) */
function openVcfWizard(opts) {
    if (!$(WIZARD).length) { $(opts.msg).html(alertBox('warning', 'Loading genotypes needs a submitter or curator account.')); return; }
    state.wizard = opts;
    $(opts.msg).html(opts.warning ? alertBox('warning', opts.warning) : '');
    resetWizard();
    if (opts.file) {
        const dt = new DataTransfer();
        dt.items.add(opts.file);
        $('#upload_genotype_vcf_file_input')[0].files = dt.files;
    }
    $(WIZARD).modal('show');
}

/** called dosages of a run: the wizard with their VCF already chosen */
function loadCalledDosages(runId) {
    const msg = '#pp_load_msg';
    $(msg).html('<span class="bb-spin"></span> Reading the called dosages...');
    const name = runId + '.calls.vcf';
    Promise.all([
        get('/ajax/polyploid/call_defaults', { run_id: runId }),
        fetch('/ajax/polyploid/file?run_id=' + encodeURIComponent(runId) + '&name=calls.vcf', { credentials: 'same-origin' })
            .then(r => { if (!r.ok) throw new Error('The called dosages could not be read (' + r.status + ').'); return r.blob(); })
    ]).then(([d, blob]) => openVcfWizard({ msg: msg, file: new File([blob], name, { type: 'text/plain' }), defaults: d.defaults || {}, projectName: 'Polyploid dosage calls ' + runId.slice(3, 11),
        warning: (d.defaults || {}).has_positions ? '' : 'These calls have no marker positions (chromosome 0 and the row number). Load them only if positions are not needed, or call them again with the marker positions of a protocol.' }))
        .catch(e => $(msg).html(alertBox('danger', esc(e.message))));
}

/** names proposed when a new project or protocol is made for called dosages */
function proposeNames(kind) {
    const w = state.wizard || {}, d = w.defaults;
    const fill = (id, v) => { if (v && !$(id).val()) $(id).val(v); };
    if (!d) return;
    if (kind === 'project') {
        fill('#upload_genotype_vcf_project_name', w.projectName);
        fill('#upload_genotype_vcf_project_description', d.protocol_description);
    } else {
        fill('#upload_genotype_vcf_protocol_name', d.protocol_name);
        fill('#upload_genotype_vcf_reference_genome_name', d.reference_genome);
        fill('#upload_genotypes_species_name_input', d.species);
        fill('#upload_genotypes_protocol_description_input', d.protocol_description);
    }
}

/** read counts declared in the header of a VCF: AD, or RA and AO */
export function hasReadCounts(header) {
    const f = id => new RegExp('^##FORMAT=<ID=' + id + '[,>]', 'm').test(header);
    return f('AD') || (f('RA') && f('AO'));
}

/** the wizard was closed: after a load, its protocol is chosen in the page */
function wizardClosed() {
    const w = state.wizard;
    if (!w) return;
    state.wizard = null;
    const stored = $('#upload_genotype_submit_complete').children().length > 0;
    const id = $('#upload_genotype_protocol_id').val(), name = $('#upload_genotype_vcf_protocol_name').val().trim();
    const file = $('#upload_genotype_vcf_file_input')[0].files[0];
    Promise.all([loadProtocols(), stored && file ? file.slice(0, 4194304).text() : '']).then(([, header]) => {
        if (!stored) return;
        const made = state.protocols.filter(p => id ? String(p.protocol_id) === String(id) : p.name === name).sort((a, b) => b.protocol_id - a.protocol_id)[0];
        if (!made) { $(w.msg).html(alertBox('success', 'The VCF is stored. Choose its protocol in the list.')); return; }
        let note = '';
        if (!w.defaults) {
            const counts = hasReadCounts(header);
            const dosage = state.wf === 'dosage';
            const seg = dosage ? '#pp_d_source' : '#pp_geno_from';
            $(seg + ' .bb-seg').removeClass('on');
            $(seg + ' .bb-seg[data-v=' + (dosage ? 'protocol' : counts ? 'counts' : 'calls') + ']').addClass('on');
            $(dosage ? '#pp_d_counts_protocol' : '#pp_protocol').val(String(made.protocol_id)).trigger('change');
            note = ' It is chosen here.' + (dosage && !counts ? ' It has no read counts (AD, or RA and AO): updog cannot call dosages from it.' : '');
            refreshOptionCards(); renderSummary();
        }
        $(w.msg).html(alertBox('success', 'Stored in the genotyping protocol <b>' + esc(made.name) + '</b> (' + esc(made.n_markers) + ' markers).' + note));
    });
}

/** TubAR: choose the trait of each measurement, then store the plot values */
const TUBAR_TRAITS_KEY = 'pp_tubar_traits';
const TUBAR_COLUMNS = [
    ['bbox.height', 'Tuber length (longest side of the minimal box)', 'pixels'], ['bbox.width', 'Tuber width (shortest side of the minimal box)', 'pixels'],
    ['lw_ratio', 'Length / width ratio', 'ratio'], ['max.length', 'Longest distance across the outline', 'pixels'],
    ['perim', 'Perimeter', 'pixels'], ['convex.perim', 'Perimeter of the convex hull', 'pixels'], ['area', 'Area', 'pixels\u00b2'],
    ['chull.area', 'Area of the convex hull', 'pixels\u00b2'], ['roundness', 'Roundness', '0-1'], ['compactness', 'Compactness', '0-1'],
    ['redness', 'Skin redness (a*)', 'CIELAB a*'], ['lightness', 'Skin lightness (L*)', 'CIELAB L*'], ['skinning', 'Skinning', 'fraction']
];
function rememberedTraits() {
    try { return JSON.parse(window.localStorage.getItem(TUBAR_TRAITS_KEY) || '{}'); } catch (e) { return {}; }
}
function renderAutosaveTable() {
    if ($('#pp_t_autosave_table .pp-t-auto').length) return;
    const rem = rememberedTraits();
    $('#pp_t_autosave_table').html('<div class="bb-table-wrap"><table class="bb-table"><thead><tr><th>TubAR measurement</th><th>Unit</th><th>Breedbase trait</th></tr></thead><tbody>'
        + TUBAR_COLUMNS.map(c => '<tr><td>' + esc(c[1]) + ' <code class="pp-muted">' + esc(c[0]) + '</code></td><td>' + esc(c[2]) + '</td>'
            + '<td><input class="form-control input-sm pp-t-trait pp-t-auto" data-col="' + esc(c[0]) + '" list="pp_t_trait_list" placeholder="type to search, e.g. tuber length" autocomplete="off" size="44" value="' + esc(rem[c[0]] || '') + '" /></td></tr>').join('')
        + '</tbody></table></div><datalist id="pp_t_trait_list"></datalist>');
}
/** traits chosen before the run: { column: 'name|DB:acc' } */
function autosaveMapping() {
    const m = {};
    $('.pp-t-auto').each(function() { const v = $(this).val().trim(); if (v) m[$(this).data('col')] = v; });
    return m;
}
function loadTubarSave(runId) {
    const box = $('#pp_tubar_save');
    get('/ajax/polyploid/tubar_traits', { run_id: runId }).then(r => {
        let remembered = {};
        try { remembered = JSON.parse(window.localStorage.getItem(TUBAR_TRAITS_KEY) || '{}'); } catch (e) { remembered = {}; }
        const st = r.stored;
        let h = '<h3>Save the traits in Breedbase</h3>'
            + '<p class="bb-help">Choose the trait of each measurement you want to keep: a variable of the trait ontology (' + esc(asList(r.ontologies).join(', ')) + ') or a post-composed trait. '
            + 'Measurements left empty are not saved. The values go to the ' + r.n_plots + ' plots of the run, like a phenotype upload, and then come with the trials in datasets, for GWAS or QTL here.</p>'
            + '<p class="pp-muted"><b>Units:</b> sizes are in <b>pixels</b> of the photo; they compare only between photos taken at the same camera height and zoom. Choose traits whose scale fits (pixels, or a ratio / index for length/width, roundness, compactness).</p>'
            + '<p><a class="btn btn-default btn-sm" href="/tools/compose" target="_blank"><span class="glyphicon glyphicon-plus"></span> Create a post-composed trait</a> '
            + '<a class="btn btn-link btn-sm" href="/search/traits" target="_blank">Search the traits</a> <span class="pp-muted">Created a trait in another tab? Type its name below.</span></p>';
        const ar = r.auto_result;
        if (r.auto_save && ar && ar.error) h += alertBox('danger', '<b>The automatic save did not work</b> (' + esc(ar.finished || '') + '):<pre class="pp-pre">' + esc(ar.error) + '</pre>Fix the traits below and save again.');
        else if (r.auto_save && !ar) h += alertBox('info', 'The values will be saved automatically at the end of the job.');
        if (st) h += alertBox('success', (st.automatic ? 'Saved automatically' : 'Saved') + ' on ' + esc(st.date) + ': ' + st.n_values + ' values of ' + st.n_plots + ' plots ('
            + Object.keys(st.mapping || {}).map(k => esc(k) + ' &rarr; ' + esc(st.mapping[k])).join('; ') + ').' + existingMsg(st));
        h += '<div class="bb-table-wrap"><table class="bb-table"><thead><tr><th>TubAR measurement</th><th>Unit</th><th>Plots with a value</th><th>Breedbase trait</th></tr></thead><tbody>'
            + asList(r.columns).map(x => '<tr><td>' + esc(x.label) + ' <code class="pp-muted">' + esc(x.column) + '</code></td><td>' + esc(x.unit || '') + '</td><td>' + x.n_values + '</td>'
                + '<td><input class="form-control input-sm pp-t-trait" data-col="' + esc(x.column) + '" list="pp_t_trait_list" placeholder="type to search, e.g. tuber length" autocomplete="off" size="44" value="'
                + esc((st && st.mapping && st.mapping[x.column]) || (r.auto_save && r.auto_save.mapping && r.auto_save.mapping[x.column]) || remembered[x.column] || '') + '" /></td></tr>').join('')
            + '</tbody></table></div><datalist id="pp_t_trait_list"></datalist>';
        if (!r.can_store) {
            h += alertBox('info', 'Saving phenotypes needs a submitter or curator account: download the phenotype file instead, with the trait names as column headers.');
        } else {
            h += '<p class="pp-muted">Values already stored for a plot and trait are kept and the new value is skipped (traits measured once); only a curator can replace them.</p>'
                + (r.can_overwrite ? '<div class="checkbox"><label><input type="checkbox" id="pp_t_overwrite" /> Replace values already stored for these plots and traits (curator)</label></div>' : '')
                + '<button class="btn btn-primary" id="pp_t_store" data-run="' + esc(runId) + '"><span class="glyphicon glyphicon-floppy-disk"></span> Save the chosen traits</button> <span id="pp_t_store_msg"></span>';
        }
        box.html(h);
    }).catch(e => box.html(alertBox('warning', esc(e.message))));
}

let traitTimer = null;
function suggestTraits(term) {
    clearTimeout(traitTimer);
    if (!term || term.length < 2 || term.indexOf('|') >= 0) return;
    traitTimer = setTimeout(() => get('/ajax/polyploid/trait_search', { term: term }).then(r =>
        $('#pp_t_trait_list').html(asList(r.traits).map(t => '<option value="' + esc(t.trait) + '">' + (t.composed ? 'post-composed' : esc(t.db)) + '</option>').join(''))), 250);
}

function existingMsg(r) {
    if (!r || !r.n_existing) return '';
    return ' ' + r.n_existing + ' plot/trait value(s) were already stored: ' + (r.existing === 'replaced' ? 'replaced by the new values.' : 'kept (the new values were skipped).');
}

function tubarHtml(runId, res) {
    const t = rows(res.table);
    const cols = t.length ? Object.keys(t[0]) : [];
    return '<div class="bb-card"><h3>Tuber traits (TubAR)</h3><div class="bb-stats">' + stat(res.n_images, 'photos') + stat(res.n_units || '', 'plots') + stat(res.combine === 'mean' ? 'photos averaged' : 'tubers pooled', 'several photos of a plot') + stat(asList(res.traits).length, 'traits') + '</div>'
        + '<p>The phenotype file has one row per plot (<code>observationunit_name</code>, the plot names of Breedbase; several photos of a plot are averaged) and one column per trait: rename the columns to the trait names of your ontology and load it with <a href="/breeders/phenotyping">Manage &gt; Phenotyping</a>. The traits then come with the trials in a dataset, for GWAS or QTL here like any other trait.</p>'
        + (t.length ? '<div class="bb-table-wrap"><table class="bb-table"><thead><tr>' + cols.map(c => '<th>' + esc(c) + '</th>').join('') + '</tr></thead><tbody>'
            + t.slice(0, 100).map(r => '<tr>' + cols.map(c => '<td>' + esc(typeof r[c] === 'number' ? fmt(r[c], 3) : r[c]) + '</td>').join('') + '</tr>').join('') + '</tbody></table></div>' : '')
        + '<div class="pp-files">' + fileLink(runId, (res.files || {}).phenotypes, 'Phenotype upload file (CSV)') + fileLink(runId, (res.files || {}).plots, 'Per plot with photo and tuber counts (CSV)') + fileLink(runId, (res.files || {}).tubar, 'Per photo (CSV)') + fileLink(runId, (res.files || {}).objects, 'Per tuber (CSV)') + '</div></div><div class="bb-card" id="pp_tubar_save"><span class="bb-spin"></span> Loading the measurements...</div>';
}

// ---------------------------------------------------------------------------
// runs and engines
// ---------------------------------------------------------------------------

function loadRuns() {
    return get('/ajax/polyploid/runs').then(r => {
        const runs = asList(r.runs);
        const active = runs.filter(x => x.state === 'running').length;
        $('#pp_runs_badge').text(active ? active + ' running' : '');
        $('#pp_recent').html(runs.length ? runs.slice(0, 6).map(x => '<div class="pp-run-row" data-run="' + esc(x.run_id) + '">' + pill(x.state) + ' <a href="#">' + esc(x.name) + '</a><div class="pp-muted">' + esc(x.created) + '</div></div>').join('') : '<span class="pp-muted">None yet.</span>');
        $('#pp_runs_list').html(runs.length ? '<table class="bb-table"><thead><tr><th>Run</th><th>Workflow</th><th>Started</th><th>State</th></tr></thead><tbody>'
            + runs.map(x => '<tr class="pp-run-row" data-run="' + esc(x.run_id) + '"><td><a href="#">' + esc(x.name) + '</a></td><td>' + esc(WF_LABEL[x.workflow] || x.workflow) + '</td><td>' + esc(x.created) + '</td><td>' + pill(x.state) + '</td></tr>').join('')
            + '</tbody></table>' : '<p class="pp-muted">No runs yet.</p>');
    }).catch(() => {});
}

function loadEngines() {
    return get('/ajax/polyploid/engines').then(r => {
        const p = asList(r.packages);
        p.forEach(x => { state.packages[x.name] = x.version; });
        $('#pp_engines_list').html('<table class="bb-table">' + p.map(x => '<tr><td><b>' + esc(x.name) + '</b><div class="pp-muted">' + esc(x.label) + '</div></td><td>'
            + (x.version ? '<span class="bb-pill bb-pill-ok">' + esc(x.version) + '</span>' : '<span class="bb-pill bb-pill-bad">not installed</span>') + '</td></tr>').join('') + '</table>');
        // options whose engine is missing cannot be chosen
        const dis = (sel, pkg) => { if (!state.packages[pkg]) $(sel).prop('disabled', true).closest('.bb-option').addClass('disabled').attr('title', pkg + ' is not installed on this server'); };
        dis('input[name=pp_qtl_engine][value=qtlpoly]', 'qtlpoly');
        dis('input[name=pp_qtl_engine][value=polyqtlR]', 'polyqtlR');
        dis('input[name=pp_g_kinship][value=agh]', 'AGHmatrix');
        dis('input[name=pp_dosage_engine][value=updog]', 'updog');
        dis('input[name=pp_dosage_engine][value=fitpoly]', 'fitPoly');
        dis('input[name=pp_dosage_engine][value=clustercall]', 'ClusterCall');
    }).catch(() => {});
}

// ---------------------------------------------------------------------------
// init
// ---------------------------------------------------------------------------

export function init() {
    const app = $('#pp-app');
    loadEngines();
    loadProtocols();
    loadRuns();
    get_select_box('datasets', 'pp_dataset_select', {
        checkbox_name: 'pp_dataset_checkbox',
        after_load: () => {
            const id = app.data('dataset-id');
            if (id) { $('input[name=pp_dataset_checkbox][value=' + id + ']').prop('checked', true); loadDataset(); }
        }
    });

    $(document).on('click', '.pp-next', function() { goTo($(this).data('goto')); });
    $('#pp_stepper').on('click', 'li', function() { if (state.wf || $(this).data('step') === 1) goTo($(this).data('step')); });
    $(document).on('click', '[data-wf]', function() { if ($(this).data('ploidy')) $('#pp_x_ploidy').val(String($(this).data('ploidy'))); setWorkflow($(this).data('wf')); if ($(this).closest('.pp-bridge').length || $(this).data('go')) goTo(2); });
    $(document).on('change', 'input[name=pp_r_map]', function() { $(this).closest('.bb-option').toggleClass('on', this.checked); renderSummary(); });
    $(document).on('change', '#pp_r_protocol, #pp_r_combine_name', renderSummary);
    $(document).on('click', '#pp_r_source .bb-seg', function() {
        $('#pp_r_source .bb-seg').removeClass('on'); $(this).addClass('on'); refreshOptionCards(); renderSummary();
    });
    $(document).on('change', 'input[name=pp_r_entry]', function() { state.refEntry = this.value; renderCatalogue(); });
    $(document).on('change', '#pp_r_file, #pp_r_name, #pp_r_species_in, #pp_r_ploidy, #pp_m_refmap', renderSummary);
    $(document).on('click', '#pp_r_save', function() {
        const btn = $(this).prop('disabled', true);
        $('#pp_r_save_msg').html('<span class="bb-spin"></span> Storing...');
        post('/ajax/polyploid/save_reference_map', { run_id: btn.data('run'), name: $('#pp_r_save_name').val(), description: $('#pp_r_save_desc').val() }).then(r => {
            state.maps = null;
            state.catalogue = null;
            state.refMapWanted = r.map_id;
            $('#pp_r_save_box').html(alertBox('success', (r.already ? 'Already stored' : 'Stored') + ' as <b>' + esc(r.name) + '</b>' + (r.n_markers ? ' (' + r.n_markers + ' markers in ' + r.n_groups + ' groups' + (r.new_markers ? ', ' + r.new_markers + ' new marker names' : '') + ')' : '')
                + ': <a href="/cview/map.pl?map_id=' + r.map_id + '" target="_blank">open it in the map viewer</a>.')
                + '<button class="btn btn-default btn-sm" id="pp_r_use" data-id="' + r.map_id + '"><span class="glyphicon glyphicon-random"></span> Build a linkage map ordered by it</button>');
        }).catch(e => { $('#pp_r_save_msg').html(alertBox('danger', esc(e.message))); btn.prop('disabled', false); });
    });
    $(document).on('click', '#pp_r_use', function() {
        state.refMapWanted = $(this).data('id');
        if (window.history && window.history.replaceState) window.history.replaceState(null, '', '/tools/polyploid');
        setWorkflow('linkage_qtl');
        $('input[name=pp_grouping][value=reference]').prop('checked', true);
        loadStoredMaps();
        refreshOptionCards();
        goTo(2);
    });
    $(document).on('change', '#pp_x_list, #pp_x_ploidy, #pp_x_protocol, #pp_x_n, #pp_h_list, #pp_h_inducers, #pp_h_protocol, #pp_h_n', () => { refreshOptionCards(); renderSummary(); });
    $(document).on('change', '#pp_s_list, #pp_s_inducers, #pp_s_protocol, #pp_s_protocol4, #pp_s_sli, #pp_s_targets, #pp_s_max', () => { renderDatasetAsk(); renderSummary(); });
    $(document).on('click', '#pp_dataset_ask button, #pp_dataset_close', function() {
        state.datasetAsked = Object.assign({}, state.datasetAsked, { [state.wf]: this.id !== 'pp_dataset_close' });
        renderDatasetAsk(); renderSummary();
    });
    $(document).on('change', '.pp-dh-cb', countSelected);
    $(document).on('click', '#pp_dh_save', saveSelected);
    catEvents();
    $('#pp_family_search').on('click', searchFamilies);
    $('#pp_family_q').on('keydown', e => { if (e.key === 'Enter') searchFamilies(); });
    $('#pp_family_results').on('click', '.pp-family', function() { chooseFamily($(this).data('id')); });
    $('#pp_dataset_select').on('change', 'input[name=pp_dataset_checkbox]', function() {
        if ($(this).is(':checked')) $('input[name=pp_dataset_checkbox]').not(this).prop('checked', false);
        loadDataset();
    });
    $('#pp_protocol').on('change', protocolInfo);
    $('#pp_ploidy').on('change', renderSummary);
    $('#pp_traits').on('change', '.pp-trait-cb', function() {
        const t = state.traits.find(x => x.name === this.value);
        if (t) t.on = this.checked;
        $(this).closest('.pp-trait').toggleClass('on', this.checked);
        renderSummary();
    });
    $('#pp_trait_filter').on('click', '.bb-seg', function() {
        $('#pp_trait_filter .bb-seg').removeClass('on');
        $(this).addClass('on');
        state.traitFilter = $(this).data('src');
        renderTraits();
    });
    $('#pp_pheno_summary').on('click', '.bb-seg', function() { $('#pp_pheno_summary .bb-seg').removeClass('on'); $(this).addClass('on'); });
    $(document).on('change', '.pp-app input[type=radio], .pp-app input[type=file]', () => { refreshOptionCards(); renderSummary(); });
    $('#pp_run').on('click', startRun);
    $('#pp_new').on('click', () => { clearTimeout(state.poll); clearInterval(state.clock); state.runId = null; window.history.replaceState(null, '', '/tools/polyploid'); goTo(1); });
    $('#pp_open_runs').on('click', () => { loadRuns(); $('#pp_runs_modal').modal('show'); });
    $('#pp_open_engines').on('click', () => $('#pp_engines_modal').modal('show'));
    $(document).on('click', '#pp_t_source .bb-seg', function() {
        $('#pp_t_source .bb-seg').removeClass('on'); $(this).addClass('on');
        $('.pp-t-src-list').toggle(tubarSource() === 'list'); $('.pp-t-src-dataset').toggle(tubarSource() === 'dataset');
        previewTubar();
    });
    $(document).on('change', '#pp_t_list, #pp_t_dataset', previewTubar);
    $(document).on('change', '.pp-t-photo', function() {
        state.tubarExcluded = state.tubarExcluded || {};
        if (this.checked) delete state.tubarExcluded[this.value]; else state.tubarExcluded[this.value] = 1;
        $(this).closest('.pp-tph').toggleClass('on', this.checked).toggleClass('off', !this.checked);
        renderTubarPhotos();
    });
    $(document).on('click', '.pp-t-pick', function() { pickTubar($(this).data('v')); });
    $(document).on('change', '#pp_t_autosave', function() {
        if (this.checked) renderAutosaveTable();
        $('.pp-t-autosave-opts').toggle(this.checked);
        $('.pp-t-overwrite-row').toggle(!!(state.tubar && state.tubar.overwrite && state.tubar.overwrite.allowed));
        renderSummary();
    });
    $(document).on('change', '.pp-t-auto, #pp_t_autosave_overwrite', renderSummary);
    $(document).on('input', '.pp-t-trait', function() { suggestTraits($(this).val()); });
    $(document).on('click', '#pp_t_store', function() {
        const btn = $(this);
        const mapping = {};
        $('.pp-t-trait').each(function() { const v = $(this).val().trim(); if (v) mapping[$(this).data('col')] = v; });
        if (!Object.keys(mapping).length) { $('#pp_t_store_msg').html(alertBox('warning', 'Choose the trait of at least one measurement.')); return; }
        const bad = Object.keys(mapping).filter(k => !/\S\|\S+:\S+/.test(mapping[k]));
        if (bad.length) { $('#pp_t_store_msg').html(alertBox('warning', 'Pick the trait from the suggestions (name|ONTOLOGY:id) for: ' + esc(bad.join(', ')))); return; }
        try { window.localStorage.setItem(TUBAR_TRAITS_KEY, JSON.stringify(mapping)); } catch (e) { /* private mode */ }
        btn.prop('disabled', true);
        $('#pp_t_store_msg').html('<span class="bb-spin"></span> Checking and saving the values...');
        post('/ajax/polyploid/tubar_store', { run_id: btn.data('run'), mapping: JSON.stringify(mapping), overwrite: $('#pp_t_overwrite').is(':checked') ? 1 : 0 }).then(r => {
            $('#pp_t_store_msg').html(alertBox('success', r.n_values + ' values saved for ' + r.n_plots + ' plots.' + existingMsg(r)));
        }).catch(e => {
            btn.prop('disabled', false);
            $('#pp_t_store_msg').html(alertBox('danger', '<pre class="pp-pre">' + esc(e.message) + '</pre>'));
        });
    });
    $(document).on('change', 'input[name=pp_t_combine]', function() { refreshOptionCards(); renderSummary(); });
    $(document).on('change', '#pp_t_tag', previewTubar);
    $(document).on('click', '.pp-t-usetag', function(e) { e.preventDefault(); $('#pp_t_tag').val($(this).data('tag')); previewTubar(); });
    $(document).on('change', '#pp_popcheck', function() { $('.pp-popcheck-opts').toggle(this.checked); renderSummary(); });
    $(document).on('click', '#pp_map_source .bb-seg', function() {
        state.mapSourceTouched = true;
        $('#pp_map_source .bb-seg').removeClass('on'); $(this).addClass('on');
        if (mapSource() === 'stored') loadStoredMaps();
        if (mapSource() === 'reference') loadStoredMaps();
        if (mapSource() === 'new' && $('input[name=pp_grouping]:checked').val() === 'reference') $('input[name=pp_grouping][value=chromosome]').prop('checked', true);
        refreshOptionCards(); renderSummary();
    });
    $(document).on('click', '#pp_geno_from .bb-seg', function() {
        $('#pp_geno_from .bb-seg').removeClass('on'); $(this).addClass('on'); refreshOptionCards(); renderSummary();
    });
    $(document).on('change', 'input[name=pp_ref_map]', function() {
        $('#pp_m_refmap').val(this.value);
        $('input[name=pp_grouping][value=reference]').prop('checked', true);
        renderRefPick(); refreshOptionCards(); renderSummary();
    });
    $(document).on('change', 'input[name=pp_stored_map]', function() { state.storedMap = Number(this.value); renderSummary(); });
    $(document).on('click', '.pp-del-map', function() {
        const id = $(this).data('id');
        const m = (state.maps || []).find(x => x.map_id === id) || {};
        if (!window.confirm('Delete the stored map "' + (m.name || id) + '"? Runs that used it keep their results.')) return;
        post('/ajax/polyploid/delete_map', { map_id: id }).then(() => loadStoredMaps()).catch(e => window.alert(e.message));
    });
    // stop a run: asked once more in place, because its work is lost
    $(document).on('click', '#pp_stop', () => {
        $('#pp_run_stop').html('<span class="pp-stop-q">Stop this run? Its work so far is lost.</span> <button type="button" class="btn btn-danger btn-sm" id="pp_stop_yes">Stop run</button> '
            + '<button type="button" class="btn btn-default btn-sm" id="pp_stop_no">Keep running</button>');
        $('#pp_stop_no').trigger('focus');
    });
    $(document).on('click', '#pp_stop_no', () => { $('#pp_run_stop').html(STOP_BTN); });
    $(document).on('click', '#pp_stop_yes', () => {
        const runId = state.runId;
        $('#pp_run_stop').html('<span class="bb-spin"></span> Stopping...');
        post('/ajax/polyploid/stop', { run_id: runId }).then(() => {
            if (runId === state.runId) pollStatus();
            loadRuns();
        }).catch(e => {
            if (runId !== state.runId) return;
            $('#pp_run_stop').html(STOP_BTN + alertBox('danger', esc(e.message)));
            pollStatus();
        });
    });
    $(document).on('click', '#pp_save_map', function() {
        const btn = $(this).prop('disabled', true);
        $('#pp_save_map_msg').html('<span class="bb-spin"></span> Storing the map...');
        post('/ajax/polyploid/save_map', { run_id: btn.data('run'), name: $('#pp_map_name').val(), description: $('#pp_map_desc').val() }).then(r => {
            $('#pp_save_map_card').html('<h3>Save map in Breedbase</h3>' + savedMapMsg(r.map_id, r.name)
                + (r.n_markers ? '<p class="pp-muted">' + r.n_groups + ' linkage groups, ' + r.n_markers + ' markers' + (r.new_markers ? ' (' + r.new_markers + ' new marker names)' : '') + '.</p>' : ''));
            if (mapSource() === 'stored') loadStoredMaps();
        }).catch(e => { btn.prop('disabled', false); $('#pp_save_map_msg').html(alertBox('danger', esc(e.message))); });
    });
    $(document).on('click', '#pp_pop_source .bb-seg', function() {
        $('#pp_pop_source .bb-seg').removeClass('on'); $(this).addClass('on');
        const ds = popSource() === 'dataset';
        $('.pp-pop-family').toggle(!ds); $('.pp-pop-dataset').toggle(ds);
        renderPopulation();
        renderSummary();
    });
    $(document).on('click', '#pp_pop_change', function() { state.popOpen = true; renderPopulation(); });
    $(document).on('input', '.pp-parent', function() { suggestAccessions($(this).val()); renderSummary(); });
    $(document).on('click', '.pp-svg', function() { downloadSvg(this, $(this).data('name')); });
    $(document).on('change', '#pp_validated', function() { state.validatedTouched = true; renderSummary(); });
    $(document).on('change', 'input[name=pp_q_strategy]', refreshOptionCards);
    $(document).on('click', '#pp_q_threshold .bb-seg', function() {
        $('#pp_q_threshold .bb-seg').removeClass('on'); $(this).addClass('on');
        // QTLpoly's suggested levels for each kind of threshold
        const perm = $(this).data('v') === 'permutation';
        $('#pp_q_fwd').val(perm ? '0.20' : '0.01');
        $('#pp_q_bwd').val(perm ? '0.05' : '0.0001');
        refreshOptionCards();
    });
    $(document).on('click', '#pp_family_from_dataset .pp-family', function() { chooseFamily($(this).data('id')); });
    $(document).on('click', '#pp_load_open', function() { loadCalledDosages($(this).data('run')); });
    $(document).on('click', '.pp-newvcf-go', function() { openVcfWizard({ msg: $(this).data('msg') }); });
    $(document).on('hidden.bs.modal', WIZARD, wizardClosed);
    // its own handlers stop the clicks: these are seen first (capture).
    // The Close buttons of the wizard reload the page: here the choices already made are kept
    document.addEventListener('click', e => {
        if (e.target.closest('#upload_genotyping_data_project_missing_button')) proposeNames('project');
        if (e.target.closest('#upload_genotyping_data_protocol_missing_button')) proposeNames('protocol');
        if (!e.target.closest(WIZARD + ' [name=upload_genotype_data_close_modal]')) return;
        e.preventDefault(); e.stopImmediatePropagation();
        $(WIZARD).modal('hide');
    }, true);
    $(document).on('click', '#pp_d_source .bb-seg', function() {
        $('#pp_d_source .bb-seg').removeClass('on'); $(this).addClass('on'); refreshOptionCards(); renderSummary();
    });
    $(document).on('change', '#pp_d_counts_protocol', renderSummary);
    $(document).on('click', '.pp-genes', function() { showGenes(state.runId, $(this).data('region')); });
    $(document).on('click', '.pp-markers', function() { showMarkers(this); });
    $(document).on('click', '.pp-run-row', function(e) { e.preventDefault(); $('#pp_runs_modal').modal('hide'); openRun($(this).data('run')); });

    refreshOptionCards();
    const tool = app.data('tool');
    if (tool) setWorkflow(tool);
    const runId = app.data('run-id');
    if (runId) openRun(runId);
    // keep the run list fresh while runs are going on
    viewEvents();
    setInterval(loadRuns, 60000);
}

$(function() { if (document.getElementById('pp-app')) init(); });
