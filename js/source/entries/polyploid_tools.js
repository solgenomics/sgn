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

const SVGNS = 'http://www.w3.org/2000/svg';
const COLORS = ['#2b7a4b', '#2563eb', '#d97706', '#9333ea', '#dc2626', '#0891b2', '#65a30d', '#db2777', '#4b5563', '#b45309', '#0f766e', '#7c3aed'];
const WF_LABEL = { linkage_qtl: 'Linkage map & QTL', gwas: 'GWAS', dosage: 'Call dosages', tubar: 'Tuber images', refmap: 'Reference linkage map', updog: 'Dosage calling (updog)', fitpoly: 'Dosage calling (fitPoly)', clustercall: 'Dosage calling (ClusterCall)' };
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
    refreshOptionCards();
    renderSummary();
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
    if (state.wf === 'dosage') $('#pp_dataset_card').toggle(fromProtocol);
    // a stored map replaces the family, the genotypes and the MAPpoly settings
    const stored = state.wf === 'linkage_qtl' && mapSource() === 'stored';
    $('.pp-map-new').toggle(!stored);
    $('.pp-map-stored').toggle(stored);
    if (state.wf) $('.pp-newmap.pp-wf-' + state.wf).toggle(!stored);
    $('#pp_d_p1, #pp_d_p2').attr('placeholder', fromProtocol ? 'accession name' : 'name in the file');
}

/** reference maps (and MAPpoly maps) that can group and order a new map */
function fillRefMapSelect() {
    const sel = $('#pp_m_refmap');
    const cur = sel.val() || state.refMapWanted;
    const maps = (state.maps || []).slice().sort((a, b) => (a.kind === 'reference' ? 0 : 1) - (b.kind === 'reference' ? 0 : 1));
    if (!maps.length) { sel.html('<option value="">No map stored yet: store a reference map first</option>'); return; }
    sel.html('<option value="">Choose a map...</option>' + maps.map(m => '<option value="' + m.map_id + '">' + esc(m.name) + ' (' + (m.kind === 'reference' ? 'reference' : 'MAPpoly')
        + (m.species ? ', ' + m.species : '') + (m.ploidy ? ', ' + m.ploidy + 'x' : '') + ', ' + m.n_groups + ' groups, ' + m.n_markers + ' markers)</option>').join(''));
    if (cur && maps.find(m => String(m.map_id) === String(cur))) sel.val(String(cur));
}

// ---------------------------------------------------------------------------
// reference linkage maps: catalogue for the species of the database, or upload
// ---------------------------------------------------------------------------

function refSource() { return $('#pp_r_source .bb-seg.on').data('v') || 'catalogue'; }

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
        + '<span class="bb-option-title">' + esc(e.name) + ' <span class="pp-muted">' + asList(e.species).map(x => '<i>' + esc(x) + '</i>').join(', ') + (e.ploidy ? ', ' + e.ploidy + 'x' : '') + '</span>'
        + (e.match === 'species' ? ' <span class="bb-pill bb-pill-ok">your species</span>' : e.match === 'genus' ? ' <span class="bb-pill">same genus</span>' : '')
        + (e.stored_map_id ? ' <span class="bb-pill bb-pill-open">already stored</span>' : '') + '</span>'
        + '<span class="bb-option-text">' + esc(e.population || '') + (e.n_markers ? ' &middot; ' + e.n_markers + ' markers, ' + e.n_groups + ' groups' : '')
        + (e.markers ? '<br>Markers: ' + esc(e.markers) : '') + '<br>' + esc(e.citation || '') + (e.doi ? ' <a href="https://doi.org/' + esc(e.doi) + '" target="_blank">doi:' + esc(e.doi) + '</a>' : '')
        + '<br><span class="pp-muted pp-r-src">Source: ' + (/^https?:\/\//.test(e.source_label || '') ? '<a href="' + esc(e.source_label) + '" target="_blank" title="' + esc(e.source_label) + '">' + esc(e.source_label.replace(/^https?:\/\/([^/]+).*$/, '$1')) + '</a>' : esc(e.source_label || ''))
            + (e.license ? ' &middot; ' + esc(e.license) : '') + '</span>'
        + (e.stored_map_id ? '<br><a href="/cview/map.pl?map_id=' + e.stored_map_id + '" target="_blank">Open the stored copy</a>' : '')
        + (e.available ? '' : '<br><b>Not available on this server.</b>') + '</span></label>';
    // only maps of the species (or genus) of this database are offered
    const h = entries.length ? '<div class="bb-options pp-r-list">' + entries.map(card).join('') + '</div>'
        : alertBox('info', 'No published map in the catalogue is for the species of this database. Upload a map from a paper or a colleague with the template (<i>Upload a map</i>).');
    $('#pp_r_entries').html(h);
    renderSummary();
}

/** results of a reference map run: what was read and changed, then store */
function refmapHtml(runId, res, meta) {
    const m = res.map || {};
    const ref = res.reference || {};
    const notes = m.notes || {};
    const cols = m.columns || {};
    const groups = rows(m.groups);
    const head = rows(m.head);
    let h = '<div class="bb-card"><h3>Reference linkage map</h3><div class="bb-stats">' + stat(m.n_markers, 'markers') + stat(m.n_groups, 'linkage groups')
        + stat(fmt(m.length_cM, 0) + ' cM', 'total length') + stat(m.with_physical, 'with physical position') + '</div>'
        + '<p class="bb-help">Columns read: ' + ['marker', 'group', 'cM', 'chrom', 'bp'].filter(k => cols[k]).map(k => '<b>' + esc(k) + '</b> &larr; <code>' + esc(cols[k]) + '</code>').join(', ')
        + '. ' + (notes.rows_in ? notes.rows_in + ' rows in the file' : '') + (notes.duplicated_markers ? ', ' + notes.duplicated_markers + ' duplicated marker(s) kept once' : '')
        + (notes.rows_without_position ? ', ' + notes.rows_without_position + ' row(s) without a position left out' : '')
        + (notes.positions_from_names ? ', chromosome and position read from ' + notes.positions_from_names + ' marker name(s)' : '')
        + (notes.group_names ? '; group names normalised (' + asList(notes.group_names).slice(0, 6).map(esc).join(', ') + (asList(notes.group_names).length > 6 ? ', ...' : '') + ')' : '') + '.</p>'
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

/** linkage map: built in the run, or stored in Breedbase */
function mapSource() { return $('#pp_map_source .bb-seg.on').data('v') || 'new'; }

function loadStoredMaps() {
    return get('/ajax/polyploid/maps').then(r => {
        state.maps = asList(r.maps);
        state.canSaveMaps = !!r.can_save;
        fillRefMapSelect();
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
    }).catch(e => $('#pp_stored_maps').html(alertBox('danger', esc(e.message))));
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

function chooseFamily(id) {
    $('.pp-family').removeClass('on');
    $('.pp-family[data-id=' + id + ']').addClass('on');
    $('#pp_family_card').html('<span class="bb-spin"></span>');
    get('/ajax/polyploid/family', { stock_id: id }).then(r => {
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
        renderSummary();
    }).catch(e => $('#pp_family_card').html(alertBox('danger', esc(e.message))));
}

function stat(v, l) { return '<div class="bb-stat"><div class="v">' + v + '</div><div class="l">' + l + '</div></div>'; }

function loadDataset() {
    const id = $('input[name=pp_dataset_checkbox]:checked').val();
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
        if (state.wf === 'linkage_qtl' && fams.length && !state.family) chooseFamily(fams[0].stock_id);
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
    $('#pp_traits_card').toggle(!!state.dataset && (state.wf === 'gwas' || state.wf === 'linkage_qtl'));
    const shown = state.traits.filter(t => state.traitFilter === 'all' || t.source === state.traitFilter);
    $('#pp_traits').html(shown.length ? shown.map(t =>
        '<label class="pp-trait' + (t.on ? ' on' : '') + '"><input type="checkbox" class="pp-trait-cb" value="' + esc(t.name) + '"' + (t.on ? ' checked' : '') + ' />'
        + '<span>' + esc(t.name.replace(/\|.*$/, '')) + ' <span class="pp-src pp-src-' + esc(t.source) + '">' + esc(SRC_LABEL[t.source] || t.source) + '</span></span></label>').join('')
        : '<span class="pp-muted">No trait of this kind in the dataset.</span>');
}

function loadProtocols() {
    get('/ajax/polyploid/protocols').then(r => {
        state.protocols = asList(r.protocols);
        const opts = state.protocols.map(p =>
            '<option value="' + p.protocol_id + '">' + esc(p.name) + ' (' + p.n_markers + ' markers, ' + p.n_samples + ' samples)</option>').join('');
        $('#pp_protocol').html('<option value="">Choose a protocol</option>' + opts);
        $('#pp_d_counts_protocol').html('<option value="">Choose a protocol</option>' + opts);
        $('#pp_d_pos_protocol').html('<option value="">None: chromosome 0 and the row number</option>' + state.protocols.filter(p => p.n_markers > 0).map(p =>
            '<option value="' + p.protocol_id + '">' + esc(p.name) + ' (' + p.n_markers + ' markers' + (p.reference_genome ? ', ' + esc(p.reference_genome) : '') + ')</option>').join(''));
    }).catch(e => $('#pp_protocol').html('<option value="">' + esc(e.message) + '</option>'));
}

function protocolInfo() {
    const p = state.protocols.find(x => String(x.protocol_id) === $('#pp_protocol').val());
    $('#pp_protocol_info').html(p ? 'Reference genome: <b>' + esc(p.reference_genome || 'not recorded') + '</b> - species: ' + esc(p.species || '?') : '');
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
        dataset_id: state.dataset ? state.dataset.dataset_id : null,
        family_id: popSource() === 'family' && state.family ? state.family.stock_id : null,
        stored_map_id: state.wf === 'linkage_qtl' && mapSource() === 'stored' ? state.storedMap : null,
        population_check: { on: $('#pp_popcheck').is(':checked') ? 1 : 0, max_incompatible: num('pp_pop_max', 5) / 100 },
        progeny_source: popSource(),
        parents: { p1: $('#pp_p1').val().trim(), p2: $('#pp_p2').val().trim() },
        traits: state.traits.filter(t => t.on).map(t => t.name),
        validated: $('#pp_validated').is(':checked') ? 1 : 0,
        pheno_summary: $('#pp_pheno_summary .bb-seg.on').data('v') || 'mean',
        filters: { marker_missing: num('pp_f_marker_missing', 0.2), ind_missing: num('pp_f_ind_missing', 0.2), maf: num('pp_f_maf', 0.05),
                   seg_pval: $('#pp_f_seg').is(':checked') ? 'bonferroni' : 'none' }
    };
    if (state.wf === 'linkage_qtl') {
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
            items.push(['Dataset', state.dataset ? state.dataset.name + ($('#pp_validated').is(':checked') ? ' (validated trials)' : '') : '-']);
            const trs = state.traits.filter(t => t.on).map(t => t.name.replace(/\|.*$/, ''));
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
        items.push(['Dataset', state.dataset ? state.dataset.name + ($('#pp_validated').is(':checked') ? ' (validated trials)' : '') : '-']);
        const pr = state.protocols.find(x => String(x.protocol_id) === $('#pp_protocol').val());
        items.push(['Genotyping protocol', pr ? pr.name : '-']);
        items.push(['Reference genome', pr ? (pr.reference_genome || 'not recorded') : '-']);
        items.push(['Ploidy', $('#pp_ploidy').val()]);
        const tr = state.traits.filter(t => t.on).map(t => t.name.replace(/\|.*$/, ''));
        items.push(['Traits', tr.length ? tr.join(', ') : (state.wf === 'linkage_qtl' ? 'none (map only)' : '-')]);
    } else if (state.wf === 'dosage') {
        items.push(['Engine', $('input[name=pp_dosage_engine]:checked').val()]);
        if (dosageFromProtocol()) {
            items.push(['Read counts', $('#pp_d_counts_protocol option:selected').val() ? $('#pp_d_counts_protocol option:selected').text() : '-']);
            items.push(['Accessions', state.dataset ? state.dataset.name : 'every sample of the protocol']);
        } else {
            items.push(['File', ($('#pp_dosage_file')[0].files[0] || {}).name || '-']);
        }
    } else if (state.wf === 'refmap') {
        if (refSource() === 'catalogue') {
            const e = asList((state.catalogue || {}).entries).find(x => x.id === state.refEntry);
            items.push(['Map', e ? e.name : '-'], ['Source', e ? e.source_label : '-']);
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
    box.html('<span class="bb-spin"></span> Checking the family, the samples and the ploidy of the calls...');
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
        } else {
            fd.append('file', $('#pp_r_file')[0].files[0]);
            const f = { name: '#pp_r_name', species: '#pp_r_species_in', ploidy: '#pp_r_ploidy', population: '#pp_r_population', parents: '#pp_r_parents', citation: '#pp_r_citation', doi: '#pp_r_doi', sheet: '#pp_r_sheet' };
            Object.keys(f).forEach(k => fd.append(k, $(f[k]).val().trim()));
            $('.pp-r-col').each(function() { fd.append('col_' + $(this).data('k'), $(this).val().trim()); });
        }
        fd.append('notify', notify);
        req = post('/ajax/polyploid/reference_run', fd, true);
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
            if (state.dataset) fd.append('dataset_id', state.dataset.dataset_id);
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
        const running = s.state === 'queued' || s.state === 'running';
        $('#pp_status').html('<div class="bb-card"><div class="bb-card-head"><h3>' + esc(s.name || runId) + '</h3>' + pill(s.state) + '</div>'
            + (running ? '<p><span class="bb-spin"></span> ' + esc(s.state === 'queued' ? 'Waiting in the job queue.' : (s.progress || 'Running...'))
                + '</p><p class="pp-muted">The analysis runs on the server: you can close this page. Reopen it from <b>My runs</b>, the job list, or the email.</p>' : '')
            + '<details' + (s.state === 'failed' ? ' open' : '') + '><summary>Log</summary><div class="pp-log">' + esc(s.log || '(empty)') + '</div>'
            + '<a href="/ajax/polyploid/file?run_id=' + encodeURIComponent(runId) + '&name=log">Download the full log</a></details></div>');
        if (running) state.poll = setTimeout(pollStatus, 8000);
        else loadResults(runId);
    }).catch(e => $('#pp_status').html(alertBox('danger', esc(e.message))));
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

function loadResults(runId) {
    $('#pp_results').html('<span class="bb-spin"></span> Loading the results...');
    get('/ajax/polyploid/results', { run_id: runId }).then(r => renderResults(runId, r))
        .catch(e => {
            const res = e.response || {};
            $('#pp_results').html(alertBox('danger', '<b>The analysis did not finish.</b> ' + esc(e.message)) + diagnosticsHtml(res.results));
        });
}

/** stage by stage table + the hint of the failed stage */
export function diagnosticsHtml(res) {
    if (!res) return '';
    const d = asList(res.diagnostics);
    let h = '';
    if (res.status === 'failed' || res.hint) {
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
    let h = warningsHtml(res);
    if (wf === 'linkage_qtl') h += saveMapHtml(runId, r) + populationHtml(runId, res) + linkageHtml(runId, res) + geneticsHtml(runId, res);
    else if (wf === 'gwas') h += gwasHtml(runId, res) + geneticsHtml(runId, res);
    else if (wf === 'tubar') h += tubarHtml(runId, res);
    else if (wf === 'refmap') h += refmapHtml(runId, res, r.meta);
    else h += dosageHtml(runId, res);
    h += plotsHtml(runId, res) + diagnosticsHtml(res) + manifestHtml(runId, r);
    $('#pp_results').html(h);
    if (wf === 'gwas') drawGwas(res);
    if (wf === 'linkage_qtl') drawLinkage(res);
    if (wf === 'tubar') loadTubarSave(runId);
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
    const svg = $(el).closest('.pp-plot-wrap').find('svg')[0];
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

function linkageHtml(runId, res) {
    const m = res.map || {};
    const groups = rows(m.groups);
    const f = res.filters || {};
    const total = groups.reduce((a, g) => a + (g.length_cM || 0), 0);
    let h = '<div class="bb-card"><h3>Linkage map</h3><div class="bb-stats">'
        + stat(groups.length, 'linkage groups') + stat(groups.reduce((a, g) => a + g.n_markers, 0), 'markers mapped') + stat(fmt(total, 0), 'cM')
        + stat((res.samples || {}).progeny_genotyped || '', 'progeny') + '</div>'
        + '<p class="pp-muted">Markers: ' + [f.markers_input + ' in the protocol', f.markers_with_parents + ' with both parents called', f.markers_informative + ' informative',
            f.markers_after_missing + ' after missing data', f.markers_after_segregation + ' after the segregation test'].join(' &rarr; ') + '. Groups by ' + esc(m.grouping) + ', order: ' + esc(m.order) + '.</p>'
        + '<div class="pp-plot-wrap"><button class="btn btn-default btn-xs pp-svg" data-name="linkage_map">SVG</button><div class="pp-plot" id="pp_map_plot"></div></div>'
        + '<div class="bb-table-wrap"><table class="bb-table"><thead><tr><th>Group</th><th>Markers</th><th>Length (cM)</th><th>Largest gap (cM)</th></tr></thead><tbody>'
        + groups.map(g => '<tr><td>' + esc(g.group) + '</td><td>' + g.n_markers + ' / ' + g.markers_in + '</td><td>' + fmt(g.length_cM, 1) + '</td><td>' + fmt(g.max_gap_cM, 1) + '</td></tr>').join('')
        + '</tbody></table></div>' + genoReportHtml(res)
        + '<div class="pp-files">' + fileLink(runId, (res.files || {}).map, 'Map and phases (CSV)') + fileLink(runId, (res.files || {}).genoprob, 'Genotype probabilities (RDS)') + '</div></div>';
    const q = res.qtl;
    if (q) {
        h += '<div class="bb-card"><h3>QTL (' + esc(q.engine) + ')</h3>';
        if (q.skipped) h += alertBox('info', esc(q.reason));
        else if (q.failed) h += alertBox('danger', '<b>QTL mapping failed at: ' + esc(q.stage) + '.</b><br/>' + esc(q.error)) + '<div class="pp-hint"><b>What to do:</b> ' + esc(q.hint) + '</div><p class="pp-muted">The linkage map above is complete and can be reused.</p>';
        else {
            const qt = rows(q.qtls);
            h += qt.length ? '<div class="bb-table-wrap"><table class="bb-table"><thead><tr>' + Object.keys(qt[0]).map(k => '<th>' + esc(k) + '</th>').join('') + '</tr></thead><tbody>'
                + qt.map(x => '<tr>' + Object.keys(qt[0]).map(k => '<td>' + esc(typeof x[k] === 'number' ? fmt(x[k], 3) : x[k]) + '</td>').join('') + '</tr>').join('') + '</tbody></table></div>'
                : alertBox('info', 'No QTL above the significance threshold.');
            h += '<div class="pp-plot-wrap"><button class="btn btn-default btn-xs pp-svg" data-name="qtl_profile">SVG</button><div class="pp-plot" id="pp_profile_plot"></div></div>';
            const cm = rows(res.qtl_cofactors);
            if (cm.length) h += '<h4>Multiple-QTL model (polyqtlR cofactors)</h4><div class="bb-table-wrap"><table class="bb-table"><thead><tr>' + Object.keys(cm[0]).map(k => '<th>' + esc(k) + '</th>').join('') + '</tr></thead><tbody>'
                + cm.map(x => '<tr>' + Object.keys(cm[0]).map(k => '<td>' + esc(typeof x[k] === 'number' ? fmt(x[k], 3) : x[k]) + '</td>').join('') + '</tr>').join('') + '</tbody></table></div>';
        }
        h += qtlSettingsHtml(res);
        const qi = asList(res.qtl_input);
        if (qi.length) h += '<details><summary>Trait values used</summary><table class="bb-table"><tr><th>Trait</th><th>Progeny with values</th><th>Mean</th><th>SD</th><th>Distinct values</th></tr>'
            + qi.map(x => '<tr><td>' + esc(x.trait) + '</td><td>' + x.n_with_values + ' / ' + x.n_mapped + '</td><td>' + fmt(x.mean) + '</td><td>' + fmt(x.sd) + '</td><td>' + x.n_distinct + '</td></tr>').join('') + '</table></details>';
        h += '<div class="pp-files">' + fileLink(runId, (res.files || {}).qtl, 'QTL (CSV)') + fileLink(runId, (res.files || {}).profile, 'Profile (CSV)') + fileLink(runId, (res.files || {}).qtl_model, 'Multiple-QTL model (CSV)') + '</div></div>';
    }
    return h;
}

function drawLinkage(res) {
    const groups = rows((res.map || {}).groups);
    const markers = rows((res.map || {}).markers);
    if (!groups.length) return;
    const W = Math.max(600, groups.length * 60), H = 260, top = 20, bottom = 30;
    const maxL = Math.max.apply(null, groups.map(g => g.length_cM || 0)) || 1;
    const svg = svgEl('svg', { width: W, height: H });
    groups.forEach((g, i) => {
        const x = 40 + i * ((W - 60) / groups.length);
        const y0 = top, y1 = top + (H - top - bottom) * (g.length_cM / maxL);
        svg.appendChild(svgEl('rect', { x: x - 5, y: y0, width: 10, height: Math.max(2, y1 - y0), rx: 5, fill: '#e5e7eb', stroke: '#9ca3af' }));
        markers.filter(m => String(m.group) === String(g.group)).forEach(m => {
            const y = top + (H - top - bottom) * (m.cM / maxL);
            svg.appendChild(svgEl('line', { x1: x - 5, x2: x + 5, y1: y, y2: y, stroke: '#2b7a4b', 'stroke-width': 1 }));
        });
        const t = svgEl('text', { x: x, y: H - 10, 'text-anchor': 'middle' });
        t.textContent = g.group;
        svg.appendChild(t);
    });
    $('#pp_map_plot').empty().append(svg);

    const prof = rows((res.qtl || {}).profile);
    if (!prof.length) return;
    const yKey = prof[0].LOP !== undefined ? 'LOP' : 'LOD';
    lineByGroup('#pp_profile_plot', prof, yKey, yKey === 'LOP' ? '-log10(p)' : 'LOD');
}

function lineByGroup(sel, prof, yKey, yLabel) {
    const traits = [...new Set(prof.map(p => p.trait))];
    const groups = [...new Set(prof.map(p => String(p.LG)))];
    const len = {};
    groups.forEach(g => { len[g] = Math.max.apply(null, prof.filter(p => String(p.LG) === g).map(p => p.cM)); });
    const total = groups.reduce((a, g) => a + len[g], 0) || 1;
    const W = 860, H = 240, L = 45, B = 30, T = 10;
    const ymax = Math.max.apply(null, prof.map(p => p[yKey] || 0)) * 1.1 || 1;
    const svg = svgEl('svg', { width: W, height: H });
    let off = 0;
    const offs = {};
    groups.forEach((g, i) => {
        offs[g] = off;
        if (i % 2) svg.appendChild(svgEl('rect', { x: L + (W - L - 10) * off / total, y: T, width: (W - L - 10) * len[g] / total, height: H - T - B, fill: '#f9fafb' }));
        const tx = svgEl('text', { x: L + (W - L - 10) * (off + len[g] / 2) / total, y: H - 12, 'text-anchor': 'middle' });
        tx.textContent = g;
        svg.appendChild(tx);
        off += len[g];
    });
    traits.forEach((tr, ti) => {
        groups.forEach(g => {
            const pts = prof.filter(p => p.trait === tr && String(p.LG) === g).sort((a, b) => a.cM - b.cM)
                .map(p => (L + (W - L - 10) * (offs[g] + p.cM) / total).toFixed(1) + ',' + (T + (H - T - B) * (1 - (p[yKey] || 0) / ymax)).toFixed(1));
            if (pts.length) svg.appendChild(svgEl('polyline', { points: pts.join(' '), fill: 'none', stroke: COLORS[ti % COLORS.length], 'stroke-width': 1.5 }));
        });
    });
    axisY(svg, L, T, H - B, ymax, yLabel);
    $(sel).empty().append(svg).append('<div class="pp-muted">' + traits.map((t, i) => '<span style="color:' + COLORS[i % COLORS.length] + '">&#9632;</span> ' + esc(t)).join(' &nbsp; ') + '</div>');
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
        + '<div id="pp_load"><button class="btn btn-primary" id="pp_load_open" data-run="' + esc(runId) + '"><span class="glyphicon glyphicon-cloud-upload"></span> Load these genotypes</button></div></div>';
}

/** form of the standard genotype loader for the calls of a run */
function openLoadForm(runId) {
    const box = $('#pp_load');
    box.html('<span class="bb-spin"></span> Preparing the file for the genotype loader...');
    Promise.all([get('/ajax/polyploid/load_options'), post('/ajax/polyploid/archive_calls', { run_id: runId })]).then(([o, a]) =>
        renderLoadForm(box, { fileId: a.file_id, options: o, defaults: a.defaults || {}, projectName: 'Polyploid dosage calls ' + runId.slice(3, 11), kind: 'calls' })
    ).catch(e => box.html(alertBox('danger', esc(e.message))));
}

/** a new VCF of read counts: archived, then stored by the standard loader */
function openNewVcfLoad() {
    const box = $('#pp_d_newvcf_load');
    const file = $('#pp_d_newvcf')[0].files[0];
    if (!file) { box.html(alertBox('warning', 'Choose the VCF file.')); return; }
    box.html('<span class="bb-spin"></span> Reading and archiving the VCF...');
    const fd = new FormData();
    fd.append('file', file);
    Promise.all([get('/ajax/polyploid/load_options'), post('/ajax/polyploid/archive_vcf', fd, true)]).then(([o, a]) => {
        const warn = a.has_counts ? '' : alertBox('warning', 'This VCF declares no read counts (FORMAT AD, or RA and AO): updog cannot call dosages from it. Load it only if you need it in Breedbase for another reason.');
        renderLoadForm(box, { fileId: a.file_id, options: o, defaults: a.defaults || {}, projectName: (a.defaults || {}).project_name, kind: 'counts',
                              intro: '<p>' + a.n_samples + ' samples; FORMAT fields: ' + esc(asList(a.format).join(', ')) + '.</p>' + warn });
    }).catch(e => box.html(alertBox('danger', esc(e.message))));
}

/** the form of the standard genotype loader: project and protocol */
function renderLoadForm(box, L) {
    // one form at a time (its fields have fixed ids)
    $('#pp_load, #pp_d_newvcf_load').not(box).empty();
    {
        const o = L.options;
        state.load = { fileId: L.fileId, options: o, kind: L.kind };
        const d = L.defaults || {};
        const opt = (list, f) => list.map(x => '<option value="' + esc(f ? f(x)[0] : x) + '">' + esc(f ? f(x)[1] : x) + '</option>').join('');
        const projects = asList(o.projects);
        const year = new Date().getFullYear();
        let h = L.intro || '';
        if (!d.has_positions) h += alertBox('warning', 'These calls have no marker positions (chromosome 0 and the row number). Load them into a protocol only if positions are not needed, or run the calling again with the marker positions of a protocol.');
        h += '<div class="pp-load-form"><h4>Genotyping project</h4><div class="bb-segs" id="pp_load_proj_mode"><button type="button" class="bb-seg on" data-v="new">New project</button>'
            + (projects.length ? '<button type="button" class="bb-seg" data-v="existing">Existing project</button>' : '') + '</div>'
            + '<div class="pp-load-existing" style="display:none"><select class="form-control" id="pp_load_project">' + opt(projects, p => [p.id, p.name + (p.year ? ' (' + p.year + ')' : '') + (asList(p.protocols).length ? ' - protocol: ' + asList(p.protocols).map(x => x.name).join(', ') : '')]) + '</select>'
            + '<div class="pp-muted">A project holds one protocol: the calls are added to that protocol, or to a new protocol when the project has none.</div></div>'
            + '<div class="pp-load-new form-inline pp-form-row">'
            + '<label>Name <input class="form-control" id="pp_load_pname" value="' + esc(L.projectName || '') + '" /></label>'
            + '<label>Breeding program <select class="form-control" id="pp_load_program">' + opt(asList(o.programs), p => [p.id, p.name]) + '</select></label>'
            + '<label>Year <input class="form-control pp-num" id="pp_load_year" value="' + year + '" /></label>'
            + '<label>Facility <select class="form-control" id="pp_load_facility">' + opt(asList(o.facilities).length ? asList(o.facilities) : ['None']) + '</select></label>'
            + '<label>Location of data generation <select class="form-control" id="pp_load_location">' + opt(asList(o.locations), p => [p.id, p.name]) + '</select></label>'
            + '<label style="width:100%">Description <input class="form-control" id="pp_load_pdesc" style="width:100%" value="' + esc(d.protocol_description || '') + '" /></label></div>'
            + '<h4>Genotyping protocol</h4><div class="pp-load-protocol"><div class="form-inline pp-form-row">'
            + '<label>Name <input class="form-control" id="pp_load_protname" value="' + esc(d.protocol_name || '') + '" /></label>'
            + '<label>Reference genome <input class="form-control" id="pp_load_ref" value="' + esc(d.reference_genome || '') + '" /></label>'
            + '<label>Species <input class="form-control" id="pp_load_species" list="pp_load_species_list" value="' + esc(d.species || '') + '" /><datalist id="pp_load_species_list">' + opt(asList(o.species)) + '</datalist></label>'
            + '</div><label style="width:100%">Description <input class="form-control" id="pp_load_protdesc" value="' + esc(d.protocol_description || '') + '" /></label></div>'
            + '<div class="checkbox"><label><input type="checkbox" id="pp_load_add_markers" /> Add markers that are not in the protocol yet</label></div>'
            + '<div class="checkbox"><label><input type="checkbox" id="pp_load_accept" /> Accept warnings of the validation</label></div>'
            + '<button class="btn btn-primary" id="pp_load_go"><span class="glyphicon glyphicon-cloud-upload"></span> Send to the genotype loader</button> '
            + '<span class="pp-muted">The loader validates the file (sample names, markers) and runs as a background job.</span><div id="pp_load_msg"></div></div>';
        if (!o.can_upload) h = alertBox('warning', 'Loading genotypes needs a submitter or curator account.');
        box.html(h);
    }
}

function loadProjectChanged() {
    const existing = $('#pp_load_proj_mode .bb-seg.on').data('v') === 'existing';
    $('.pp-load-existing').toggle(existing);
    $('.pp-load-new').toggle(!existing);
    let hasProtocol = false;
    if (existing) {
        const p = asList(state.load.options.projects).find(x => String(x.id) === $('#pp_load_project').val());
        hasProtocol = !!(p && asList(p.protocols).length);
    }
    $('.pp-load-protocol').toggle(!hasProtocol);
}

function sendToLoader() {
    const L = state.load;
    const existing = $('#pp_load_proj_mode .bb-seg.on').data('v') === 'existing';
    const data = { archived_vcf_file_id: L.fileId, upload_genotype_vcf_observation_type: 'accession' };
    if (existing) {
        const p = asList(L.options.projects).find(x => String(x.id) === $('#pp_load_project').val());
        if (!p) { $('#pp_load_msg').html(alertBox('warning', 'Choose a project.')); return; }
        data.upload_genotype_project_id = p.id;
        if (asList(p.protocols).length) data.upload_genotype_protocol_id = p.protocols[0].id;
    } else {
        if (!$('#pp_load_pname').val() || !$('#pp_load_program').val() || !$('#pp_load_year').val() || !$('#pp_load_location').val()) {
            $('#pp_load_msg').html(alertBox('warning', 'Give the project name, breeding program, year and location.'));
            return;
        }
        Object.assign(data, {
            upload_genotype_vcf_project_name: $('#pp_load_pname').val(), upload_genotype_breeding_program_select: $('#pp_load_program').val(),
            upload_genotype_year_select: $('#pp_load_year').val(), upload_genotype_vcf_facility_select: $('#pp_load_facility').val(),
            upload_genotype_location_select: $('#pp_load_location').val(), upload_genotype_vcf_project_description: $('#pp_load_pdesc').val()
        });
    }
    if (!data.upload_genotype_protocol_id) {
        if (!$('#pp_load_protname').val() || !$('#pp_load_species').val()) { $('#pp_load_msg').html(alertBox('warning', 'Give the protocol name and the species.')); return; }
        if (!data.upload_genotype_location_select) data.upload_genotype_location_select = $('#pp_load_location').val();
        Object.assign(data, {
            upload_genotype_vcf_protocol_name: $('#pp_load_protname').val(), upload_genotype_vcf_reference_genome_name: $('#pp_load_ref').val(),
            upload_genotypes_species_name_input: $('#pp_load_species').val(), upload_genotypes_protocol_description_input: $('#pp_load_protdesc').val(),
            assay_type_select: 'GBS'
        });
    }
    if ($('#pp_load_add_markers').is(':checked')) data.upload_genotype_add_new_markers = 1;
    if ($('#pp_load_accept').is(':checked')) data.upload_genotype_accept_warnings = 1;
    $('#pp_load_go').prop('disabled', true);
    $('#pp_load_msg').html('<span class="bb-spin"></span> Sending to the genotype loader...');
    $.ajax({ url: '/ajax/genotype/upload', method: 'POST', data: data, dataType: 'json' }).done(r => {
        if (r.error) {
            $('#pp_load_msg').html(alertBox('danger', esc(r.error)));
            $('#pp_load_go').prop('disabled', false);
            return;
        }
        $('#pp_load_msg').html(alertBox('success', L.kind === 'counts'
            ? 'The genotype loader is validating and storing the VCF (job ' + esc(r.job_id) + '). Follow it in <a href="/breeders/upload" target="_blank">Manage &gt; Upload (uploads in progress)</a>. When it finishes, <button type="button" class="btn btn-default btn-xs" id="pp_d_use_protocol">refresh the protocols</button> and choose it to call the dosages.'
            : 'The genotype loader is validating and storing the calls (job ' + esc(r.job_id) + '). Follow it in <a href="/breeders/upload" target="_blank">Manage &gt; Upload (uploads in progress)</a>; when it finishes the protocol appears in the linkage and GWAS workflows.'));
    }).fail(x => {
        $('#pp_load_msg').html(alertBox('danger', 'The genotype loader refused the request (' + x.status + ').'));
        $('#pp_load_go').prop('disabled', false);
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
    $(document).on('click', '[data-wf]', function() { setWorkflow($(this).data('wf')); if ($(this).closest('.pp-bridge').length || $(this).data('go')) goTo(2); });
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
    $('#pp_new').on('click', () => { clearTimeout(state.poll); state.runId = null; window.history.replaceState(null, '', '/tools/polyploid'); goTo(1); });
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
        $('#pp_map_source .bb-seg').removeClass('on'); $(this).addClass('on');
        if (mapSource() === 'stored') loadStoredMaps();
        refreshOptionCards(); renderSummary();
    });
    $(document).on('change', 'input[name=pp_stored_map]', function() { state.storedMap = Number(this.value); renderSummary(); });
    $(document).on('click', '.pp-del-map', function() {
        const id = $(this).data('id');
        const m = (state.maps || []).find(x => x.map_id === id) || {};
        if (!window.confirm('Delete the stored map "' + (m.name || id) + '"? Runs that used it keep their results.')) return;
        post('/ajax/polyploid/delete_map', { map_id: id }).then(() => loadStoredMaps()).catch(e => window.alert(e.message));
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
        renderSummary();
    });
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
    $(document).on('click', '#pp_load_open', function() { openLoadForm($(this).data('run')); });
    $(document).on('click', '#pp_load_proj_mode .bb-seg', function() {
        $('#pp_load_proj_mode .bb-seg').removeClass('on'); $(this).addClass('on'); loadProjectChanged();
    });
    $(document).on('change', '#pp_load_project', loadProjectChanged);
    $(document).on('click', '#pp_load_go', sendToLoader);
    $(document).on('click', '#pp_d_newvcf_go', openNewVcfLoad);
    $(document).on('click', '#pp_d_use_protocol', function() {
        $('#pp_d_source .bb-seg').removeClass('on'); $('#pp_d_source .bb-seg[data-v=protocol]').addClass('on');
        loadProtocols(); refreshOptionCards(); renderSummary();
    });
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
    setInterval(loadRuns, 60000);
}

$(function() { if (document.getElementById('pp-app')) init(); });
