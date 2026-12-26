import { createAccessionTools } from './accessions.js';
import { createDownloadTools } from './downloads.js';
import { notify } from './notify.js';
import { findFreeSpot, planCells } from './placement.js';
import { createSavedLayouts } from './saved_layouts.js';
import { createSteps } from './steps.js';
import { DOT, TIMES } from './symbols.js';
import {
  DEFAULT_LABEL,
  defaultPlotName,
  describeTemplate,
  plotNameProblems,
  plotTemplates,
  templatePlotName,
  unavailableAttributes
} from './plot_names.js';

export function initTrialAllocation() {
  /******** global state ********/
  let gridReady = false;
  let lastUnusedRows = '';
  let lastUnusedCols = '';
  const trialDesignCache = {};
  let availableTrialTypes = [];
  let availableTrialDesigns = [];
  let plotNameTemplates = new Map();   // of the selected breeding program
  let plotNameTemplatesRequest = 0;

  /******** constants and utils ********/
  const qs  = s => document.querySelector(s);
  const qsa = s => Array.from(document.querySelectorAll(s));
  const SEARCH_FROM = 10;   // shorter dropdown lists have no search box
  const CELL = 40, GAP = 2, STEP = CELL + GAP;
  const colours = [1, 2, 3, 4, 5, 6, 7, 8].map(n => `ta-colour${n}`);
  const colourFor = n => colours[(n-1)%colours.length];
  const uid = (() => { let i = 0; return () => `u${++i}`; })();
  const key = (r,c) => `${r},${c}`;
  const {
    currentBorderAccession,
    initAccessionAutocomplete,
    chooseFillerAccession
  } = createAccessionTools({ qs });
  let plantingSettings = () => ({});
  let initDownloadTools = () => {};
  const { initSteps, showStep, currentStep } = createSteps({
    qs,
    qsa,
    canShow: step => step === 1 || layoutIsDefined(),
    onShow: step => {
      closeDrawer();
      if (step === 2) showFieldGrid();
      if (step === 3) generateLayoutGraphics();
      refreshWorkspace();
    }
  });
  const { initSavedLayouts, loadSavedLayouts } = createSavedLayouts({
    qs,
    colourFor: n => colourFor(n),
    onOpen: openSavedLayout,
    onLoaded: count => {
      if (count === null) {
        qs('#saved-layout-count').textContent = 'Could not list the saved layouts';
        if (!startChosen && !savedLayoutContext) showStartPanel('saved');
        return;
      }
      qs('#saved-layout-count').textContent = count ? `${count.toLocaleString()} saved` : 'No layout has been saved yet';
      if (count && !startChosen && !savedLayoutContext) showStartPanel('saved');
    }
  });

  function nextRootId() {
    let root;
    do {
      root = uid();
    } while (qs(`.trial-group[data-root="${root}"]`) || lockedTrialRoots.has(root));
    return root;
  }

  let manualBlock   = new Set();
  let manualAllow   = new Set();
  let manualBorders = new Set();
  let borderPlots   = new Map();
  let fillerPlots   = new Map();
  let selectedRoot  = null;
  let suppressCellClick = false;
  let lockedTrialRoots = new Set();
  let lockedTrialForms = new Map();
  let databaseSavedTrialIndexes = new Set();
  let layoutContextLocked = false;
  let savedLayoutContext = null;
  let applyingSavedLayout = false;
  let existingProjectTrials = new Map();
  let startChosen = false;      // the user picked saved or new
  let unsavedChanges = false;
  let lastSavedAt = null;
  let dragged = null;           // trial being dragged over the field
  let metadataReady = null;     // resolved when the dropdowns can take the values of a saved layout
  const userIsCurator = !!window.trialAllocationIsCurator;

  const intList = id => {
    const t = qs('#'+id)?.value.trim();
    return t ? t.split(',').map(v=>+v.trim()-1).filter(n=>!isNaN(n)) : [];
  };

  function cellIsUnused(r,c){
    const row = intList('unused-rows').includes(r);
    const col = intList('unused-cols').includes(c);
    const k   = key(r,c);
    if (manualAllow.has(k)) return false;
    if (manualBlock.has(k)) return true;
    return row || col;
  }

  function activeTool(){
    if (qs('#edit-toggle')?.checked) return 'unused';
    if (qs('#border-toggle')?.checked) return 'border';
    if (qs('#filler-toggle')?.checked) return 'filler';
    return null;
  }

  function isCellOccupied(r, c, ignoreRoot = null){
    return [...document.querySelectorAll('.trial-group')].some(group => {
      if (ignoreRoot && group.dataset.root === ignoreRoot) return false;
      const gr = +group.dataset.row;
      const gc = +group.dataset.col;
      const gw = groupWidth(group);
      const gh = groupHeight(group);
      return r >= gr && r < gr + gh && c >= gc && c < gc + gw;
    }) || fillerPlots.has(key(r, c));
  }

  function groupWidth(group){
    return group.style.gridTemplateColumns.split(' ').filter(Boolean).length || 1;
  }

  function groupHeight(group){
    return Math.max(1, Math.round(group.offsetHeight / STEP));
  }

  function designRows(design){
    if (!design) return [];
    if (Array.isArray(design)) return design;
    try {
      const parsed = JSON.parse(design);
      return Array.isArray(parsed) ? parsed : [];
    } catch (e) {
      console.error('Could not parse trial design metadata:', e);
      return [];
    }
  }

  function trialLayoutSettings(tn){
    return {
      layoutType: qs(`#tlayout${tn}`)?.value || 'serpentine',
      horizontalDir: qs(`#grid-direction-horizontal${tn}`)?.value || 'ltr',
      verticalDir: qs(`#grid-direction-vertical${tn}`)?.value || 'ttb',
      startPlotNumber: parseInt(qs(`#tstartplot${tn}`)?.value, 10) || 1,
      plotNumbering: qs(`#tplotnumbering${tn}`)?.value || 'continuous'
    };
  }

  function orderedCells(cells, colsWanted, settings){
    const rows = [];
    for (let i = 0; i < cells.length; i += colsWanted) {
      rows.push(cells.slice(i, i + colsWanted));
    }

    return rows.flatMap((row, rowIndex) => {
      const reverseRow = (settings.horizontalDir === 'rtl') !==
        (settings.layoutType === 'serpentine' && rowIndex % 2 === 1);
      return reverseRow ? row.slice().reverse() : row;
    });
  }

  function assignPlotNumbers(rows, settings){
    const blockCounts = {};
    const start = settings.startPlotNumber;
    const magnitude = start < 100 ? 100 : Math.pow(10, Math.max(1, String(Math.abs(start)).length - 1));
    const withinBlockStart = start % magnitude || 1;

    return rows.map((row, index) => {
      const block = parseInt(row.block, 10) || 1;
      const numbered = Object.assign({}, row);

      if (settings.plotNumbering === 'block_prefix') {
        const blockIndex = blockCounts[block] || 0;
        numbered.plot_number = block * magnitude + withinBlockStart + blockIndex;
        blockCounts[block] = blockIndex + 1;
      } else {
        numbered.plot_number = start + index;
      }

      return numbered;
    });
  }

  function basePlotLabel(box){
    return box.dataset.plotNumber || '';
  }

  function plotTypeLabel(box){
    if (box.dataset.fillerAccession) return 'Filler';
    return box.dataset.isControl === '1' ? 'Check accession' : 'Test accession';
  }

  function plotTooltipHtml(box){
    const plotNumber = basePlotLabel(box);
    const accession = box.dataset.fillerAccession || box.dataset.accessionName || 'Not available';
    const rowNumber = Number.isNaN(Number(box.dataset.row)) ? 'Not available' : Number(box.dataset.row) + 1;
    const colNumber = Number.isNaN(Number(box.dataset.col)) ? 'Not available' : Number(box.dataset.col) + 1;

    return `
      <div><span class="tooltip-label">Plot number:</span> ${plotNumber || 'Not available'}</div>
      <div><span class="tooltip-label">Plot name:</span> ${escapeHtml(boxPlotName(box) || 'Not available')}</div>
      <div><span class="tooltip-label">Row:</span> ${rowNumber}</div>
      <div><span class="tooltip-label">Column:</span> ${colNumber}</div>
      <div><span class="tooltip-label">Accession:</span> ${accession}</div>
      <div><span class="tooltip-label">Type:</span> ${plotTypeLabel(box)}</div>
    `;
  }

  function gridCellTooltipHtml(cell){
    const r = +cell.dataset.row;
    const c = +cell.dataset.col;
    const k = key(r, c);
    const border = borderPlots.get(k);
    const filler = fillerPlots.get(k);
    const isBorder = manualBorders.has(k);
    const isUnused = cellIsUnused(r, c);
    const rowNumber = Number.isNaN(r) ? 'Not available' : r + 1;
    const colNumber = Number.isNaN(c) ? 'Not available' : c + 1;

    if (isBorder) {
      return `
        <div><span class="tooltip-label">Type:</span> Border</div>
        <div><span class="tooltip-label">Row:</span> ${rowNumber}</div>
        <div><span class="tooltip-label">Column:</span> ${colNumber}</div>
        <div><span class="tooltip-label">Accession:</span> ${border?.accession || 'Blank border'}</div>
      `;
    }

    if (filler) {
      return `
        <div><span class="tooltip-label">Type:</span> Filler</div>
        <div><span class="tooltip-label">Row:</span> ${rowNumber}</div>
        <div><span class="tooltip-label">Column:</span> ${colNumber}</div>
        <div><span class="tooltip-label">Accession:</span> ${filler.accession || 'Not available'}</div>
      `;
    }

    if (isUnused) {
      return `
        <div><span class="tooltip-label">Type:</span> Unutilized region</div>
        <div><span class="tooltip-label">Row:</span> ${rowNumber}</div>
        <div><span class="tooltip-label">Column:</span> ${colNumber}</div>
      `;
    }

    return '';
  }

  function escapeHtml(value) {
    return String(value ?? '')
      .replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;');
  }

  /******** plot names ********/
  function selectedBreedingProgram() {
    const select = qs('#breeding_program_dropdown');
    const saved = savedLayoutContext?.breeding_program || {};
    if (select?.value) return { id: select.value, name: select.selectedOptions?.[0]?.textContent || '' };
    return { id: saved.program_id || '', name: saved.name || '' };
  }

  function plotNameFor(form, plot) {
    if (form.existing_project_id && plot.plot_name) return plot.plot_name;

    const trialName = sanitizeTrialName(form.name) || `Trial_${form.trial_index}`;
    const plotNumber = plot.plot_number || plot.original_plot_number || '';
    if (!form.plot_name_template) return defaultPlotName(trialName, plotNumber);

    const attributes = plotNameTemplates.get(form.plot_name_template);
    if (!attributes) return '';
    return templatePlotName(attributes, {
      breedingProgram: selectedBreedingProgram().name,
      trialName,
      accessionName: plot.filler_accession || plot.accession_name,
      plotNumber,
      blockNumber: plot.block || 1,
      repNumber: plot.rep,
      rowNumber: plot.row,
      colNumber: plot.col
    });
  }

  function boxPlotName(box) {
    const trialIndex = +box.closest('.trial-group')?.dataset.trial;
    return plotNameFor(serializeTrialForm(trialIndex), serializePlot(box));
  }

  function setPlotNameTemplate(i, name) {
    const select = qs(`#tplotnametemplate${i}`);
    if (!select) return;
    select.dataset.wanted = name || '';
    populatePlotNameTemplate(i);
  }

  function populatePlotNameTemplate(i) {
    const select = qs(`#tplotnametemplate${i}`);
    if (!select) return;

    const wanted = select.dataset.wanted || '';
    select.innerHTML = '';
    select.appendChild(new Option(DEFAULT_LABEL, ''));
    plotNameTemplates.forEach((attributes, name) => {
      const missing = unavailableAttributes(attributes);
      const option = new Option(missing.length ? `${name} (needs ${missing.join(', ')})` : name, name);
      option.disabled = missing.length > 0;
      select.appendChild(option);
    });
    // a trial in the database keeps its template, even if the program no longer has it
    if (wanted && lockedTrialForms.has(+i) && !plotNameTemplates.has(wanted)) {
      select.appendChild(new Option(wanted, wanted));
    }
    select.value = wanted;
    if (select.selectedIndex < 0) select.value = '';
    // existing trials keep their plot names
    select.closest('.ta-plot-names').style.display = serializeTrialForm(+i).existing_project_id ? 'none' : '';
    updatePlotNamePreview(+i);
  }

  // Plots to preview: the placed ones, else the generated design, else an example
  function previewPlots(i) {
    const boxes = qsa(`.trial-group[data-trial="${i}"] .trial-box`);
    if (boxes.length) {
      return boxes.map(serializePlot).sort((a, b) => a.design_index - b.design_index);
    }
    const settings = trialLayoutSettings(i);
    const design = designRows(trialDesignCache[i]?.design);
    const rows = design.length ? design : [{ block: 1, rep: 1, accession_name: 'ACCESSION' }];
    return assignPlotNumbers(rows, settings).map((plot, index) => Object.assign(plot, { row: index + 1, col: 1 }));
  }

  function updatePlotNamePreview(i) {
    const preview = qs(`#tplotnamepreview${i}`);
    if (!preview) return;

    const form = serializeTrialForm(i);
    const names = previewPlots(i).map(plot => plotNameFor(form, plot));
    const attributes = plotNameTemplates.get(form.plot_name_template);
    preview.innerHTML = '';
    if (attributes) {
      const format = document.createElement('div');
      format.className = 'bb-help';
      format.textContent = `Format: ${describeTemplate(attributes)}`;
      preview.appendChild(format);
    }
    if (!names[0]) return;
    const code = document.createElement('code');
    code.textContent = names[0];
    preview.append('Example: ', code);
    plotNameProblems(names).forEach(problem => {
      const warning = document.createElement('span');
      warning.className = 'ta-warning';
      warning.textContent = problem;
      preview.appendChild(warning);
    });
  }

  function refreshPlotNameTemplates(templates) {
    plotNameTemplates = templates;
    const n = +qs('#num-trials')?.value || 0;
    for (let i = 1; i <= n; i++) {
      const select = qs(`#tplotnametemplate${i}`);
      // a template belongs to one breeding program: drop it when the program changes
      if (select && !lockedTrialForms.has(i) && !templates.has(select.dataset.wanted)) select.dataset.wanted = '';
      populatePlotNameTemplate(i);
    }
  }

  function loadPlotNameTemplates() {
    const programId = selectedBreedingProgram().id;
    const request = ++plotNameTemplatesRequest;
    if (!programId) {
      refreshPlotNameTemplates(new Map());
      return;
    }
    $.ajax({
      url: `/ajax/breeders/program/${programId}/autogenerated_name_metadata`,
      method: 'GET',
      dataType: 'json',
      success: response => {
        if (request === plotNameTemplatesRequest) refreshPlotNameTemplates(plotTemplates(response));
      },
      error: (_, __, error) => {
        console.error('Failed to load plot name templates:', error);
        if (request === plotNameTemplatesRequest) refreshPlotNameTemplates(new Map());
      }
    });
  }

  function openPlotNameTemplateDialog() {
    const programId = selectedBreedingProgram().id;
    if (!programId) {
      notify('Select a breeding program first.');
      return;
    }
    $('#autogenerated_name_metadata_program').val(programId);
    $('#name_type').val('plot').trigger('change');
    $('#add_autogenerated_name_metadata_dialog')
      .data('refresh_callback', loadPlotNameTemplates)
      .modal({ backdrop: false });
  }

  function sanitizeTrialName(name) {
    return String(name || '')
      .trim()
      .replace(/\s+/g, '_')
      .replace(/[\\/:,"*?<>|]+/g, '_')
      .replace(/_+/g, '_')
      .replace(/^_+|_+$/g, '');
  }

  function currentLayoutContext() {
    const validValue = value => {
      const normalized = String(value || '').trim();
      return (normalized && normalized !== 'null' && normalized !== 'undefined') ? normalized : '';
    };
    return {
      locationId: validValue(qs('#farm_dropdown')?.value) || validValue(savedLayoutContext?.farm?.location_id),
      year: validValue(qs('#layout-year')?.value) || validValue(savedLayoutContext?.year),
      season: validValue(qs('#layout-season')?.value) || validValue(savedLayoutContext?.season)
    };
  }

  function isValidLayoutYear(year) {
    const value = String(year || '').trim();
    if (!/^\d{4}$/.test(value)) return false;
    const numericYear = Number(value);
    return numericYear > 1960 && numericYear < 2100;
  }

  function designIsAugmentedRowColumn(value) {
    return value === 'ARC' || value === 'Augmented Row-Column';
  }

  function designIsRowColumn(value) {
    return value === 'RRC' || value === 'Row-Column Design';
  }

  function populateTrialMetadataSelects(scope = document) {
    Array.from(scope.querySelectorAll('select[id^="ttype"]')).forEach(select => {
      const trialIndex = +(select.id.replace('ttype', '') || 0);
      const selected = select.value || select.dataset.pendingValue || lockedTrialForms.get(trialIndex)?.type || '';
      select.innerHTML = '<option value="">Select type</option>';
      availableTrialTypes.forEach(type => {
        select.appendChild(new Option(type.name, type.name));
      });
      if (selected) select.value = selected;
      if (lockedTrialForms.has(trialIndex) || existingProjectTrials.has(trialIndex)) select.disabled = true;
    });

    Array.from(scope.querySelectorAll('select[id^="tdesign"]')).forEach(select => {
      const trialIndex = +(select.id.replace('tdesign', '') || 0);
      const selected = select.value || select.dataset.pendingValue || lockedTrialForms.get(trialIndex)?.design || '';
      select.innerHTML = '<option value="">Select design</option>';
      availableTrialDesigns.forEach(design => {
        select.appendChild(new Option(design.name, design.value));
      });
      if (selected) select.value = selected;
      if (lockedTrialForms.has(trialIndex) || existingProjectTrials.has(trialIndex)) select.disabled = true;
    });
  }

  function isLockedRoot(root) {
    return !!root && lockedTrialRoots.has(root);
  }

  function lockControl(id, locked = true) {
    const el = qs(`#${id}`);
    if (!el) return;
    el.disabled = locked;
    el.readOnly = locked;
    if (window.jQuery) $(`#${id}`).trigger('change.select2');
  }

  function lockLayoutContext(locked = true) {
    layoutContextLocked = locked;
    ['farm_dropdown', 'breeding_program_dropdown', 'layout-year', 'layout-season']
      .forEach(id => lockControl(id, locked));
    // the field can change until one of its trials is in the database
    const fieldLocked = locked && lockedTrialRoots.size > 0;
    ['farm-rows', 'farm-cols', 'unused-rows', 'unused-cols', 'edit-toggle']
      .forEach(id => lockControl(id, fieldLocked));
  }

  function restoreTrialFormValues(form) {
    if (!form) return;
    const i = form.trial_index;
    setInputValue(`tname${i}`, form.name);
    setInputValue(`tdesc${i}`, form.description);
    setSelectValue(`ttype${i}`, form.type);
    setSelectValue(`tdesign${i}`, form.design);
    setSelectValue(`tlayout${i}`, form.layout_type);
    setSelectValue(`grid-direction-horizontal${i}`, form.horizontal_direction);
    setSelectValue(`grid-direction-vertical${i}`, form.vertical_direction);
    setSelectValue(`tstartplot${i}`, form.start_plot_number);
    setSelectValue(`tplotnumbering${i}`, form.plot_numbering);
    setInputValue(`treps${i}`, form.reps);
    setInputValue(`tblocks${i}`, form.blocks);
    setInputValue(`trepsblocks${i}`, form.repsblocks);
    setInputValue(`trows${i}`, form.rows);
    setInputValue(`tcols${i}`, form.cols);
    setInputValue(`tplotwidth${i}`, form.plot_width);
    setInputValue(`tplotlength${i}`, form.plot_length);
    setInputValue(`tblockrows${i}`, form.block_rows);
    setInputValue(`tblockcols${i}`, form.block_cols);
    setInputValue(`tsuperrows${i}`, form.super_rows);
    setInputValue(`tsupercols${i}`, form.super_cols);
    setSelectValue(`ttreatments${i}`, form.treatment_list_id);
    setSelectValue(`tcontrols${i}`, form.control_list_id);
    setPlotNameTemplate(i, form.plot_name_template);
    updatePaletteName(i);
  }

  function lockTrialForm(trialIndex, locked = true) {
    const form = qs(`#tname${trialIndex}`)?.closest('.ta-trial-form');
    if (!form) return;
    form.classList.toggle('ta-locked', locked);
    form.dataset.locked = locked ? '1' : '0';
    form.querySelectorAll('input, textarea, select, button').forEach(el => {
      el.disabled = locked;
      el.readOnly = locked;
    });
    [
      `grid-direction-horizontal${trialIndex}`,
      `grid-direction-vertical${trialIndex}`,
      `rotate-trial-cw${trialIndex}`,
      `rotate-trial-ccw${trialIndex}`
    ].forEach(id => lockControl(id, locked));
    updateExistingTrialFormControls(trialIndex);
  }

  function lockExistingProjectForm(trialIndex) {
    const form = qs(`#tname${trialIndex}`)?.closest('.ta-trial-form');
    if (!form) return;
    form.classList.add('ta-locked');
    form.dataset.existingProject = '1';
    form.querySelectorAll('input, textarea, select, button').forEach(el => {
      el.disabled = true;
      el.readOnly = true;
    });
    updateExistingTrialFormControls(trialIndex);
  }

  function updateExistingTrialFormControls(trialIndex) {
    const form = qs(`#tname${trialIndex}`)?.closest('.ta-trial-form');
    if (!form) return;

    const existingForm = existingProjectTrials.get(+trialIndex) || lockedTrialForms.get(+trialIndex);
    const isExisting = !!(
      existingProjectTrials.has(+trialIndex) ||
      lockedTrialForms.has(+trialIndex) ||
      databaseSavedTrialIndexes.has(String(trialIndex)) ||
      form.dataset.existingProject === '1' ||
      form.dataset.locked === '1' ||
      existingForm?.existing_project_id ||
      existingForm?.project_id
    );
    const generateContainer = form.querySelector('[data-generate-design-container="' + trialIndex + '"]');
    if (generateContainer) {
      if (isExisting) {
        generateContainer.remove();
      } else {
        generateContainer.style.display = '';
        generateContainer.querySelectorAll('button').forEach(button => {
          button.disabled = false;
          button.readOnly = false;
        });
      }
    }

  }

  function lockTrialVisuals(root, locked = true) {
    qsa(`.trial-group[data-root="${root}"]`).forEach(group => {
      group.dataset.locked = locked ? '1' : '0';
      group.draggable = !locked;
      group.classList.toggle('locked-trial', locked);
      group.querySelectorAll('.trial-box').forEach(box => {
        box.draggable = !locked;
      });
      group.querySelectorAll('.remove-btn').forEach(btn => {
        btn.style.display = locked && !userIsCurator ? 'none' : '';
      });
      group.querySelectorAll('.transpose-btn').forEach(btn => {
        btn.style.display = locked ? 'none' : '';
      });
    });
  }

  function lockPlacedTrials(locked = true, roots = null) {
    const allowedRoots = roots ? new Set(roots) : null;
    qsa('.trial-group').forEach(group => {
      if (allowedRoots && !allowedRoots.has(group.dataset.root)) return;
      if (locked) lockedTrialRoots.add(group.dataset.root);
      else lockedTrialRoots.delete(group.dataset.root);
      lockTrialVisuals(group.dataset.root, locked);
      lockTrialForm(+group.dataset.trial, locked);
      const form = serializeTrialForms().find(item => item.trial_index === +group.dataset.trial);
      if (locked && form) lockedTrialForms.set(+group.dataset.trial, form);
    });
  }

  function isDatabaseSavedTrialIndex(trialIndex) {
    return databaseSavedTrialIndexes.has(String(trialIndex));
  }

  function filterLayoutToUnsavedDatabaseTrials(layout) {
    const newPlacedTrials = (layout.placed_trials || []).filter(trial => {
      if (trial.existing_project_id) return true;
      return !isDatabaseSavedTrialIndex(trial.trial_index);
    });
    const newTrialIndexes = new Set(newPlacedTrials.map(trial => String(trial.trial_index)));

    return Object.assign({}, layout, {
      trial_forms: (layout.trial_forms || []).filter(form => newTrialIndexes.has(String(form.trial_index))),
      placed_trials: newPlacedTrials
    });
  }

  function movePlotTooltip(e){
    const tooltip = qs('#plot-hover-tooltip');
    if (!tooltip) return;

    const offset = 14;
    const rect = tooltip.getBoundingClientRect();
    let left = e.clientX + offset;
    let top = e.clientY + offset;

    if (left + rect.width > window.innerWidth) left = e.clientX - rect.width - offset;
    if (top + rect.height > window.innerHeight) top = e.clientY - rect.height - offset;

    tooltip.style.left = `${Math.max(8, left)}px`;
    tooltip.style.top = `${Math.max(8, top)}px`;
  }

  function showPlotTooltip(e){
    showTooltip(plotTooltipHtml(e.currentTarget), e);
  }

  function showGridCellTooltip(e){
    const html = gridCellTooltipHtml(e.currentTarget);
    if (!html) {
      hidePlotTooltip();
      return;
    }
    showTooltip(html, e);
  }

  function showTooltip(html, e){
    let tooltip = qs('#plot-hover-tooltip');
    if (!tooltip) {
      tooltip = document.createElement('div');
      tooltip.id = 'plot-hover-tooltip';
      tooltip.className = 'plot-hover-tooltip';
      document.body.appendChild(tooltip);
    }
    tooltip.innerHTML = html;
    tooltip.style.display = 'block';
    movePlotTooltip(e);
  }

  function hidePlotTooltip(){
    const tooltip = qs('#plot-hover-tooltip');
    if (tooltip) tooltip.style.display = 'none';
  }

  function setPlotLabel(box){
    const plotNumber = basePlotLabel(box);
    box.textContent = box.dataset.fillerAccession ? `${plotNumber}\nF` : plotNumber;
    box.removeAttribute('title');
  }

  function applyPlotVisual(box, baseColour){
    const keep = ['trial-box'];
    if (box.classList.contains('filler-applied')) keep.push('filler-applied');
    box.className = keep.join(' ');

    if (box.dataset.fillerAccession) {
      box.classList.add('filler-applied');
      setPlotLabel(box);
      return;
    }

    if (box.dataset.isControl === '1') {
      box.classList.add('ta-control');
    } else {
      const block = parseInt(box.dataset.block, 10) || 1;
      box.classList.add(block % 2 === 0 ? `${baseColour}-alt` : baseColour);
    }
    setPlotLabel(box);
  }

  function paintCell(cell){
    if (!cell || !cell.dataset.row) return;

    const r = +cell.dataset.row;
    const c = +cell.dataset.col;
    const k = key(r, c);
    const isUnused = cellIsUnused(r, c);
    const isBorder = manualBorders.has(k);
    const filler = fillerPlots.get(k);
    const border = borderPlots.get(k);

    cell.classList.toggle('border-plot', isBorder);
    cell.classList.toggle('filler-plot', !!filler);
    cell.style.backgroundColor = filler ? '#fef3c7' : (isUnused ? '#d1d5db' : '#ffffff');
    cell.style.color = isBorder ? '#065f46' : (filler ? '#78350f' : '');
    cell.textContent = filler ? 'F' : (isBorder ? 'B' : '');
    cell.removeAttribute('title');
  }

  function disablePal(t) { refreshCard(t); }
  function enablePal(t) { refreshCard(t); }

  /******** grid ********/

  /***************************************************************
   *  Virtual-grid renderer  (50 x 50 cell window, cell pool reuse)
   ***************************************************************/
  const VISIBLE_ROWS = 50, VISIBLE_COLS = 50;

  /* DOM scaffolding ------------------------------------------------ */
  const grid     = document.getElementById('farm-grid');
  const viewport = document.createElement('div');
  viewport.id = 'virtual-viewport';
  viewport.style.position      = 'absolute';
  viewport.style.pointerEvents = 'auto';
  viewport.style.zIndex        = '5';
  const headerLayer = document.createElement('div');
  headerLayer.id = 'virtual-header-layer';
  headerLayer.style.position = 'absolute';
  headerLayer.style.left = '0';
  headerLayer.style.top = '0';
  headerLayer.style.pointerEvents = 'none';
  headerLayer.style.zIndex = '40';
  headerLayer.style.overflow = 'hidden';
  (grid.parentElement || grid).appendChild(headerLayer);
  grid.appendChild(viewport);

  /* State ---------------------------------------------------------- */
  let totalRows = 0, totalCols = 0;
  let lastRow   = 0, lastCol   = 0;

  function visibleRowCapacity() {
    return Math.max(1, Math.min(VISIBLE_ROWS, Math.floor((grid.clientHeight - STEP) / STEP)));
  }

  function visibleColCapacity() {
    return Math.max(1, Math.min(VISIBLE_COLS, Math.floor((grid.clientWidth - STEP) / STEP)));
  }

  function maxStartRow() {
    return Math.max(0, totalRows - visibleRowCapacity());
  }

  function maxStartCol() {
    return Math.max(0, totalCols - visibleColCapacity());
  }

  function clampScrollStart(row, col) {
    return {
      row: Math.max(0, Math.min(row, maxStartRow())),
      col: Math.max(0, Math.min(col, maxStartCol()))
    };
  }

  function syncScrollerSize() {
    const scroller = grid.querySelector('.fake-scroller');
    if (!scroller) return;

    scroller.style.position = 'absolute';
    scroller.style.left = '0';
    scroller.style.top = '0';
    scroller.style.pointerEvents = 'none';
    scroller.style.width = `${maxStartCol() * STEP + grid.clientWidth}px`;
    scroller.style.height = `${maxStartRow() * STEP + grid.clientHeight}px`;

    viewport.style.overflow = 'hidden';
    viewport.style.width = grid.clientWidth + 'px';
    viewport.style.height = grid.clientHeight + 'px';
    headerLayer.style.width = grid.clientWidth + 'px';
    headerLayer.style.height = grid.clientHeight + 'px';
    headerLayer.style.left = grid.offsetLeft + 'px';
    headerLayer.style.top = grid.offsetTop + 'px';
  }

  /* One-time cell pool -------------------------------------------- */
  const cellPool = [];
  (function buildPool () {
    const frag = document.createDocumentFragment();
    for (let i = 0; i < VISIBLE_ROWS * VISIBLE_COLS; i++) {
      const d  = document.createElement('div');
      d.className = 'grid-cell';
      d.style.position = 'absolute';
      d.style.width  = `${CELL}px`;
      d.style.height = `${CELL}px`;
      d.addEventListener('click', handleCellClick);
      d.addEventListener('mouseenter', () => {
        if (activeTool()) d.classList.add('hover-preview');
      });
      d.addEventListener('mouseleave', () => d.classList.remove('hover-preview'));
      frag.appendChild(d);
      cellPool.push(d);
    }
    viewport.appendChild(frag);
  })();

  /* row / column label pools */
  const rowLabelContainer = document.createElement('div');
  rowLabelContainer.style.position      = 'absolute';
  rowLabelContainer.style.left = '0';            
  rowLabelContainer.style.top  = `${STEP}px`;    
  rowLabelContainer.style.pointerEvents = 'none';
  headerLayer.appendChild(rowLabelContainer);

  const colLabelContainer = document.createElement('div');
  colLabelContainer.style.position      = 'absolute';
  colLabelContainer.style.left = `${STEP}px`;    
  colLabelContainer.style.top  = '0';            
  colLabelContainer.style.pointerEvents = 'none';
  headerLayer.appendChild(colLabelContainer);

  /* pools the renderer can reuse */
  const rowLabelPool = [], colLabelPool = [];
  for (let i = 0; i < VISIBLE_ROWS; i++) {
    const d = document.createElement('div');
    d.className = 'ta-axis-label';
    d.style.position = 'absolute';
    d.style.width  = `${CELL}px`;
    d.style.height = `${CELL}px`;
    rowLabelContainer.appendChild(d);
    rowLabelPool.push(d);
  }
  for (let i = 0; i < VISIBLE_COLS; i++) {
    const d = document.createElement('div');
    d.className = 'ta-axis-label';
    d.style.position = 'absolute';
    d.style.width  = `${CELL}px`;
    d.style.height = `${CELL}px`;
    colLabelContainer.appendChild(d);
    colLabelPool.push(d);
  }


  /* Render current 50x50 window ----------------------------------- */
  function renderVisibleCells(startRow, startCol) {
    let idx = 0;

    /* rows */
    for (let r = 0; r < VISIBLE_ROWS; r++) {
      const gRow = r + startRow;            // global row index (0-based)

      /* row label (green bar at left) */
      const rl = rowLabelPool[r];
      rl.style.top       = `${r * STEP}px`;
      rl.textContent     = gRow < totalRows ? gRow + 1 : '';

      /* columns inside this visible row */
      for (let c = 0; c < VISIBLE_COLS; c++, idx++) {
        const gCol = c + startCol;          // global col index
        const cell = cellPool[idx];

        /* hide cells that are outside location bounds */
        if (gRow >= totalRows || gCol >= totalCols) {
          cell.style.display = 'none';
          delete cell.dataset.row;
          delete cell.dataset.col;
          continue;
        }

        cell.style.display = 'block';
        cell.style.left = `${(c + 1) * STEP}px`;
        cell.style.top  = `${(r + 1) * STEP}px`;

        /* cache row/col in data attrs for hit tests later */
        if (cell.dataset.row !== String(gRow)) cell.dataset.row = gRow;
        if (cell.dataset.col !== String(gCol)) cell.dataset.col = gCol;

        paintCell(cell);
      }
    }

    /* column labels (green bar on top) */
    for (let c = 0; c < VISIBLE_COLS; c++) {
      const gCol = c + startCol;
      const cl = colLabelPool[c];
      cl.style.left      = `${c * STEP}px`;
      cl.textContent     = gCol < totalCols ? gCol + 1 : '';
    }
  }



  /* Init / resize -------------------------------------------------- */
  function initVirtualGrid(rows, cols) {
    totalRows = rows;
    totalCols = cols;

    /* grid shell */
    grid.style.position = 'relative';
    grid.style.overflow = 'auto';
    grid.style.width  = '100%';
    grid.style.maxWidth = (VISIBLE_COLS * STEP) + 'px';
    grid.style.height = '70vh';
    grid.style.maxHeight = (VISIBLE_ROWS * STEP) + 'px';
    grid.style.boxSizing = 'border-box';
    grid.style.paddingLeft = `${STEP}px`;   
    grid.style.paddingTop  = `${STEP}px`;   

    /* fake scroller div */
    let scroller = grid.querySelector('.fake-scroller');
    if (!scroller) {
      scroller = document.createElement('div');
      scroller.className = 'fake-scroller';
      grid.appendChild(scroller);
    }
    syncScrollerSize();

    /* first draw */
    viewport.style.transform = 'translate(0,0)';
    renderVisibleCells(0, 0);
    lastRow = lastCol = 0;
  }

  /* Scroll handler (rAF throttled) -------------------------------- */
  let needsPaint = false;
  grid.addEventListener('scroll', () => {
    if (needsPaint) return;
    needsPaint = true;
    requestAnimationFrame(() => {
      const rawCol = Math.floor(grid.scrollLeft / STEP);
      const rawRow = Math.floor(grid.scrollTop  / STEP);
      const clamped = clampScrollStart(rawRow, rawCol);
      const newRow = clamped.row;
      const newCol = clamped.col;

      if (rawRow !== newRow) grid.scrollTop = newRow * STEP;
      if (rawCol !== newCol) grid.scrollLeft = newCol * STEP;

      if (newRow !== lastRow || newCol !== lastCol) {
        renderVisibleCells(newRow, newCol);
        viewport.style.transform =
          `translate(${newCol * STEP}px, ${newRow * STEP}px)`;
        rowLabelContainer.style.transform = '';
        colLabelContainer.style.transform = '';
        lastRow = newRow;
        lastCol = newCol;
      }
      needsPaint = false;
    });
  }, { passive: true });


  let gridInitialised = false;

  /* keep these in module scope so we can compare */
  let prevRows = 0, prevCols = 0;

  function drawGrid () {
    /* 1. current values from the UI */
    const rows = +qs('#farm-rows')?.value || 0;
    const cols = +qs('#farm-cols')?.value || 0;

    /* first run? build everything */
    if (!gridInitialised) {
      initVirtualGrid(rows, cols);
      gridInitialised   = true;
      prevRows = rows;  prevCols = cols;
      gridReady = true;                 // for drag-&-drop logic
      return;
    }

    /* dimensions unchanged: just repaint window */
    if (rows === prevRows && cols === prevCols) {
      /* keep scroll position; only redraw visible cells */
      renderVisibleCells(lastRow, lastCol);
      return;
    }

    /* only scroller size changes: quick resize */
    totalRows = rows;
    totalCols = cols;

    /* update fake scroller div */
    syncScrollerSize();

    /* if user shrank the grid and current scroll is out-of-bounds,
       bring it back into range */
    const maxLeft = maxStartCol() * STEP;
    const maxTop  = maxStartRow() * STEP;
    if (grid.scrollLeft > maxLeft) grid.scrollLeft = maxLeft;
    if (grid.scrollTop  > maxTop)  grid.scrollTop  = maxTop;

    /* repaint visible area */
    const clamped = clampScrollStart(
      Math.floor(grid.scrollTop / STEP),
      Math.floor(grid.scrollLeft / STEP)
    );
    const newRow = clamped.row;
    const newCol = clamped.col;
    renderVisibleCells(newRow, newCol);
    viewport.style.transform =
      `translate(${newCol * STEP}px, ${newRow * STEP}px)`;
    rowLabelContainer.style.transform = '';
    colLabelContainer.style.transform = '';
    lastRow = newRow;
    lastCol = newCol;

    /* remember for next call */
    prevRows = rows;
    prevCols = cols;
  }

  /* The grid cannot be measured while its step is hidden: size it when shown */
  function showFieldGrid() {
    const hasSize = +qs('#farm-rows')?.value > 0 && +qs('#farm-cols')?.value > 0;
    qs('#layout-no-size')?.classList.toggle('hidden', hasSize);
    qs('#farm-scroll')?.classList.toggle('hidden', !hasSize);
    prevRows = prevCols = -1;
    drawGrid();
  }

  /* hook UI controls back to the optimised drawGrid() */
  ['farm-rows', 'farm-cols'].forEach(id => {
    const input = qs(`#${id}`);
    const axis = id === 'farm-rows' ? 'row' : 'col';
    input.addEventListener('change', () => {
      const needed = Math.max(0,
        ...qsa('#farm-grid .trial-box').map(box => +box.dataset[axis] + 1),
        ...[...manualBorders].map(k => +k.split(',')[axis === 'row' ? 0 : 1] + 1));
      if (+input.value < needed) {
        input.value = needed;
        notify(`The field needs at least ${needed} ${axis === 'row' ? 'rows' : 'columns'} for what is already placed in it.`);
      }
      drawGrid();
    });
  });

  /* first paint on page load */
  window.addEventListener('load', drawGrid);



  function createCell(r, c) {
    const cell = document.createElement('div');
    cell.className = 'grid-cell';
    cell.dataset.row = r;
    cell.dataset.col = c;

    const k = key(r, c);
    const isUnused = cellIsUnused(r, c);
    const isBorder = manualBorders.has(k);

    cell.style.background = isUnused ? '#d1d5db' : '#ffffff';
    cell.textContent = isBorder ? 'B' : '';
    if (isBorder) cell.classList.add('border-plot');

    cell.onclick = toggleCell;
    cell.addEventListener('mouseenter', e => {
      if (qs('#edit-toggle').checked || qs('#border-toggle').checked) cell.classList.add('hover-preview');
      showGridCellTooltip(e);
    });
    cell.addEventListener('mousemove', movePlotTooltip);
    cell.addEventListener('mouseleave', () => {
      cell.classList.remove('hover-preview');
      hidePlotTooltip();
    });

    return cell;
  }

  function toggleCell(e) {
    handleCellClick(e);
  }

  function handleCellClick(e) {
    if (suppressCellClick) {
      suppressCellClick = false;
      return;
    }

    const cell = e.target.closest('.grid-cell');
    if (!cell || !cell.dataset.row) return;
    const r = +cell.dataset.row;
    const c = +cell.dataset.col;
    const k = key(r, c);

    const tool = activeTool();

    if (!tool) return;

    if (tool === 'unused') {
      if (isCellOccupied(r, c) || manualBorders.has(k)) {
        notify('This plot already contains a trial, filler, or border.');
        return;
      }
      if (cellIsUnused(r, c)) {
        manualBlock.delete(k);
        manualAllow.add(k);
      } else {
        manualAllow.delete(k);
        manualBlock.add(k);
      }
    }

    if (tool === 'border') {
      if (!manualBorders.has(k) && isCellOccupied(r, c)) {
        notify('Borders cannot be placed on trial or filler plots.');
        return;
      }
      if (manualBorders.has(k)) {
        manualBorders.delete(k);
        borderPlots.delete(k);
      } else {
        manualBorders.add(k);
        borderPlots.set(k, { accession: currentBorderAccession() });
      }
    }

    if (tool === 'filler') {
      notify('Select a trial plot to place a filler inside the trial.');
      return;
    }

    paintCell(cell);
    markChanged();
  }

  function applyGridBrush(cell, forceOn = null){
    if (!cell || !cell.dataset.row) return false;

    const r = +cell.dataset.row;
    const c = +cell.dataset.col;
    const k = key(r, c);
    const tool = activeTool();

    if (tool === 'unused') {
      if (isCellOccupied(r, c) || manualBorders.has(k)) return false;
      const makeUnused = forceOn === null ? !cellIsUnused(r, c) : forceOn;
      if (makeUnused) {
        manualAllow.delete(k);
        manualBlock.add(k);
      } else {
        manualBlock.delete(k);
        manualAllow.add(k);
      }
      paintCell(cell);
      markChanged();
      return true;
    }

    if (tool === 'border') {
      if (isCellOccupied(r, c) || cellIsUnused(r, c)) return false;
      const makeBorder = forceOn === null ? !manualBorders.has(k) : forceOn;
      if (makeBorder) {
        manualBorders.add(k);
        borderPlots.set(k, { accession: currentBorderAccession() });
      } else {
        manualBorders.delete(k);
        borderPlots.delete(k);
      }
      paintCell(cell);
      markChanged();
      return true;
    }

    return false;
  }


  /******** trial forms ********/
  function addTrialForm(i, selectedListId = null) {
    const d = document.createElement('div');
    d.className = 'ta-trial-form';
    d.dataset.trial = i;
    const showGenerateDesign = !(existingProjectTrials.has(+i) || lockedTrialForms.has(+i) || databaseSavedTrialIndexes.has(String(i)));
    const generateDesignHtml = showGenerateDesign ? `
      <div class='ta-actions' data-generate-design-container='${i}'>
        <button onclick='generateDesign(${i}, 0, 0, this)' type='button' class='btn btn-primary'>Generate design</button>
        <button type='button' id='tplace${i}' class='btn btn-success hidden'>Place in field</button>
      </div>` : '';
    d.innerHTML = `
      <div class='ta-fields'>
        <label class='ta-wide'>Name
          <input id='tname${i}' class='form-control' />
        </label>
        <label class='ta-wide'>Description
          <textarea id='tdesc${i}' class='form-control' rows='2'></textarea>
        </label>
        <label>Trial Type
          <select id='ttype${i}' class='form-control'>
            <option value="">Loading...</option>
          </select>
        </label>
        <label>Trial Design
          <select id='tdesign${i}' class='form-control'>
            <option value="">Loading...</option>
          </select>
        </label>
      </div>

      <h5>Entries and size</h5>
      <div class='ta-fields'>
        <label class='ta-wide'>Accessions List
          <select id='ttreatments${i}' class='form-control'>
            <option value="">Loading...</option>
          </select>
        </label>
        <label class='ta-wide'>Controls List
          <select id='tcontrols${i}' class='form-control'>
            <option value="">-- Select a list --</option>
          </select>
        </label>
      </div>

      <div id='repsblocks-container${i}' class='ta-fields'>
        <label>Reps
          <input id='treps${i}' type='number' min='1' class='form-control' />
        </label>
        <label>Blocks
          <input id='tblocks${i}' type='number' min='1' class='form-control' />
        </label>
      </div>

      <div id='rowcol-container${i}' class='ta-fields'>
        <label>Rows
          <input id='trows${i}' type='number' value='1' min='1' class='form-control' />
        </label>
        <label>Cols
          <input id='tcols${i}' type='number' value='1' min='1' class='form-control' />
        </label>
      </div>

      <div class='ta-fields'>
        <label>Plot Width
          <input id='tplotwidth${i}' type='number' min='0' step='0.01' class='form-control' />
        </label>
        <label>Plot Length
          <input id='tplotlength${i}' type='number' min='0' step='0.01' class='form-control' />
        </label>
      </div>

      <h5>Plot numbers and names</h5>
      <div class='ta-fields'>
        <label>Layout Type
          <select id='tlayout${i}' class='form-control'>
            <option value="serpentine">Serpentine</option>
            <option value="cartesian">Cartesian</option>
          </select>
        </label>
        <label>Start Plot Number
          <select id='tstartplot${i}' class='form-control'>
            <option value="1">1</option>
            <option value="101">101</option>
            <option value="1001">1001</option>
          </select>
        </label>
        <label class='ta-wide'>Plot Numbering
          <select id='tplotnumbering${i}' class='form-control'>
            <option value="continuous">Continuous across blocks</option>
            <option value="block_prefix">Start with block number</option>
          </select>
        </label>
      </div>

      <div class='ta-plot-names'>
        <div class='ta-plot-names-row'>
          <label>Plot Names
            <select id='tplotnametemplate${i}' class='form-control'></select>
          </label>
          <button type='button' id='tplotnamenew${i}' class='btn btn-default'>New template</button>
        </div>
        <div id='tplotnamepreview${i}' class='ta-plot-name-preview'></div>
      </div>

      ${generateDesignHtml}
    `;

    qs('#trial-details').appendChild(d);
    populateTrialMetadataSelects(d);
    updateExistingTrialFormControls(i);
    qs(`#tplace${i}`)?.addEventListener('click', () => {
      closeDrawer();
      placeAutomatically(i);
    });

    // Plot names
    populatePlotNameTemplate(i);
    qs(`#tplotnametemplate${i}`).addEventListener('change', e => {
      e.target.dataset.wanted = e.target.value;
      updatePlotNamePreview(i);
    });
    qs(`#tplotnamenew${i}`).addEventListener('click', openPlotNameTemplateDialog);
    qs(`#tname${i}`).addEventListener('input', () => {
      updatePaletteName(i);
      updatePlotNamePreview(i);
    });
    ['tstartplot', 'tplotnumbering', 'tlayout'].forEach(id => {
      qs(`#${id}${i}`).addEventListener('change', event => {
        if (event.isTrusted) redrawPlacedTrial(i);
        updatePlotNamePreview(i);
      });
    });

    // Design-specific toggles
    const designSelect = d.querySelector(`#tdesign${i}`);
    const rowcol       = d.querySelector(`#rowcol-container${i}`);
    const repsblocks   = d.querySelector(`#repsblocks-container${i}`);

    designSelect.addEventListener('change', () => {
      const val        = designSelect.value;
      const isRCBD     = val === 'RCBD';
      const isAugRC    = designIsAugmentedRowColumn(val);

      /* REPS / BLOCKS PANEL */
      if (isRCBD) {
        repsblocks.innerHTML = `
          <label>Reps / Blocks
            <input id='trepsblocks${i}' type='number' min='1' value='1'
                   class='form-control' />
          </label>
          <div></div>`;
      } else if (isAugRC) {
        // Augmented row-column: super-rows & super-cols replace reps/blocks
        repsblocks.innerHTML = '';          // nothing needed here
      } else {
        // all other designs (Row-Column, DRRC, etc.)
        repsblocks.innerHTML = `
          <label>Reps
            <input id='treps${i}' type='number' min='1'
                   class='form-control' />
          </label>
          <label>Blocks
            <input id='tblocks${i}' type='number' min='1'
                   class='form-control' />
          </label>`;
      }

      /* ROW / COL PANEL */
      if (isRCBD) {
        rowcol.innerHTML = `
          <label>Number of Rows per Block
            <input id='tblockrows${i}' type='number' min='1' value='1'
                   class='form-control' />
          </label>
          <div></div>`;
      } else if (isAugRC) {
        // four inputs: super-rows, super-cols, rows, cols
        rowcol.innerHTML = `
          <label>Rows per block  
            <input id='tblockrows${i}' type='number' min='1'
                   class='form-control' />
          </label>
          <label>Cols per block
            <input id='tblockcols${i}' type='number' min='1'
                   class='form-control' />
          </label>
          <label>Total rows in trial
            <input id='tsuperrows${i}' type='number' min='1'
                   class='form-control' />
          </label>
          <label>Total cols in trial
            <input id='tsupercols${i}' type='number' min='1'
                   class='form-control' />
          </label>`;
      } else {
        // default two-input panel
        rowcol.innerHTML = `
          <label>Rows
            <input id='trows${i}' type='number' min='1'
                   class='form-control' />
          </label>
          <label>Cols
            <input id='tcols${i}' type='number' min='1'
                   class='form-control' />
          </label>`;
      }
    });


    // Load dropdown lists
    loadTreatmentsList(i, null, function (selectedTreatmentListId) {
      loadControlsList(i, selectedTreatmentListId);
    });

  }

  function loadGlobalFarmDropdown() {
    const $select = $('#farm_dropdown');

    // Show loading state
    $select.html('<option value="">Loading...</option>');

    return $.ajax({
      url: '/ajax/trialallocation/farms',
      method: 'GET',
      dataType: 'json',
      success: function(data) {
        if (!data.success || !Array.isArray(data.farms)) {
          $select.html('<option value="">Failed to load locations</option>');
          return;
        }

        // Populate dropdown
        $select.empty().append('<option value="">-- Select Location --</option>');
        data.farms.forEach(loc => {
          $select.append(`<option value="${loc.location_id}">${loc.name}</option>`);
        });

        if ($select[0]?.dataset.pendingValue) {
          $select.val($select[0].dataset.pendingValue);
        }

        // Initialize Select2 *after* data is populated
        $select.select2({
          placeholder: 'Select a location',
          minimumResultsForSearch: SEARCH_FROM,
          allowClear: true,
          width: '100%',
          dropdownParent: $('#farm_dropdown').closest('div')
        });
        $select.trigger('change.select2');
        if (layoutContextLocked) lockControl('farm_dropdown', true);
      },
      error: function(xhr, status, error) {
        console.error('Failed to load global location list:', error);
        $select.html('<option value="">Failed to load</option>');
      }
    });
  }

  function loadBreedingProgramDropdown() {
    const $select = $('#breeding_program_dropdown');
    if ($select.length === 0) return;

    $select.html('<option value="">Loading...</option>');

    return $.ajax({
      url: '/ajax/trialallocation/breeding_programs',
      method: 'GET',
      dataType: 'json',
      success: function(data) {
        if (!data.success || !Array.isArray(data.programs)) {
          $select.html('<option value="">Failed to load programs</option>');
          return;
        }

        $select.empty().append('<option value="">-- Select Breeding Program --</option>');
        data.programs.forEach(program => {
          $select.append(`<option value="${program.program_id}">${program.name}</option>`);
        });

        $select.select2({
          placeholder: 'Select a breeding program',
          minimumResultsForSearch: SEARCH_FROM,
          allowClear: true,
          width: '100%',
          dropdownParent: $('#breeding_program_dropdown').closest('div')
        });
        if (layoutContextLocked) lockControl('breeding_program_dropdown', true);
      },
      error: function(xhr, status, error) {
        console.error('Failed to load breeding programs:', error);
        $select.html('<option value="">Failed to load</option>');
      }
    });
  }

  function loadSeasonDropdown() {
    const select = qs('#layout-season');
    if (!select) return;

    const selected = select.value;
    select.innerHTML = '<option value="">Loading...</option>';

    return $.ajax({
      url: '/ajax/trialallocation/seasons',
      method: 'GET',
      dataType: 'json',
      success: function(data) {
        select.innerHTML = '<option value="">Select Season</option>';
        const seasons = data.success && Array.isArray(data.seasons) ? data.seasons : [];
        seasons.forEach(season => {
          select.appendChild(new Option(season, season));
        });
        if (selected) select.value = selected;
        if (layoutContextLocked) lockControl('layout-season', true);
      },
      error: function(_, __, error) {
        console.error('Failed to load seasons:', error);
        select.innerHTML = '<option value="">Select Season</option>';
        ['summer', 'winter'].forEach(season => select.appendChild(new Option(season, season)));
        if (selected) select.value = selected;
        if (layoutContextLocked) lockControl('layout-season', true);
      }
    });
  }

  function loadTrialTypes() {
    return $.ajax({
      url: '/ajax/trialallocation/trial_types',
      method: 'GET',
      dataType: 'json',
      success: function(data) {
        availableTrialTypes = data.success && Array.isArray(data.trial_types) ? data.trial_types : [];
        populateTrialMetadataSelects();
      },
      error: function(_, __, error) {
        console.error('Failed to load trial types:', error);
        availableTrialTypes = [];
        populateTrialMetadataSelects();
      }
    });
  }

  function loadTrialDesigns() {
    return $.ajax({
      url: '/ajax/trialallocation/trial_designs',
      method: 'GET',
      dataType: 'json',
      success: function(data) {
        availableTrialDesigns = data.success && Array.isArray(data.trial_designs) ? data.trial_designs : [];
        populateTrialMetadataSelects();
      },
      error: function(_, __, error) {
        console.error('Failed to load trial designs:', error);
        availableTrialDesigns = [];
        populateTrialMetadataSelects();
      }
    });
  }

  function loadExistingTrialsForContext() {
    const select = qs('#existing-trial-select');
    if (!select) return;

    const { locationId, year } = currentLayoutContext();
    if (!locationId || !year) {
      select.innerHTML = '<option value="">Select location and year first</option>';
      if (window.jQuery && $('#existing-trial-select').data('select2')) {
        $('#existing-trial-select').val('').trigger('change.select2');
      }
      return;
    }
    if (!isValidLayoutYear(year)) {
      select.innerHTML = '<option value="">Enter a valid YYYY year</option>';
      if (window.jQuery && $('#existing-trial-select').data('select2')) {
        $('#existing-trial-select').val('').trigger('change.select2');
      }
      return;
    }

    select.innerHTML = '<option value="">Loading trials...</option>';
    $.ajax({
      url: '/ajax/trialallocation/existing_trials',
      method: 'GET',
      dataType: 'json',
      data: { location_id: locationId, year },
      success: function(data) {
        select.innerHTML = '<option value="">Select an existing trial</option>';
        const trials = data.success && Array.isArray(data.trials) ? data.trials : [];
        const placedExistingProjects = placedExistingProjectIds();
        // trials created from this layout are already in it
        const createdHere = new Set([...lockedTrialForms.values()].map(form => sanitizeTrialName(form.name)));
        trials
          .filter(trial => !placedExistingProjects.has(String(trial.trial_id)))
          .filter(trial => !createdHere.has(trial.name))
          .forEach(trial => {
            const option = new Option(trial.name, trial.trial_id);
            option.dataset.name = trial.name || '';
            option.dataset.description = trial.description || '';
            option.dataset.design = trial.design || '';
            option.dataset.type = trial.type || '';
            option.dataset.breedingProgramId = trial.breeding_program_id || '';
            option.dataset.breedingProgramName = trial.breeding_program_name || '';
            select.appendChild(option);
          });

        if (window.jQuery) {
          const $select = $('#existing-trial-select');
          if ($select.data('select2')) $select.select2('destroy');
          $select.select2({
            placeholder: 'Select an existing trial',
            minimumResultsForSearch: SEARCH_FROM,
            allowClear: true,
            width: '100%',
            // outside the label, which would send clicks in the list back to the field
            dropdownParent: $select.closest('.ta-existing')
          });
        }
      },
      error: function(_, __, error) {
        console.error('Failed to load existing trials:', error);
        select.innerHTML = '<option value="">Could not load existing trials</option>';
      }
    });
  }

  function selectedExistingTrialAlreadyAdded(projectId) {
    return placedExistingProjectIds().has(String(projectId));
  }

  function placedExistingProjectIds() {
    const ids = new Set();
    existingProjectTrials.forEach(trial => {
      if (trial.project_id) ids.add(String(trial.project_id));
      if (trial.existing_project_id) ids.add(String(trial.existing_project_id));
    });
    lockedTrialForms.forEach(form => {
      if (form.existing_project_id) ids.add(String(form.existing_project_id));
      if (form.project_id) ids.add(String(form.project_id));
    });
    qsa('.trial-group').forEach(group => {
      const trialIndex = +group.dataset.trial;
      const existingProjectId = existingProjectTrials.get(trialIndex)?.project_id ||
        lockedTrialForms.get(trialIndex)?.existing_project_id ||
        group.dataset.existingProjectId ||
        '';
      if (existingProjectId) ids.add(String(existingProjectId));
    });
    return ids;
  }

  function addExistingTrialToPalette() {
    const select = qs('#existing-trial-select');
    const projectId = select?.value || '';
    if (!projectId) {
      notify('Select an existing trial first.');
      return;
    }
    if (selectedExistingTrialAlreadyAdded(projectId)) {
      notify('This existing trial is already included in the layout.');
      return;
    }

    const option = select.selectedOptions?.[0];
    const btn = qs('#add-existing-trial-btn');
    if (btn) {
      btn.disabled = true;
      btn.textContent = 'Adding...';
    }

    $.ajax({
      url: '/ajax/trialallocation/existing_trial_design',
      method: 'GET',
      dataType: 'json',
      data: { trial_id: projectId },
      success: function(response) {
        if (!response.success || !response.trial) {
          notify(response.error || 'Could not load the selected trial design.');
          return;
        }

        const trial = response.trial;
        const index = (+qs('#num-trials')?.value || 0) + 1;
        const form = {
          trial_index: index,
          project_id: String(projectId),
          existing_project_id: String(projectId),
          name: trial.name || option?.dataset.name || `Trial ${index}`,
          description: trial.description || option?.dataset.description || '',
          type: option?.dataset.type || '',
          design: option?.dataset.design || '',
          layout_type: 'serpentine',
          horizontal_direction: 'ltr',
          vertical_direction: 'ttb',
          start_plot_number: '1',
          plot_numbering: 'continuous',
          plot_width: '',
          plot_length: '',
          reps: '',
          blocks: '',
          repsblocks: '',
          rows: trial.n_row || '',
          cols: trial.n_col || '',
          block_rows: '',
          block_cols: '',
          super_rows: '',
          super_cols: '',
          treatment_list_id: '',
          control_list_id: ''
        };

        existingProjectTrials.set(index, form);
        databaseSavedTrialIndexes.add(String(index));
        trialDesignCache[index] = {
          design_file: '',
          param_file: '',
          design: trial.design || [],
          n_row: trial.n_row || 1,
          n_col: trial.n_col || Math.max(1, (trial.design || []).length),
          existing_project_id: String(projectId)
        };

        appendTrial(index);
        restoreTrialFormValues(form);
        lockExistingProjectForm(index);
        refreshCard(index);
        markChanged();
        closeDrawer();
        loadExistingTrialsForContext();
        notify(`"${form.name}" is in the list. Drag it into the field, or click Place.`, 'success');
      },
      error: function(xhr, __, error) {
        console.error('Failed to add existing trial:', error, xhr?.responseText);
        notify('Could not add the selected existing trial.');
      },
      complete: function() {
        if (btn) {
          btn.disabled = false;
          btn.textContent = 'Add to layout';
        }
      }
    });
  }


  /******** trial cards ********/
  function trialRoot(i) {
    return qs(`.trial-group[data-trial="${i}"]`)?.dataset.root || null;
  }

  function trialState(i) {
    const root = trialRoot(i);
    if (root && isLockedRoot(root)) return 'database';
    if (root) return 'placed';
    return trialDesignCache[i] ? 'ready' : 'design';
  }

  function addPaletteBox(i) {
    const card = document.createElement('div');
    card.className = 'ta-palette';
    card.dataset.card = i;
    card.innerHTML = `
      <div id="palette${i}" class="ta-palette-head" data-trial="${i}">
        <span class="ta-palette-swatch ${colourFor(i)}">${i}</span>
        <div class="ta-palette-title">
          <div id="palettename${i}" class="ta-palette-name"></div>
          <span class="ta-palette-status"></span>
          <span class="ta-palette-size bb-help"></span>
        </div>
        <button type="button" class="close" title="Remove trial from the layout" aria-label="Remove trial ${i}">&times;</button>
      </div>
      <div class="ta-palette-body">
        <div class="ta-palette-actions">
          <button type="button" class="btn btn-default btn-xs" data-act="edit"></button>
          <button type="button" class="btn btn-success btn-xs" data-act="place">Place</button>
          <button type="button" class="btn btn-default btn-xs" data-act="show">Show in field</button>
        </div>
        <div class="ta-palette-controls">
          <label>Horizontal
            <select id="grid-direction-horizontal${i}" class="form-control input-sm">
              <option value="ltr">Left to right</option>
              <option value="rtl">Right to left</option>
            </select>
          </label>
          <label>Vertical
            <select id="grid-direction-vertical${i}" class="form-control input-sm">
              <option value="ttb">Top to bottom</option>
              <option value="btt">Bottom to top</option>
            </select>
          </label>
          <button type="button" id="rotate-trial-cw${i}" class="btn btn-default btn-xs" title="Rotate clockwise">&#8635; Rotate</button>
          <button type="button" id="rotate-trial-ccw${i}" class="btn btn-default btn-xs" title="Rotate counter-clockwise">&#8634; Rotate</button>
        </div>
      </div>`;
    qs('#trial-boxes').appendChild(card);

    const head = card.querySelector('.ta-palette-head');
    head.ondragstart = startDrag;
    head.ondragend = endDrag;
    card.querySelector('.close').addEventListener('click', () => {
      const root = trialRoot(i);
      if (root && isLockedRoot(root)) handleRemoveTrialRoot(root, i);
      else removeTrialFromList(i);
    });
    card.querySelector('[data-act="edit"]').addEventListener('click', () => openTrial(i));
    card.querySelector('[data-act="place"]').addEventListener('click', () => placeAutomatically(i));
    card.querySelector('[data-act="show"]').addEventListener('click', () => showTrialInField(i));
    qs(`#rotate-trial-cw${i}`).addEventListener('click', () => rotateTrialFromPalette(i, 'cw'));
    qs(`#rotate-trial-ccw${i}`).addEventListener('click', () => rotateTrialFromPalette(i, 'ccw'));
    qs(`#grid-direction-horizontal${i}`).addEventListener('change', event => {
      if (event.isTrusted) redrawPlacedTrial(i);
    });
    updatePaletteName(i);
    refreshCard(i);
  }

  function refreshCard(i) {
    const card = qs(`[data-card="${i}"]`);
    if (!card) return;
    const state = trialState(i);
    const [label, pill] = {
      database: ['In database', 'bb-pill-ok'],
      placed: ['Placed', 'bb-pill-ok'],
      ready: ['Ready to place', 'bb-pill-warn'],
      design: ['Needs a design', 'bb-pill-bad']
    }[state];
    const status = card.querySelector('.ta-palette-status');
    status.className = `ta-palette-status bb-pill ${pill}`;
    status.textContent = label;

    const plots = qsa(`.trial-group[data-trial="${i}"] .trial-box`).length || designRows(trialDesignCache[i]?.design).length;
    card.querySelector('.ta-palette-size').textContent = plots ? `${plots} plots` : '';
    const placed = state === 'placed' || state === 'database';
    const fixed = state === 'database' || existingProjectTrials.has(i);
    card.querySelector('.ta-palette-head').draggable = state === 'ready';
    card.querySelector('[data-act="edit"]').textContent = fixed ? 'Details' : (state === 'design' ? 'Fill in and design' : 'Edit');
    card.querySelector('[data-act="place"]').classList.toggle('hidden', state !== 'ready');
    card.querySelector('[data-act="show"]').classList.toggle('hidden', !placed);
    card.querySelector('.ta-palette-controls').classList.toggle('hidden', state === 'design' || state === 'database');
    card.querySelector('.close').classList.toggle('hidden', state === 'database' && !userIsCurator);
    card.classList.toggle('selected', !!selectedRoot && trialRoot(i) === selectedRoot);
    qs(`#tplace${i}`)?.classList.toggle('hidden', state !== 'ready');
  }

  function updatePaletteName(i) {
    const label = qs(`#palettename${i}`);
    if (!label) return;
    label.textContent = qs(`#tname${i}`)?.value || `Trial ${i}`;
    label.title = label.textContent;
    if (qs('#ta-drawer').dataset.trial === String(i)) qs('#ta-drawer-title').textContent = label.textContent;
  }

  /******** trial editor ********/
  function drawerIsOpen() {
    return qs('#ta-drawer').classList.contains('open');
  }

  function openDrawer(title, trialIndex = '') {
    const drawer = qs('#ta-drawer');
    drawer.dataset.trial = trialIndex;
    qs('#ta-drawer-title').textContent = title;
    qs('#ta-existing-panel').style.display = trialIndex ? 'none' : '';
    qsa('.ta-trial-form').forEach(form => form.classList.toggle('active', form.dataset.trial === String(trialIndex)));
    drawer.classList.add('open');
    drawer.setAttribute('aria-hidden', 'false');
    drawer.querySelector('.ta-drawer-body').scrollTop = 0;
  }

  function closeDrawer() {
    const drawer = qs('#ta-drawer');
    drawer.classList.remove('open');
    drawer.setAttribute('aria-hidden', 'true');
    drawer.dataset.trial = '';
  }

  function openTrial(i) {
    openDrawer(qs(`#tname${i}`)?.value || `Trial ${i}`, i);
    const name = qs(`#tname${i}`);
    if (name && !name.disabled && !name.value) setTimeout(() => name.focus(), 200);
  }

  /******** open layout: bar, changes and field use ********/
  function layoutIsDefined() {
    const { locationId, year } = currentLayoutContext();
    const missing = [];
    if (!locationId) missing.push('the location');
    if (!isValidLayoutYear(year)) missing.push('a valid year');
    if (!(+qs('#farm-rows').value > 0) || !(+qs('#farm-cols').value > 0)) missing.push('the field size');
    if (!missing.length) return true;
    showStartPanel('new');
    notify(`Enter ${missing.join(', ')} first, or open a saved layout.`);
    return false;
  }

  function showStartPanel(name) {
    qsa('[data-start]').forEach(button => button.classList.toggle('on', button.dataset.start === name));
    qsa('[data-start-panel]').forEach(panel => {
      panel.style.display = panel.dataset.startPanel === name ? '' : 'none';
    });
  }

  function markChanged() {
    if (applyingSavedLayout) return;
    unsavedChanges = true;
    refreshWorkspace();
  }

  function markUnchanged() {
    unsavedChanges = false;
    refreshWorkspace();
  }

  let refreshRequested = false;
  function refreshWorkspace() {
    if (refreshRequested) return;
    refreshRequested = true;
    requestAnimationFrame(() => {
      refreshRequested = false;
      drawWorkspace();
    });
  }

  function drawWorkspace() {
    const n = +qs('#num-trials').value || 0;
    for (let i = 1; i <= n; i++) refreshCard(i);
    qs('#ta-no-trials').classList.toggle('hidden', n > 0);

    const { locationId, year, season } = currentLayoutContext();
    const selectedText = id => {
      const select = qs(id);
      return select.value ? select.selectedOptions[0].textContent : '';
    };
    const open = !!savedLayoutContext;
    const location = selectedText('#farm_dropdown') || savedLayoutContext?.farm?.name || '';
    qs('#ta-bar').classList.toggle('hidden', !locationId || !year || (!open && currentStep() === 1));
    qs('#ta-bar-name').textContent = [location, year, season].filter(Boolean).join(DOT);
    qs('#ta-bar-info').textContent = [
      selectedBreedingProgram().id ? selectedBreedingProgram().name : '',
      `field ${qs('#farm-rows').value || 0} ${TIMES} ${qs('#farm-cols').value || 0}`,
      `${n} trial${n === 1 ? '' : 's'}`
    ].filter(Boolean).join(DOT);
    const status = qs('#ta-bar-status');
    status.className = `bb-pill ${unsavedChanges || !open ? 'bb-pill-warn' : 'bb-pill-ok'}`;
    if (!open) status.textContent = 'Not saved yet';
    else if (unsavedChanges) status.textContent = 'Unsaved changes';
    else status.textContent = lastSavedAt ? `Saved ${lastSavedAt.toLocaleString([], { dateStyle: 'medium', timeStyle: 'short' })}` : 'Saved';
    qs('#delete-layout-btn').classList.toggle('hidden', !open || !userIsCurator);
    qs('#ta-start-new').textContent = open ? 'Details of the open layout' : 'Start a new layout';
    qs('#ta-start-new-text').textContent = open ? 'Location, year, season and field size' : 'Choose the location, year, season and field size';

    const waiting = Array.from({ length: n }, (_, index) => index + 1).filter(i => trialRoot(i) && trialState(i) !== 'database').length;
    const create = qs('#save-trials-db-btn');
    if (!create.dataset.saving) {
      create.disabled = !waiting;
      create.querySelector('.ta-label').textContent = waiting ? `Create trials in database (${waiting})` : 'Create trials in database';
    }
    drawFieldUse();
    updateHint(n);
  }

  function updateHint(n) {
    let hint = 'Click a trial to select it, then drag it or use the arrow keys. Shift + arrow moves five plots.';
    if (qs('#edit-toggle').checked) hint = 'Click or drag over plots to mark them as unused, or to free them again.';
    else if (qs('#border-toggle').checked) hint = 'Click or drag over free plots to add or remove borders.';
    else if (n && !qs('.trial-group')) hint = 'Drag a trial from the list into the field, or click Place.';
    qs('#layout-hint').textContent = hint;
  }

  function drawFieldUse() {
    const use = fieldUse();
    const box = qs('#ta-usage');
    box.innerHTML = '';
    if (!use.total) return;
    const parts = [
      ['Trials', use.treatments + use.checks + use.fillers, '#2b7a4b'],
      ['Borders', use.borders, '#6ee7b7'],
      ['Unused', use.unused, '#9ca3af'],
      ['Free', use.free, '#e5e7eb']
    ];
    const bar = document.createElement('div');
    bar.className = 'ta-usage-bar';
    const text = document.createElement('div');
    text.className = 'ta-usage-text';
    parts.forEach(([name, plots, colour]) => {
      const share = 100 * plots / use.total;
      const part = document.createElement('span');
      part.style.width = `${share}%`;
      part.style.background = colour;
      bar.appendChild(part);
      const item = document.createElement('span');
      item.innerHTML = `<i class="ta-swatch" style="background:${colour}"></i>${name}: <b>${plots}</b> plots (${share.toFixed(share && share < 10 ? 1 : 0)}%)`;
      text.appendChild(item);
    });
    box.append(bar, text);
  }

  function rotateTrialFromPalette(i, direction = 'cw') {
    const roots = [...new Set(qsa(`.trial-group[data-trial="${i}"]`).map(group => group.dataset.root))];
    if (!roots.length) {
      notify('Place this trial in the grid before rotating it.');
      return;
    }

    const root = roots[0];
    if (isLockedRoot(root)) {
      notify('This trial is part of a saved layout and cannot be rotated.');
      return;
    }

    transposeTrial(root, direction);
  }

  /******** getting lists **********/
  function loadTreatmentsList(i, selectedListId = null, onSelectedCallback = null) {
    const $select = $(`#ttreatments${i}`);
    if ($select.length === 0) return;

    $select.html(`<option value="">Loading...</option>`);

    $.ajax({
      url: '/ajax/trialallocation/accession_lists',
      method: 'GET',
      dataType: 'json',
      success: function(data) {
        if (!data.success) {
          $select.html(`<option value="">Failed to load</option>`);
          notify("Could not load Accessions List");
          return;
        }

        const pendingValue = selectedListId || $select[0].dataset.pendingValue || lockedTrialForms.get(i)?.treatment_list_id || '';
        $select.empty().append(`<option value="">-- Select a list --</option>`);

        data.lists.forEach(function(list) {
          const selected = (pendingValue && String(list.list_id) === String(pendingValue)) ? 'selected' : '';
          const label = `${list.name} (${list.is_public ? 'Public' : 'Private'})`;
          $select.append(`<option value="${list.list_id}" ${selected}>${label}</option>`);
        });

        //Attach change listener to trigger control refresh
        $select.off('change').on('change', function () {
          const selectedTreatmentsList = $(this).val();
          if (onSelectedCallback) {
            onSelectedCallback(selectedTreatmentsList);
          }
        });

        if ($select.data('select2')) $select.select2('destroy');
        $select.select2({
          placeholder: 'Select an accessions list',
          minimumResultsForSearch: SEARCH_FROM,
          allowClear: true,
          width: '100%',
          dropdownParent: $select.closest('label')
        });
        if (pendingValue) {
          $select.val(String(pendingValue)).trigger('change');
        }
        if (lockedTrialForms.has(i) || existingProjectTrials.has(i)) {
          $select.prop('disabled', true).trigger('change.select2');
        }

        // Optional: trigger callback if pre-selected
        if (pendingValue && onSelectedCallback && $select.val() !== String(pendingValue)) {
          onSelectedCallback(pendingValue);
        }
      },
      error: function(xhr, status, error) {
        console.error("Error loading Accessions List:", status, error);
        $select.html(`<option value="">Failed to load</option>`);
        notify("Error loading Accessions List.");
      }
    });
  }

  function loadControlsList(i, excludeListId = null) {
    const $select = $(`#tcontrols${i}`);
    if ($select.length === 0) return;

    const chosen = $select.val();
    $select.html(`<option value="">Loading...</option>`);

    $.ajax({
      url: '/ajax/trialallocation/accession_lists',
      method: 'GET',
      dataType: 'json',
      success: function(data) {
        if (!data.success) {
          $select.html(`<option value="">Failed to load</option>`);
          notify("Could not load Controls List");
          return;
        }

        const pendingValue = chosen || $select[0].dataset.pendingValue || lockedTrialForms.get(i)?.control_list_id || '';
        $select.empty().append(`<option value="">-- Select a list --</option>`);

        data.lists.forEach(function(list) {
          const label = `${list.name} (${list.is_public ? 'Public' : 'Private'})`;
          $select.append(`<option value="${list.list_id}">${label}</option>`);
        });

        if (pendingValue) {
          $select.val(String(pendingValue));
        }
        if ($select.data('select2')) $select.select2('destroy');
        $select.select2({
          placeholder: 'Select a controls list',
          minimumResultsForSearch: SEARCH_FROM,
          allowClear: true,
          width: '100%',
          dropdownParent: $select.closest('label')
        });
        if (pendingValue) {
          $select.trigger('change');
        }
        if (lockedTrialForms.has(i) || existingProjectTrials.has(i)) {
          $select.prop('disabled', true).trigger('change.select2');
        }
      },
      error: function(xhr, status, error) {
        console.error("Error loading Controls List:", status, error);
        $select.html(`<option value="">Failed to load</option>`);
        notify("Error loading Controls List.");
      }
    });
  }

  /******** Generate trial Design *************/
  function setGenerateButton(btn, state, text) {
    if (!btn) return;
    btn.classList.remove('btn-default', 'btn-primary', 'btn-danger');
    btn.classList.add(state);
    btn.textContent = text;
  }

  window.generateDesign = function(i, rowStart = 0, colStart = 0, btn) {
    const formEl = qs('#tname' + i)?.closest('.ta-trial-form');
    if (existingProjectTrials.has(+i) || lockedTrialForms.has(+i) || databaseSavedTrialIndexes.has(String(i)) || formEl?.dataset.existingProject === '1' || formEl?.dataset.locked === '1') {
      if (btn) btn.disabled = true;
      notify('Generate Design is not available for existing saved trials.');
      return;
    }
    const design  = $(`#tdesign${i}`).val();
    const layoutType = $(`#tlayout${i}`).val();
    const isRCBD  = design === 'RCBD';
    const isAugRC = designIsAugmentedRowColumn(design);

    if (btn && btn.textContent.includes('again')) {
      delete trialDesignCache[i];
    }

    const trial = {
      name:             $(`#tname${i}`).val(),
      description:      $(`#tdesc${i}`).val(),
      type:             $(`#ttype${i}`).val(),
      design:           design,
      treatment_list_id:$(`#ttreatments${i}`).val(),
      control_list_id:  $(`#tcontrols${i}`).val(),
      layout_type:      layoutType,
      horizontal_direction: $(`#grid-direction-horizontal${i}`).val(),
      vertical_direction:   $(`#grid-direction-vertical${i}`).val(),
      start_plot_number:    parseInt($(`#tstartplot${i}`).val()) || 1,
      plot_numbering:       $(`#tplotnumbering${i}`).val(),
      plot_width:           $(`#tplotwidth${i}`).val(),
      plot_length:          $(`#tplotlength${i}`).val(),

      // reps / blocks logic
      reps: parseInt($(`#treps${i}`).val()) || 0,
      blocks: isRCBD ? (parseInt($(`#trepsblocks${i}`).val()) || 0) : (isAugRC ? 0 : parseInt($(`#tblocks${i}`).val())   || 0),

      // super-row / super-col only for AugRC
      rows_in_field: isAugRC ? parseInt($(`#tsuperrows${i}`).val()) || 0 : 0,
      cols_in_field: isAugRC ? parseInt($(`#tsupercols${i}`).val()) || 0 : 0,
      rows_per_block: isAugRC ? parseInt($(`#tblockrows${i}`).val()) || 0 : 0,
      cols_per_block: isAugRC ? parseInt($(`#tblockcols${i}`).val()) || 0 : 0,

      // rows / cols in the whole trial
      rows: isRCBD ? parseInt($(`#tblockrows${i}`).val()) || 0 : parseInt($(`#trows${i}`).val())      || 0,
      cols: parseInt($(`#tcols${i}`).val()) || 0       // same input for all designs
    };


    // Reset state before AJAX
    setGenerateButton(btn, 'btn-primary', 'Generating...');

    return $.ajax({
      url: '/ajax/trialallocation/generate_design',
      method: 'POST',
      data: {
        trial: JSON.stringify(trial)
      }
    }).done(function(response) {
      if (!response.success) {
        setGenerateButton(btn, 'btn-danger', 'Try again');
        notify(response.error || 'Error generating design.', 'error');
        return;
      }
      setGenerateButton(btn, 'btn-default', 'Generate again');
      trialDesignCache[i] = {
          design_file: response.design_file,
          param_file: response.param_file,
          design: response.design,
          n_row: response.n_row,
          n_col: response.n_col
      }
      if (trialRoot(i)) redrawPlacedTrial(i, trialDesignCache[i]);
      updatePlotNamePreview(i);
      markChanged();
      notify(`Design ready: ${designRows(response.design).length} plots.`, 'success');
    }).fail(function(err) {
      setGenerateButton(btn, 'btn-danger', 'Try again');
      console.error('Design generation failed:', err);
      const response = err?.responseJSON || {};
      notify(response.error || 'Error generating design.');
    });
  };



  /******** drag & drop ********/
  function startDrag(e){
    const el = e.target.closest('.trial-group') || e.target;
    const fromPal = el.id.startsWith('palette');
    if (!fromPal && isLockedRoot(el.dataset.root)) {
      e.preventDefault();
      notify('This trial is part of a saved layout and cannot be moved.');
      return;
    }
    const tn = el.dataset.trial;
    e.dataTransfer.setData('text/plain', tn);
    e.dataTransfer.effectAllowed = 'move';
    if (fromPal) {
      const design = trialDesignCache[tn];
      if (!design) {
        e.preventDefault();
        return;
      }
      dragged = { tn, src: 'pal', root: null, offX: 0, offY: 0, total: design.n_row * design.n_col, colsWanted: design.n_col };
      return;
    }

    const root = el.dataset.root;
    const parts = qsa(`.trial-group[data-root="${root}"]`);
    const point = gridPoint(e);
    dragged = {
      tn,
      src: 'grid',
      root,
      // half a cell, so the trial goes to the nearest plot
      offX: point.x - (+parts[0].dataset.anchorCol + 1) * STEP - STEP / 2,
      offY: point.y - (+parts[0].dataset.anchorRow + 1) * STEP - STEP / 2,
      total: qsa(`.trial-group[data-root="${root}"] .trial-box`).length,
      colsWanted: +parts[0].dataset.colsWanted
    };
  }

  function endDrag() {
    dragged = null;
    clearGhost();
  }

  // Position of the mouse in the field, whatever the zoom and the scroll
  function gridPoint(e) {
    const rect = farmGridEl.getBoundingClientRect();
    const zoom = rect.width / farmGridEl.offsetWidth || 1;
    return {
      x: (e.clientX - rect.left) / zoom + farmGridEl.scrollLeft,
      y: (e.clientY - rect.top) / zoom + farmGridEl.scrollTop
    };
  }

  function dropCell(e) {
    const point = gridPoint(e);
    return {
      row: Math.floor((point.y - dragged.offY) / STEP) - 1,
      col: Math.floor((point.x - dragged.offX) / STEP) - 1
    };
  }

  function planTrial({ tn, total, colsWanted, rowStart, colStart, ignoreRoot }) {
    const occupied = occupiedCells(ignoreRoot);
    return planCells({
      total,
      colsWanted,
      rowStart,
      colStart,
      rowStep: trialLayoutSettings(tn).verticalDir === 'btt' ? -1 : 1,
      rows: totalRows,
      cols: totalCols,
      isBlocked: (r, c) => occupied.has(key(r, c)),
      isSkipped: cellIsUnusedNow()
    });
  }

  // cellIsUnused for many cells: the lists of rows and columns are read once
  function cellIsUnusedNow() {
    const rows = new Set(intList('unused-rows'));
    const cols = new Set(intList('unused-cols'));
    return (r, c) => {
      const k = key(r, c);
      if (manualAllow.has(k)) return false;
      return manualBlock.has(k) || rows.has(r) || cols.has(c);
    };
  }

  function occupiedCells(ignoreRoot = null) {
    const occupied = new Set([...manualBorders, ...fillerPlots.keys()]);
    qsa('.trial-group').forEach(group => {
      if (ignoreRoot && group.dataset.root === ignoreRoot) return;
      group.querySelectorAll('.trial-box').forEach(box => occupied.add(key(box.dataset.row, box.dataset.col)));
    });
    return occupied;
  }

  function clearGhost() {
    qsa('.ta-ghost').forEach(el => el.remove());
  }

  // Shows where the dragged trial would go
  function drawGhost(e) {
    if (!dragged) return;
    const { row, col } = dropCell(e);
    if (dragged.at === key(row, col)) return;
    dragged.at = key(row, col);
    clearGhost();
    const plan = planTrial({ ...dragged, rowStart: row, colStart: col, ignoreRoot: dragged.root });
    let cells = plan.coords;
    if (plan.error) {
      // the plain footprint, inside the field
      cells = Array.from({ length: dragged.total }, (_, index) => [
        row + Math.floor(index / dragged.colsWanted),
        col + index % dragged.colsWanted
      ]).filter(([r, c]) => r >= 0 && c >= 0 && r < totalRows && c < totalCols);
    }
    const segments = [];
    cells.forEach(([r, c]) => {
      const last = segments[segments.length - 1];
      if (last && last.row === r && last.col + last.length === c) last.length++;
      else segments.push({ row: r, col: c, length: 1 });
    });
    segments.forEach(segment => {
      const ghost = document.createElement('div');
      ghost.className = `ta-ghost${plan.error ? ' bad' : ''}`;
      ghost.style.left = `${(segment.col + 1) * STEP}px`;
      ghost.style.top = `${(segment.row + 1) * STEP}px`;
      ghost.style.width = `${segment.length * STEP - GAP}px`;
      farmGridEl.appendChild(ghost);
    });
  }

  function placeAutomatically(i) {
    const design = trialDesignCache[i];
    if (!design || trialRoot(i)) return;
    const occupied = occupiedCells();
    const unused = cellIsUnusedNow();
    const spot = findFreeSpot({
      rows: totalRows,
      cols: totalCols,
      height: design.n_row,
      width: design.n_col,
      isTaken: (r, c) => occupied.has(key(r, c)) || unused(r, c)
    });
    if (!spot) {
      notify(`There is no free space of ${design.n_row} rows ${TIMES} ${design.n_col} columns. Drag the trial where you want it, or change the field.`);
      return;
    }
    const fromBottom = trialLayoutSettings(i).verticalDir === 'btt';
    if (placeNewTrial(i, spot.row + (fromBottom ? design.n_row - 1 : 0), spot.col)) showTrialInField(i);
  }

  function showTrialInField(i) {
    const root = trialRoot(i);
    if (!root) return;
    const boxes = qsa(`.trial-group[data-root="${root}"] .trial-box`);
    grid.scrollTo({
      top: Math.max(0, Math.min(...boxes.map(box => +box.dataset.row)) - 1) * STEP,
      left: Math.max(0, Math.min(...boxes.map(box => +box.dataset.col)) - 1) * STEP
    });
    selectTrial(root);
    qs('#farm-scroll').scrollIntoView({ block: 'nearest', behavior: 'smooth' });
  }

  // Draws a placed trial again in the same position: with the current settings, or with a new design
  function redrawPlacedTrial(i, newDesign = null) {
    const root = trialRoot(i);
    if (!root || isLockedRoot(root)) return;
    const first = qs(`.trial-group[data-root="${root}"]`);
    const design = newDesign ? designRows(newDesign.design) : placedDesign(root);
    placeTrial({
      tn: i,
      rowsWanted: newDesign ? newDesign.n_row : +first.dataset.rowsWanted,
      colsWanted: newDesign ? newDesign.n_col : +first.dataset.colsWanted,
      total: newDesign ? newDesign.n_row * newDesign.n_col : design.length,
      rowStart: +first.dataset.anchorRow,
      colStart: +first.dataset.anchorCol,
      colour: colourFor(i),
      rootId: root,
      ignoreRoot: root,
      design
    });
  }

  function placedDesign(root) {
    return qsa(`.trial-group[data-root="${root}"] .trial-box`)
      .sort((a, b) => +a.dataset.designIndex - +b.dataset.designIndex)
      .map(box => ({
        plot_id: box.dataset.plotId,
        plot_name: box.dataset.plotName,
        plot_number: box.dataset.plotNumber,
        original_plot_number: box.dataset.originalPlotNumber || box.dataset.plotNumber,
        block: box.dataset.block,
        rep: box.dataset.rep,
        accession_name: box.dataset.accessionName,
        is_control: box.dataset.isControl
      }));
  }

  function handleDrop(e) {
    e.preventDefault();
    if (!dragged) return;
    const { tn, src, root, total, colsWanted } = dragged;
    const { row, col } = dropCell(e);
    endDrag();
    if (!gridReady || row < 0 || col < 0) return;

    if (src === 'pal') {
      placeNewTrial(tn, row, col);
      return;
    }
    placeTrial({
      tn,
      rowsWanted: +qs(`.trial-group[data-root="${root}"]`).dataset.rowsWanted,
      colsWanted,
      total,
      rowStart: row,
      colStart: col,
      colour: colourFor(tn),
      rootId: root,
      ignoreRoot: root,
      design: placedDesign(root)
    });
  }

  function placeNewTrial(tn, row, col) {
    const name   = qs(`#tname${tn}`)?.value || `Trial ${tn}`;
    const colour = colourFor(tn);

    const cached = trialDesignCache[tn];
    const coords = placeTrial({
      tn,
      rowsWanted: cached.n_row,
      colsWanted: cached.n_col,
      total: cached.n_row * cached.n_col,
      rowStart: row,
      colStart: col,
      colour,
      rootId: null,
      ignoreRoot: null,
      design: cached.design
    });
    if (!coords || !coords.length) return false;
    // existing trials, and designs of a saved layout, have no design file
    if (!cached.design_file) return true;

    // write the coordinates in the design file, then read the blocks and checks from it
    $.ajax({
      url: '/ajax/trialallocation/save_coordinates',
      method: 'POST',
      data: {
        trial: JSON.stringify({
          trial_name: name,
          trial_id: tn,
          breeding_program_id: $('#breeding_program_dropdown').val(),
          coordinates: coords,
          design_file: cached.design_file,
          param_file: cached.param_file,
          r_output: cached.r_output
        })
      }
    }).done(response => {
      if (response.success) recolorTrialPlots(tn, cached.design_file, colour);
      else console.warn('Save failed: ' + response.error);
    }).fail((xhr, status, error) => {
      console.error('Error saving coordinates:', error);
    });
    return true;
  }

  const farmGridEl = qs('#farm-grid');
  farmGridEl.addEventListener('dragover', e => {
    e.preventDefault();
    drawGhost(e);
  });
  farmGridEl.addEventListener('dragleave', e => {
    if (farmGridEl.contains(e.relatedTarget)) return;
    clearGhost();
    if (dragged) dragged.at = null;
  });
  document.addEventListener('dragend', endDrag);
  farmGridEl.addEventListener('drop', handleDrop);

  function selectTrial(root){
    if (isLockedRoot(root)) {
      selectedRoot = null;
      qsa('.trial-group').forEach(g => g.classList.remove('selected-trial'));
      refreshWorkspace();
      return;
    }
    selectedRoot = root;
    qsa('.trial-group').forEach(g => {
      g.classList.toggle('selected-trial', !!root && g.dataset.root === root);
    });
    refreshWorkspace();
  }

  async function handleTrialPlotClick(e){
    if (activeTool() !== 'filler') return;
    e.preventDefault();
    e.stopPropagation();

    const box = e.currentTarget;
    const root = box.closest('.trial-group')?.dataset.root;
    if (isLockedRoot(root)) {
      notify('This trial is part of a saved layout and cannot be changed.');
      return;
    }
    const useStandard = qs('#standard-filler-toggle')?.checked;
    const standard = qs('#filler-accession')?.value.trim() || '';
    let accession = standard;

    if (!useStandard || !accession) {
      accession = await chooseFillerAccession(box.dataset.fillerAccession || standard || '');
      if (accession === null) return;
      accession = accession.trim();
    }

    if (!accession) {
      delete box.dataset.fillerAccession;
      box.classList.remove('filler-applied');
    } else {
      box.dataset.fillerAccession = accession;
      box.classList.add('filler-applied');
    }

    applyPlotVisual(box, colourFor(box.closest('.trial-group')?.dataset.trial || 1));
    markChanged();
  }

  function rootCells(root){
    const cells = [];
    qsa(`.trial-group[data-root="${root}"]`).forEach(group => {
      const gr = +group.dataset.row;
      const gc = +group.dataset.col;
      group.querySelectorAll('.trial-box').forEach((box, i) => {
        if (box.classList.contains('filler-box')) return;
        const row = Number(box.dataset.row);
        const col = Number(box.dataset.col);
        cells.push({
          row: Number.isNaN(row) ? gr : row,
          col: Number.isNaN(col) ? gc + i : col
        });
      });
    });
    return cells;
  }

  function canMoveRoot(root, dRow, dCol){
    const parts = qsa(`.trial-group[data-root="${root}"]`);
    if (!parts.length) return false;

    const startRow = +(parts[0].dataset.anchorRow || Math.min(...parts.map(g => +g.dataset.row))) + dRow;
    const startCol = +(parts[0].dataset.anchorCol || Math.min(...parts.map(g => +g.dataset.col))) + dCol;

    return startRow >= 0 && startCol >= 0;
  }

  function moveSelectedTrial(dRow, dCol){
    if (!selectedRoot || isLockedRoot(selectedRoot) || !canMoveRoot(selectedRoot, dRow, dCol)) return false;

    const parts = qsa(`.trial-group[data-root="${selectedRoot}"]`);
    if (!parts.length) return false;

    const first = parts[0];
    const tn = first.dataset.trial;
    const design = placedDesign(selectedRoot);
    const coords = placeTrial({
      tn,
      rowsWanted: +first.dataset.rowsWanted || Math.max(...parts.map(groupHeight)),
      colsWanted: +first.dataset.colsWanted || design.length,
      total: design.length,
      rowStart: +(first.dataset.anchorRow || Math.min(...parts.map(g => +g.dataset.row))) + dRow,
      colStart: +(first.dataset.anchorCol || Math.min(...parts.map(g => +g.dataset.col))) + dCol,
      colour: colourFor(tn),
      rootId: selectedRoot,
      ignoreRoot: selectedRoot,
      design
    });

    return !!(coords && coords.length);
  }

  document.addEventListener('keydown', e => {
    if (currentStep() !== 2 || drawerIsOpen() || !selectedRoot || ['INPUT', 'TEXTAREA', 'SELECT'].includes(e.target.tagName)) return;

    const jump = e.shiftKey ? 5 : 1;
    const delta = {
      ArrowUp:    [-jump, 0],
      ArrowDown:  [ jump, 0],
      ArrowLeft:  [0, -jump],
      ArrowRight: [0,  jump]
    }[e.key];

    if (!delta) return;
    e.preventDefault();
    moveSelectedTrial(delta[0], delta[1]);
  });

  /******** Placing Trial ********/
  function placeTrial({
    tn,
    rowsWanted, colsWanted, total,
    rowStart, colStart,
    colour, rootId,
    ignoreRoot,
    design
  }) {
    const root   = rootId || nextRootId();
    const settings = trialLayoutSettings(tn);
    let plotDesign = designRows(design);
    const fillerByPlot = new Map();

    if (rootId) {
      qsa(`.trial-group[data-root="${rootId}"] .trial-box[data-filler-accession]`).forEach(box => {
        if (box.dataset.plotNumber) fillerByPlot.set(box.dataset.plotNumber, box.dataset.fillerAccession);
      });
    }

    while (plotDesign.length < total) {
      plotDesign.push({
        plot_number: plotDesign.length + 1,
        block: 1,
        is_control: 0,
        accession_name: ''
      });
    }

    const { coords, error } = planTrial({ tn, total, colsWanted, rowStart, colStart, ignoreRoot });
    if (error) {
      notify(error);
      return;
    }

    if (rootId) {
      qsa(`.trial-group[data-root="${rootId}"]`).forEach(el => el.remove());
    }

    if (!existingProjectTrials.has(Number(tn))) {
      plotDesign = assignPlotNumbers(plotDesign, settings);
    }
    const ordered = orderedCells(coords, colsWanted, settings);
    const designIndexByKey = new Map();
    ordered.forEach(([coordRow, coordCol], index) => {
      designIndexByKey.set(key(coordRow, coordCol), index);
    });

    /* group consecutive cells into segments so each visual row
       becomes a single `.trial-group` div for efficient DOM use  */
    const rowsMap = {};
    coords.forEach(([rr, cc]) => ((rowsMap[rr] = rowsMap[rr] || []).push(cc)));

    Object.entries(rowsMap).forEach(([rr, cols]) => {
      cols.sort((a, b) => a - b);
      let s = cols[0];
      for (let i = 1; i <= cols.length; i++) {
        if (i === cols.length || cols[i] !== cols[i - 1] + 1) {
          createSeg(+rr, s, cols[i - 1]);
          s = cols[i];
        }
      }
    });
    selectTrial(root);

    /* helper - draw one contiguous horizontal segment */
    function createSeg(rr, start, end) {
      const seg = end - start + 1;
      const g   = document.createElement('div');

      g.className     = 'trial-group';
      g.dataset.trial = tn;
      g.dataset.root  = root;
      g.dataset.row   = rr;
      g.dataset.col   = start;
      g.dataset.rowsWanted = rowsWanted;
      g.dataset.colsWanted = colsWanted;
      g.dataset.anchorRow = rowStart;
      g.dataset.anchorCol = colStart;

      g.style.left  = `${(start + 1) * STEP}px`;
      g.style.top   = `${(rr    + 1) * STEP}px`;
      g.style.width = `${seg * STEP - GAP}px`;
      g.style.height= `${CELL}px`;
      g.style.gridTemplateColumns = `repeat(${seg}, ${CELL}px)`;

      g.draggable    = true;
      g.ondragstart  = startDrag;
      g.tabIndex     = 0;
      g.addEventListener('click', e => {
        e.stopPropagation();
        selectTrial(root);
      });

      /* individual plot boxes */
      for (let i = 0; i < seg; i++) {
        const col = start + i;
        const designIndex = designIndexByKey.get(key(rr, col));
        const meta = plotDesign[designIndex] || {};
        const b = document.createElement('div');
        b.className    = 'trial-box';
        b.draggable    = true;
        b.ondragstart  = startDrag;
        b.dataset.row  = rr;          // for recoloring later
        b.dataset.col  = col;
        b.dataset.designIndex = designIndex;
        b.dataset.plotId = meta.plot_id || '';
        b.dataset.plotName = meta.plot_name || '';
        b.dataset.plotNumber = meta.plot_number || (designIndex + 1);
        b.dataset.originalPlotNumber = meta.original_plot_number || meta.plot_number || (designIndex + 1);
        b.dataset.block = meta.block || 1;
        b.dataset.rep = meta.rep || '';
        b.dataset.isControl = String(meta.is_control || 0);
        b.dataset.accessionName = meta.accession_name || '';
        if (fillerByPlot.has(b.dataset.plotNumber)) {
          b.dataset.fillerAccession = fillerByPlot.get(b.dataset.plotNumber);
          b.classList.add('filler-applied');
        }
        b.addEventListener('click', handleTrialPlotClick);
        b.addEventListener('mouseenter', showPlotTooltip);
        b.addEventListener('mousemove', movePlotTooltip);
        b.addEventListener('mouseleave', hidePlotTooltip);
        applyPlotVisual(b, colour);
        g.appendChild(b);
      }

      /* one remove button per root group */
      if (!qs(`[data-root="${root}"] .remove-btn`)) {
        appendRemoveButton(g, root);

        /* rotate button (one per root) */
        const tp = document.createElement('div');
        tp.className = 'transpose-btn';
        tp.textContent = 'R';
        tp.title = 'Rotate trial clockwise';
        tp.onclick = () => transposeTrial(root, 'cw');
        g.appendChild(tp);
      }

      qs('#farm-grid').appendChild(g);
    }
    updatePlotNamePreview(+tn);
    markChanged();
    return ordered.map(([row, col], index) => ({
      row: row + 1,
      col: col + 1,
      plot_number: plotDesign[index]?.plot_number || (index + 1)
    }));
  }


  function recolorTrialPlots(trialId, designPath, baseColour) {

    $.ajax({
      url: '/ajax/trialallocation/get_design',
      method: 'GET',
      dataType: 'text',
      data: { trial_path: designPath },

      success: txt => {
        const lines  = txt.trim().split('\n');
        const header = lines.shift().split('\t');

        const idx = k => header.indexOf(k);
        const bI = idx('block'), rI = idx('row_number'),
              cI = idx('col_number'), ctlI = idx('is_control'),
              pI = idx('plots'), aI = idx('all_entries');

        if ([bI, rI, cI, ctlI].includes(-1)) {
          console.error('Design file missing columns');  return;
        }

        lines.forEach((l, designIndex) => {
          const f   = l.split('\t');
          const blk = +f[bI];              // 1-based block number
          const ctl = +f[ctlI] === 1;

          const box = document.querySelector(
            `.trial-group[data-trial="${trialId}"] .trial-box[data-design-index="${designIndex}"]`
          );
          if (!box) return;

          box.dataset.block = blk || 1;
          box.dataset.isControl = ctl ? '1' : '0';
          if (pI !== -1) box.dataset.originalPlotNumber = f[pI] || (designIndex + 1);
          if (aI !== -1) box.dataset.accessionName = f[aI] || '';
          applyPlotVisual(box, baseColour);
        });
      },

      error: (_, __, err) => console.error('Recolor failed:', err)
    });
  }

  function plotBoxMeta(box) {
    const meta = {
      row: Number(box.dataset.row),
      col: Number(box.dataset.col),
      designIndex: Number(box.dataset.designIndex) || 0,
      plotNumber: box.dataset.plotNumber || '',
      plotId: box.dataset.plotId || '',
      plotName: box.dataset.plotName || '',
      originalPlotNumber: box.dataset.originalPlotNumber || box.dataset.plotNumber || '',
      block: box.dataset.block || 1,
      rep: box.dataset.rep || '',
      isControl: box.dataset.isControl || '0',
      accessionName: box.dataset.accessionName || ''
    };
    if (box.dataset.fillerAccession) meta.fillerAccession = box.dataset.fillerAccession;
    return meta;
  }

  function rotatedTrialCells(root, direction) {
    const boxes = qsa(`.trial-group[data-root="${root}"] .trial-box`)
      .map(plotBoxMeta)
      .filter(cell => !Number.isNaN(cell.row) && !Number.isNaN(cell.col));

    if (!boxes.length) return null;

    const rows = boxes.map(cell => cell.row);
    const cols = boxes.map(cell => cell.col);
    const minR = Math.min(...rows);
    const minC = Math.min(...cols);
    const maxR = Math.max(...rows);
    const maxC = Math.max(...cols);
    const curH = maxR - minR + 1;
    const curW = maxC - minC + 1;

    const cells = boxes.map(cell => {
      const relR = cell.row - minR;
      const relC = cell.col - minC;
      const rotated = Object.assign({}, cell);

      if (direction === 'ccw') {
        rotated.row = minR + (curW - 1 - relC);
        rotated.col = minC + relR;
      } else {
        rotated.row = minR + relC;
        rotated.col = minC + (curH - 1 - relR);
      }

      return rotated;
    });

    return {
      minR,
      minC,
      rowsWanted: curW,
      colsWanted: curH,
      cells
    };
  }

  function rotationHasConflict(cells, ignoreRoot) {
    return cells.some(cell => {
      if (cell.row < 0 || cell.col < 0 || cell.row >= totalRows || cell.col >= totalCols) return true;
      const k = key(cell.row, cell.col);
      if (cellIsUnused(cell.row, cell.col) || manualBorders.has(k) || fillerPlots.has(k)) return true;
      return qsa('.trial-box').some(box => {
        const group = box.closest('.trial-group');
        if (group?.dataset.root === ignoreRoot) return false;
        return Number(box.dataset.row) === cell.row && Number(box.dataset.col) === cell.col;
      });
    });
  }

  function drawTrialFromCells({ root, tn, rowStart, colStart, rowsWanted, colsWanted, colour, cells }) {
    qsa(`.trial-group[data-root="${root}"]`).forEach(el => el.remove());

    const rowsMap = {};
    cells.forEach(cell => {
      if (!rowsMap[cell.row]) rowsMap[cell.row] = [];
      rowsMap[cell.row].push(cell);
    });

    Object.entries(rowsMap).forEach(([row, rowCells]) => {
      rowCells.sort((a, b) => a.col - b.col);
      let segment = [];

      rowCells.forEach(cell => {
        if (segment.length && cell.col !== segment[segment.length - 1].col + 1) {
          createCellSegment(+row, segment);
          segment = [];
        }
        segment.push(cell);
      });

      if (segment.length) createCellSegment(+row, segment);
    });

    selectTrial(root);

    function createCellSegment(row, segmentCells) {
      const start = segmentCells[0].col;
      const seg = segmentCells.length;
      const g = document.createElement('div');

      g.className = 'trial-group';
      g.dataset.trial = tn;
      g.dataset.root = root;
      g.dataset.row = row;
      g.dataset.col = start;
      g.dataset.rowsWanted = rowsWanted;
      g.dataset.colsWanted = colsWanted;
      g.dataset.anchorRow = rowStart;
      g.dataset.anchorCol = colStart;

      g.style.left = `${(start + 1) * STEP}px`;
      g.style.top = `${(row + 1) * STEP}px`;
      g.style.width = `${seg * STEP - GAP}px`;
      g.style.height = `${CELL}px`;
      g.style.gridTemplateColumns = `repeat(${seg}, ${CELL}px)`;

      g.draggable = true;
      g.ondragstart = startDrag;
      g.tabIndex = 0;
      g.addEventListener('click', e => {
        e.stopPropagation();
        selectTrial(root);
      });

      segmentCells.forEach(cell => {
        const b = document.createElement('div');
        b.className = 'trial-box';
        b.draggable = true;
        b.ondragstart = startDrag;
        b.dataset.row = cell.row;
        b.dataset.col = cell.col;
        b.dataset.designIndex = cell.designIndex;
        b.dataset.plotId = cell.plotId || '';
        b.dataset.plotName = cell.plotName || '';
        b.dataset.plotNumber = cell.plotNumber || (cell.designIndex + 1);
        b.dataset.originalPlotNumber = cell.originalPlotNumber || cell.plotNumber || (cell.designIndex + 1);
        b.dataset.block = cell.block || 1;
        b.dataset.rep = cell.rep || '';
        b.dataset.isControl = String(cell.isControl || 0);
        b.dataset.accessionName = cell.accessionName || '';
        if (cell.fillerAccession) {
          b.dataset.fillerAccession = cell.fillerAccession;
          b.classList.add('filler-applied');
        }
        b.addEventListener('click', handleTrialPlotClick);
        b.addEventListener('mouseenter', showPlotTooltip);
        b.addEventListener('mousemove', movePlotTooltip);
        b.addEventListener('mouseleave', hidePlotTooltip);
        applyPlotVisual(b, colour);
        g.appendChild(b);
      });

      if (!qs(`[data-root="${root}"] .remove-btn`)) {
        appendRemoveButton(g, root);

        const tp = document.createElement('div');
        tp.className = 'transpose-btn';
        tp.textContent = 'R';
        tp.title = 'Rotate trial clockwise';
        tp.onclick = () => transposeTrial(root, 'cw');
        g.appendChild(tp);
      }

      qs('#farm-grid').appendChild(g);
    }
  }

  /* Rotate 90 degrees in either direction around the current footprint. */
  function transposeTrial(root, direction = 'cw'){
    if (isLockedRoot(root)) {
      notify('This trial is part of a saved layout and cannot be changed.');
      return;
    }
    const parts = [...document.querySelectorAll(`.trial-group[data-root="${root}"]`)];
    if(!parts.length) return;

    const rotation = rotatedTrialCells(root, direction === 'ccw' ? 'ccw' : 'cw');
    if (!rotation || rotationHasConflict(rotation.cells, root)) {
      notify('Cannot rotate - no free space at current position.');
      return;
    }

    const tn = parts[0].dataset.trial;
    const colour = colourFor(tn);
    drawTrialFromCells({
      root,
      tn,
      rowStart: rotation.minR,
      colStart: rotation.minC,
      rowsWanted: rotation.rowsWanted,
      colsWanted: rotation.colsWanted,
      colour,
      cells: rotation.cells
    });
    markChanged();
  }




  /******** selection drag for unused & borders (logic unchanged) ********/
  let isDragging=false;
  let brushForceOn=null;
  let brushedCells = new Set();
  qs('#farm-grid').addEventListener('mousedown',e=>{
    const cell=e.target.closest('.grid-cell');
    if(!cell||!cell.dataset.row) return;
    const tool = activeTool();
    if(tool !== 'unused' && tool !== 'border') return;
    isDragging=true;
    suppressCellClick = true;
    const r = +cell.dataset.row;
    const c = +cell.dataset.col;
    brushForceOn = tool === 'border' ? !manualBorders.has(key(r, c)) : !cellIsUnused(r, c);
    brushedCells = new Set();
    brushedCells.add(key(r, c));
    applyGridBrush(cell, brushForceOn);
    e.preventDefault();
  });

  qs('#farm-grid').addEventListener('mousemove', e => {
    if (!isDragging) return;
    const cell = e.target.closest('.grid-cell');
    if (!cell || !cell.dataset.row) return;
    const k = key(+cell.dataset.row, +cell.dataset.col);
    if (brushedCells.has(k)) return;
    brushedCells.add(k);
    applyGridBrush(cell, brushForceOn);
  });

  document.addEventListener('mouseup', e => {
    isDragging = false;
    brushForceOn = null;
    brushedCells = new Set();
  });



  /******** reposition helper ********/
  function repositionTrials(){ qsa('.trial-group').forEach(g=>{
    g.style.left = `${(+g.dataset.col+1)*STEP}px`;
    g.style.top  = `${(+g.dataset.row+1)*STEP}px`;
  }); }

  /******** boot ********/
  function makeTrials(preferredForms = null){
    // a trial just added has no form yet: it starts with the defaults
    const formSource = preferredForms || serializeTrialForms().filter(form => qs(`#tname${form.trial_index}`));
    const currentForms = new Map(formSource.map(form => [form.trial_index, form]));
    qs('#trial-details').innerHTML='';
    qs('#trial-boxes').innerHTML='';
    const lockedMax = lockedTrialForms.size ? Math.max(...lockedTrialForms.keys()) : 0;
    const existingMax = existingProjectTrials.size ? Math.max(...existingProjectTrials.keys()) : 0;
    const n = Math.max(+qs('#num-trials')?.value || 0, lockedMax, existingMax);
    setInputValue('num-trials', n);
    closeDrawer();
    for(let i=1;i<=n;i++){
      addTrialForm(i);
      addPaletteBox(i);
      if (lockedTrialForms.has(i)) {
        restoreTrialFormValues(lockedTrialForms.get(i));
        lockTrialForm(i, true);
      }
      if (existingProjectTrials.has(i)) {
        restoreTrialFormValues(existingProjectTrials.get(i));
        lockExistingProjectForm(i);
      } else if (!lockedTrialForms.has(i) && currentForms.has(i)) {
        restoreTrialFormValues(currentForms.get(i));
      }
      refreshCard(i);
    }
    if (layoutContextLocked) lockLayoutContext(true);
  }

  function appendTrial(i) {
    setInputValue('num-trials', i);
    addTrialForm(i);
    addPaletteBox(i);
  }

  function addTrialFromButton() {
    const next = (+qs('#num-trials')?.value || 0) + 1;
    appendTrial(next);
    markChanged();
    openTrial(next);
  }

  function updateUnusedRowHighlights(rowList) {
    const cols = +qs('#farm-cols')?.value || 0;
    for (let r = 0; r < +qs('#farm-rows')?.value || 0; r++) {
      for (let c = 0; c < cols; c++) {
        const cell = qs(`.grid-cell[data-row="${r}"][data-col="${c}"]`);
        if (!cell) continue;
        paintCell(cell);
      }
    }
  }

  function updateUnusedColHighlights(colList) {
    const rows = +qs('#farm-rows')?.value || 0;
    for (let c = 0; c < +qs('#farm-cols')?.value || 0; c++) {
      for (let r = 0; r < rows; r++) {
        const cell = qs(`.grid-cell[data-row="${r}"][data-col="${c}"]`);
        if (!cell) continue;
        paintCell(cell);
      }
    }
  }

  function setInputValue(id, value) {
    const el = qs(`#${id}`);
    if (el && value !== undefined && value !== null) el.value = value;
  }

  function setSelectValue(id, value) {
    const el = qs(`#${id}`);
    if (!el || value === undefined || value === null) return;
    const normalized = String(value);
    el.dataset.pendingValue = normalized;
    el.value = normalized;
    el.dispatchEvent(new Event('change', { bubbles: true }));
    if (window.jQuery) $(`#${id}`).trigger('change.select2');
  }

  function serializeSet(set) {
    return Array.from(set).map(k => {
      const [row, col] = k.split(',').map(Number);
      return { row: row + 1, col: col + 1 };
    });
  }

  function serializeBorders() {
    return Array.from(manualBorders).map(k => {
      const [row, col] = k.split(',').map(Number);
      return {
        row: row + 1,
        col: col + 1,
        accession: borderPlots.get(k)?.accession || ''
      };
    });
  }

  function serializeTrialForm(i) {
    // a trial in the database keeps what was saved, e.g. a list this user cannot see
    if (lockedTrialForms.has(i)) return Object.assign({}, lockedTrialForms.get(i), { trial_index: i });
    return {
      trial_index: i,
      name: qs(`#tname${i}`)?.value || '',
      description: qs(`#tdesc${i}`)?.value || '',
      type: qs(`#ttype${i}`)?.value || '',
      design: qs(`#tdesign${i}`)?.value || '',
      layout_type: qs(`#tlayout${i}`)?.value || '',
      horizontal_direction: qs(`#grid-direction-horizontal${i}`)?.value || 'ltr',
      vertical_direction: qs(`#grid-direction-vertical${i}`)?.value || 'ttb',
      start_plot_number: qs(`#tstartplot${i}`)?.value || '',
      plot_name_template: qs(`#tplotnametemplate${i}`)?.dataset.wanted || '',
      plot_numbering: qs(`#tplotnumbering${i}`)?.value || '',
      treatment_list_id: qs(`#ttreatments${i}`)?.value || '',
      control_list_id: qs(`#tcontrols${i}`)?.value || '',
      reps: qs(`#treps${i}`)?.value || '',
      blocks: qs(`#tblocks${i}`)?.value || '',
      repsblocks: qs(`#trepsblocks${i}`)?.value || '',
      rows: qs(`#trows${i}`)?.value || '',
      cols: qs(`#tcols${i}`)?.value || '',
      plot_width: qs(`#tplotwidth${i}`)?.value || '',
      plot_length: qs(`#tplotlength${i}`)?.value || '',
      block_rows: qs(`#tblockrows${i}`)?.value || '',
      block_cols: qs(`#tblockcols${i}`)?.value || '',
      super_rows: qs(`#tsuperrows${i}`)?.value || '',
      super_cols: qs(`#tsupercols${i}`)?.value || '',
      existing_project_id: existingProjectTrials.get(i)?.project_id || lockedTrialForms.get(i)?.existing_project_id || ''
    };
  }

  function serializeTrialForms() {
    const n = +qs('#num-trials')?.value || 0;
    const trials = [];

    for (let i = 1; i <= n; i++) {
      trials.push(serializeTrialForm(i));
    }

    return trials;
  }

  function serializePlot(box) {
    return {
      row: (+box.dataset.row || 0) + 1,
      col: (+box.dataset.col || 0) + 1,
      design_index: +box.dataset.designIndex || 0,
      plot_id: box.dataset.plotId || '',
      plot_name: box.dataset.plotName || '',
      plot_number: box.dataset.plotNumber || '',
      original_plot_number: box.dataset.originalPlotNumber || '',
      rep: box.dataset.rep || '',
      block: box.dataset.block || '',
      is_control: box.dataset.isControl || '0',
      accession_name: box.dataset.accessionName || '',
      filler_accession: box.dataset.fillerAccession || ''
    };
  }

  function serializePlacedTrials() {
    const roots = {};

    qsa('.trial-group').forEach(group => {
      const root = group.dataset.root;
      if (!roots[root]) {
        const trialIndex = +group.dataset.trial;
        roots[root] = {
          root,
          trial_index: trialIndex,
          existing_project_id: existingProjectTrials.get(trialIndex)?.project_id || lockedTrialForms.get(trialIndex)?.existing_project_id || '',
          anchor_row: (+group.dataset.anchorRow || 0) + 1,
          anchor_col: (+group.dataset.anchorCol || 0) + 1,
          in_database: isDatabaseSavedTrialIndex(trialIndex),
          rows_wanted: +group.dataset.rowsWanted || 0,
          cols_wanted: +group.dataset.colsWanted || 0,
          plots: []
        };
      }

      group.querySelectorAll('.trial-box').forEach(box => {
        roots[root].plots.push(serializePlot(box));
      });
    });

    return Object.values(roots).map(trial => {
      trial.plots.sort((a, b) => a.design_index - b.design_index);
      return trial;
    });
  }

  function collectLayoutJson() {
    const farm = qs('#farm_dropdown');
    const breedingProgram = qs('#breeding_program_dropdown');
    const validValue = value => {
      const normalized = String(value || '').trim();
      return (normalized && normalized !== 'null' && normalized !== 'undefined') ? normalized : '';
    };
    const selectedValue = el => validValue(el?.value || el?.selectedOptions?.[0]?.value);
    const fallbackFarm = savedLayoutContext?.farm || {};
    const fallbackBreedingProgram = savedLayoutContext?.breeding_program || {};
    const farmLocationId = selectedValue(farm) || validValue(fallbackFarm.location_id);
    const breedingProgramId = selectedValue(breedingProgram) || validValue(fallbackBreedingProgram.program_id);
    const year = String(qs('#layout-year')?.value || savedLayoutContext?.year || '').trim();
    const season = String(qs('#layout-season')?.value || savedLayoutContext?.season || '').trim();

    return {
      schema_version: 1,
      saved_at: new Date().toISOString(),
      year,
      season,
      breeding_program: {
        program_id: breedingProgramId,
        name: breedingProgramId ? (breedingProgram?.selectedOptions?.[0]?.textContent || fallbackBreedingProgram.name || '') : ''
      },
      farm: {
        location_id: farmLocationId,
        name: farmLocationId ? (farm?.selectedOptions?.[0]?.textContent || fallbackFarm.name || '') : ''
      },
      field: {
        rows: +qs('#farm-rows')?.value || 0,
        cols: +qs('#farm-cols')?.value || 0
      },
      unused_rows: qs('#unused-rows')?.value || '',
      unused_cols: qs('#unused-cols')?.value || '',
      manual_block: serializeSet(manualBlock),
      manual_allow: serializeSet(manualAllow),
      manual_borders: serializeBorders(),
      filler_plots: Array.from(fillerPlots.entries()).map(([k, v]) => {
        const [row, col] = k.split(',').map(Number);
        return { row: row + 1, col: col + 1, accession: v.accession };
      }),
      planting_settings: plantingSettings(),
      trial_forms: serializeTrialForms(),
      placed_trials: serializePlacedTrials()
    };
  }

  function trialDisplayName(layout, trialIndex) {
    const form = (layout.trial_forms || []).find(item => String(item.trial_index) === String(trialIndex)) || {};
    return sanitizeTrialName(form.name) || `Trial_${trialIndex}`;
  }

  function chartColour(index) {
    // the trial colours of trialallocation.css
    const palette = ['#fba9a9', '#a0c9fc', '#fde58f', '#85e0c2', '#cdb4f6', '#fdc08a', '#8fdcec', '#f5a9d4'];
    return palette[index % palette.length];
  }

  function drawPieChart(canvas, legend, rows) {
    if (!canvas || !legend) return;
    const ctx = canvas.getContext('2d');
    const width = canvas.width;
    const height = canvas.height;
    ctx.clearRect(0, 0, width, height);
    legend.innerHTML = '';

    const data = rows.filter(row => Number(row.value) > 0);
    const total = data.reduce((sum, row) => sum + Number(row.value), 0);
    if (!total) {
      ctx.fillStyle = '#6b7280';
      ctx.font = '16px sans-serif';
      ctx.textAlign = 'center';
      ctx.fillText('No layout data to display', width / 2, height / 2);
      return;
    }

    const cx = width / 2;
    const cy = height / 2;
    const radius = Math.min(width, height) * 0.38;
    let start = -Math.PI / 2;

    data.forEach(row => {
      const slice = (Number(row.value) / total) * Math.PI * 2;
      ctx.beginPath();
      ctx.moveTo(cx, cy);
      ctx.arc(cx, cy, radius, start, start + slice);
      ctx.closePath();
      ctx.fillStyle = row.color;
      ctx.fill();
      ctx.strokeStyle = '#ffffff';
      ctx.lineWidth = 2;
      ctx.stroke();
      start += slice;
    });

    data.forEach(row => {
      const pct = ((Number(row.value) / total) * 100).toFixed(1);
      const item = document.createElement('div');
      item.className = 'ta-legend-item';
      item.innerHTML = `
        <span class="ta-swatch" style="background:${row.color}"></span>
        <span>${row.label}: ${row.value} (${pct}%)</span>
      `;
      legend.appendChild(item);
    });
  }

  // Number of plots of each kind in the field
  function fieldUse() {
    const rows = +qs('#farm-rows').value || 0;
    const cols = +qs('#farm-cols').value || 0;
    const use = { total: rows * cols, treatments: 0, checks: 0, fillers: 0, borders: manualBorders.size, unused: 0 };
    qsa('#farm-grid .trial-box').forEach(box => {
      if (box.dataset.fillerAccession) use.fillers++;
      else if (box.dataset.isControl === '1') use.checks++;
      else use.treatments++;
    });
    const unused = cellIsUnusedNow();
    for (let r = 0; r < rows; r++) {
      for (let c = 0; c < cols; c++) if (unused(r, c)) use.unused++;
    }
    use.free = Math.max(0, use.total - use.treatments - use.checks - use.fillers - use.borders - use.unused);
    return use;
  }

  function generateLayoutGraphics() {
    const layout = collectLayoutJson();
    const panel = qs('#layout-graphics-panel');
    if (!panel) return;

    const trialRows = (layout.placed_trials || []).map(trial => ({
      label: trialDisplayName(layout, trial.trial_index),
      value: (trial.plots || []).length,
      color: chartColour(trial.trial_index - 1)
    })).filter(row => row.value > 0);

    const use = fieldUse();
    const usageRows = [
      { label: 'Treatments', value: use.treatments, color: '#2563eb' },
      { label: 'Checks', value: use.checks, color: '#dc2626' },
      { label: 'Borders', value: use.borders, color: '#16a34a' },
      { label: 'Unutilized plots', value: use.unused, color: '#9ca3af' },
      { label: 'Available empty', value: use.free, color: '#e5e7eb' }
    ];
    if (use.fillers) usageRows.splice(2, 0, { label: 'Fillers', value: use.fillers, color: '#f59e0b' });

    drawPieChart(qs('#trial-area-chart'), qs('#trial-area-legend'), trialRows);
    drawPieChart(qs('#field-usage-chart'), qs('#field-usage-legend'), usageRows);
  }

  function createFullGridExportElement() {
    const rows = +qs("#farm-rows")?.value || 0;
    const cols = +qs("#farm-cols")?.value || 0;
    if (!rows || !cols) return null;

    const exportGrid = document.createElement("div");
    exportGrid.className = "ta-export-grid";
    exportGrid.setAttribute("aria-hidden", "true");
    exportGrid.style.position = "absolute";
    exportGrid.style.left = "0";
    exportGrid.style.top = `${document.documentElement.scrollHeight + 100}px`;
    exportGrid.style.display = "grid";
    exportGrid.style.gridTemplateColumns = `repeat(${cols + 1}, ${CELL}px)`;
    exportGrid.style.gridAutoRows = `${CELL}px`;
    exportGrid.style.gap = `${GAP}px`;
    exportGrid.style.width = `${(cols + 1) * STEP - GAP}px`;
    exportGrid.style.backgroundColor = "#ffffff";

    const plotCells = new Map();
    qsa("#farm-grid .trial-box").forEach(box => {
      const clone = box.cloneNode(true);
      clone.removeAttribute("draggable");
      plotCells.set(key(+box.dataset.row, +box.dataset.col), clone);
    });

    const headerCell = label => {
      const cell = document.createElement("div");
      cell.className = "grid-cell header-cell";
      cell.style.position = "static";
      cell.textContent = label;
      return cell;
    };

    const cells = document.createDocumentFragment();
    cells.appendChild(headerCell(""));
    for (let col = 0; col < cols; col++) cells.appendChild(headerCell(col + 1));

    for (let row = 0; row < rows; row++) {
      cells.appendChild(headerCell(row + 1));
      for (let col = 0; col < cols; col++) {
        const plot = plotCells.get(key(row, col));
        if (plot) {
          cells.appendChild(plot);
        } else {
          const cell = document.createElement("div");
          cell.className = "grid-cell";
          cell.dataset.row = row;
          cell.dataset.col = col;
          paintCell(cell);
          cells.appendChild(cell);
        }
      }
    }

    exportGrid.appendChild(cells);
    return exportGrid;
  }

  ({ initDownloadTools, plantingSettings } = createDownloadTools({
    qs,
    key,
    notify,
    sanitizeTrialName,
    collectLayoutJson,
    createFullGridExportElement,
    plotNameFor
  }));

  function restoreSet(items) {
    return new Set((items || []).map(item => key((+item.row || 1) - 1, (+item.col || 1) - 1)));
  }

  function clearPlacedTrials() {
    qsa('.trial-group').forEach(el => el.remove());
    selectedRoot = null;
  }

  function removeTrialRootFromView(root, trialIndex) {
    qsa(`[data-root="${root}"]`).forEach(el => el.remove());
    lockedTrialRoots.delete(root);
    if (!qs(`.trial-group[data-trial="${trialIndex}"]`)) {
      lockedTrialForms.delete(+trialIndex);
      databaseSavedTrialIndexes.delete(String(trialIndex));
      enablePal(trialIndex);
    }
    if (selectedRoot === root) selectedRoot = null;
    markChanged();
  }

  function removeTrialFromList(trialIndex) {
    trialIndex = +trialIndex;
    if (!trialIndex) return;

    if (lockedTrialForms.has(trialIndex) && !existingProjectTrials.has(trialIndex)) {
      notify('This trial is part of a saved layout. Remove it from the saved layout view on the grid instead.');
      return;
    }

    const hasPlacedTrial = !!qs(`.trial-group[data-trial="${trialIndex}"]`);
    if (hasPlacedTrial && !window.confirm('Remove this trial from the layout list and field grid? This does not delete an existing trial from the database.')) {
      return;
    }
    dropTrial(trialIndex);
    markChanged();
  }

  function dropTrial(trialIndex) {
    const compactedForms = compactFormsAfterRemoval(serializeTrialForms(), trialIndex);

    qsa(`.trial-group[data-trial="${trialIndex}"]`).forEach(group => {
      if (selectedRoot === group.dataset.root) selectedRoot = null;
      lockedTrialRoots.delete(group.dataset.root);
      group.remove();
    });

    existingProjectTrials.delete(trialIndex);
    lockedTrialForms.delete(trialIndex);
    delete trialDesignCache[trialIndex];

    compactTrialIndexesAfterRemoval(trialIndex);
    const currentCount = +qs('#num-trials')?.value || 0;
    setInputValue('num-trials', Math.max(0, currentCount - 1));
    makeTrials(compactedForms);
    loadExistingTrialsForContext();
  }

  function compactTrialIndexesAfterRemoval(removedIndex) {
    existingProjectTrials = compactIndexedMap(existingProjectTrials, removedIndex);
    lockedTrialForms = compactIndexedMap(lockedTrialForms, removedIndex);

    Object.keys(trialDesignCache).map(Number).sort((a, b) => a - b).forEach(index => {
      if (index === removedIndex) {
        delete trialDesignCache[index];
      } else if (index > removedIndex) {
        trialDesignCache[index - 1] = trialDesignCache[index];
        delete trialDesignCache[index];
      }
    });

    databaseSavedTrialIndexes = new Set([...databaseSavedTrialIndexes]
      .filter(index => +index !== removedIndex)
      .map(index => {
        const numeric = +index;
        return String(numeric > removedIndex ? numeric - 1 : numeric);
      }));

    qsa('.trial-group').forEach(group => {
      const current = +group.dataset.trial;
      if (current > removedIndex) {
        const next = current - 1;
        group.dataset.trial = next;
        group.querySelectorAll('.trial-box').forEach(box => applyPlotVisual(box, colourFor(next)));
      }
    });
  }

  function compactIndexedMap(map, removedIndex) {
    const compacted = new Map();
    map.forEach((value, keyValue) => {
      const keyIndex = +keyValue;
      if (keyIndex === removedIndex) return;
      const nextIndex = keyIndex > removedIndex ? keyIndex - 1 : keyIndex;
      compacted.set(nextIndex, Object.assign({}, value, { trial_index: nextIndex }));
    });
    return compacted;
  }

  function compactFormsAfterRemoval(forms, removedIndex) {
    return (forms || [])
      .filter(form => +form.trial_index !== +removedIndex)
      .map(form => {
        const trialIndex = +form.trial_index;
        const nextIndex = trialIndex > +removedIndex ? trialIndex - 1 : trialIndex;
        return Object.assign({}, form, { trial_index: nextIndex });
      });
  }

  function handleRemoveTrialRoot(root, trialIndex) {
    if (isLockedRoot(root)) {
      deleteSavedTrialFromLayout(root, trialIndex);
      return;
    }

    removeTrialRootFromView(root, trialIndex);
  }

  function appendRemoveButton(group, root) {
    if (qs(`[data-root="${root}"] .remove-btn`)) return;
    const rm = document.createElement('div');
    rm.className = 'remove-btn';
    rm.textContent = 'x';
    rm.title = 'Take the trial out of the field';
    // the number of the trial changes when another one is removed
    rm.onclick = () => handleRemoveTrialRoot(root, +rm.closest('.trial-group').dataset.trial);
    group.appendChild(rm);
  }

  function deleteSavedTrialFromLayout(root, trialIndex) {
    if (!userIsCurator) {
      notify('Only curators can remove saved trials from a layout.');
      return;
    }

    const layout = collectLayoutJson();
    if (!layout.farm.location_id || !layout.year) {
      notify('Select location and year before removing a saved trial.');
      return;
    }
    if (!window.confirm('Remove this trial from the saved layout view? This does not delete the trial from the database.')) {
      return;
    }

    $.ajax({
      url: '/ajax/trialallocation/delete_layout_trial',
      method: 'POST',
      dataType: 'json',
      data: {
        location_id: layout.farm.location_id,
        year: layout.year,
        season: layout.season || '',
        root,
        trial_index: trialIndex
      },
      success: function(response) {
        if (response.success) {
          const changed = unsavedChanges;
          removeTrialRootFromView(root, trialIndex);
          dropTrial(trialIndex);
          lockLayoutContext(true);
          if (!changed) markUnchanged();
          notify('Trial removed from the saved layout. It is still in the database.', 'success');
        } else {
          notify(response.error || 'Could not remove trial from the saved layout view.');
        }
      },
      error: function(_, __, error) {
        console.error('Delete saved trial failed:', error);
        notify('Could not remove trial from the saved layout view.');
      }
    });
  }

  function deleteCurrentLayoutView() {
    if (!userIsCurator) {
      notify('Only curators can delete a saved layout view.');
      return;
    }

    const layout = collectLayoutJson();
    if (!layout.farm.location_id || !layout.year) {
      notify('Select location and year before deleting the layout view.');
      return;
    }
    if (!window.confirm('Delete the whole saved layout view for this location, year, and season? This does not delete the trials from the database.')) {
      return;
    }

    $.ajax({
      url: '/ajax/trialallocation/delete_layout',
      method: 'POST',
      dataType: 'json',
      data: {
        location_id: layout.farm.location_id,
        year: layout.year,
        season: layout.season || ''
      },
      success: function(response) {
        if (response.success) {
          unsavedChanges = false;
          window.location.assign(window.location.pathname);
        } else {
          notify(response.error || 'Could not delete the saved layout view.');
        }
      },
      error: function(_, __, error) {
        console.error('Delete layout failed:', error);
        notify('Could not delete the saved layout view.');
      }
    });
  }

  function drawSavedTrial(savedTrial, lockLoadedTrial = false) {
    const tn = savedTrial.trial_index;
    const root = savedTrial.root || nextRootId();
    const colour = colourFor(tn);
    const rowsMap = {};

    (savedTrial.plots || []).forEach(plot => {
      const row = (+plot.row || 1) - 1;
      const col = (+plot.col || 1) - 1;
      (rowsMap[row] = rowsMap[row] || []).push(Object.assign({}, plot, { row0: row, col0: col }));
    });

    Object.entries(rowsMap).forEach(([row, plots]) => {
      plots.sort((a, b) => a.col0 - b.col0);
      let start = 0;
      for (let i = 1; i <= plots.length; i++) {
        if (i === plots.length || plots[i].col0 !== plots[i - 1].col0 + 1) {
          createSavedSegment(+row, plots.slice(start, i));
          start = i;
        }
      }
    });

    function createSavedSegment(row, plots) {
      const startCol = plots[0].col0;
      const seg = plots.length;
      const g = document.createElement('div');

      g.className = 'trial-group';
      g.dataset.trial = tn;
      g.dataset.root = root;
      g.dataset.row = row;
      g.dataset.col = startCol;
      g.dataset.rowsWanted = savedTrial.rows_wanted || 0;
      g.dataset.colsWanted = savedTrial.cols_wanted || seg;
      g.dataset.anchorRow = (+savedTrial.anchor_row || row + 1) - 1;
      g.dataset.anchorCol = (+savedTrial.anchor_col || startCol + 1) - 1;
      if (savedTrial.existing_project_id) g.dataset.existingProjectId = savedTrial.existing_project_id;
      if (lockLoadedTrial) g.dataset.locked = '1';
      g.style.left = `${(startCol + 1) * STEP}px`;
      g.style.top = `${(row + 1) * STEP}px`;
      g.style.width = `${seg * STEP - GAP}px`;
      g.style.height = `${CELL}px`;
      g.style.gridTemplateColumns = `repeat(${seg}, ${CELL}px)`;
      g.draggable = !lockLoadedTrial;
      g.ondragstart = startDrag;
      g.tabIndex = 0;
      g.addEventListener('click', e => {
        e.stopPropagation();
        selectTrial(root);
      });

      plots.forEach(plot => {
        const b = document.createElement('div');
        b.className = 'trial-box';
        b.draggable = !lockLoadedTrial;
        b.ondragstart = startDrag;
        b.dataset.row = plot.row0;
        b.dataset.col = plot.col0;
        b.dataset.designIndex = plot.design_index || 0;
        b.dataset.plotId = plot.plot_id || '';
        b.dataset.plotName = plot.plot_name || '';
        b.dataset.plotNumber = plot.plot_number || '';
        b.dataset.originalPlotNumber = plot.original_plot_number || plot.plot_number || '';
        b.dataset.block = plot.block || 1;
        b.dataset.rep = plot.rep || '';
        b.dataset.isControl = String(plot.is_control || 0);
        b.dataset.accessionName = plot.accession_name || '';
        if (plot.filler_accession) b.dataset.fillerAccession = plot.filler_accession;
        b.addEventListener('click', handleTrialPlotClick);
        b.addEventListener('mouseenter', showPlotTooltip);
        b.addEventListener('mousemove', movePlotTooltip);
        b.addEventListener('mouseleave', hidePlotTooltip);
        applyPlotVisual(b, colour);
        g.appendChild(b);
      });

      appendRemoveButton(g, root);
      qs('#farm-grid').appendChild(g);
      if (lockLoadedTrial) {
        lockedTrialRoots.add(root);
        lockTrialVisuals(root, true);
        lockTrialForm(tn, true);
      }
      disablePal(tn);
    }
  }

  function applySavedLayout(layout) {
    if (!layout) return;

    applyingSavedLayout = true;
    qs('#saved-layout-note').classList.add('hidden');
    try {
    savedLayoutContext = {
      year: layout.year || '',
      season: layout.season || '',
      farm: Object.assign({}, layout.farm || {}),
      breeding_program: Object.assign({}, layout.breeding_program || {})
    };
    lockedTrialRoots = new Set();
    const placedExistingProjectByTrial = new Map((layout.placed_trials || [])
      .filter(trial => trial.existing_project_id)
      .map(trial => [trial.trial_index, trial.existing_project_id]));
    // trials in the database are locked; the others can still be edited and moved.
    // Layouts saved before in_database existed do not tell: all their trials are locked.
    const inDatabase = trial => !!trial.existing_project_id || (trial.in_database ?? true);
    const savedTrials = (layout.placed_trials || []).filter(inDatabase);
    const savedIndexes = new Set(savedTrials.map(trial => String(trial.trial_index)));
    lockedTrialForms = new Map((layout.trial_forms || [])
      .filter(form => savedIndexes.has(String(form.trial_index)))
      .map(form => {
        const existingProjectId = form.existing_project_id || placedExistingProjectByTrial.get(form.trial_index) || '';
        return [form.trial_index, Object.assign({}, form, { existing_project_id: existingProjectId })];
      }));
    databaseSavedTrialIndexes = savedIndexes;
    Object.keys(trialDesignCache).forEach(index => delete trialDesignCache[index]);
    (layout.placed_trials || []).filter(trial => !inDatabase(trial)).forEach(trial => {
      trialDesignCache[trial.trial_index] = {
        design: trial.plots,
        n_row: trial.rows_wanted,
        n_col: trial.cols_wanted
      };
    });
    existingProjectTrials = new Map();
    lockLayoutContext(true);
    setInputValue('num-trials', (layout.trial_forms || []).length);
    clearPlacedTrials();

    setSelectValue('farm_dropdown', layout.farm?.location_id);
    setInputValue('layout-year', layout.year);
    setSelectValue('layout-season', layout.season);
    setSelectValue('breeding_program_dropdown', layout.breeding_program?.program_id);
    setInputValue('farm-rows', layout.field?.rows);
    setInputValue('farm-cols', layout.field?.cols);
    setInputValue('unused-rows', layout.unused_rows);
    setInputValue('unused-cols', layout.unused_cols);

    (layout.trial_forms || []).forEach(form => {
      if (!form.plot_width && layout.field?.plot_width) form.plot_width = layout.field.plot_width;
      if (!form.plot_length && layout.field?.plot_length) form.plot_length = layout.field.plot_length;
    });
    makeTrials(layout.trial_forms || []);

    manualBlock = restoreSet(layout.manual_block);
    manualAllow = restoreSet(layout.manual_allow);
    manualBorders = restoreSet(layout.manual_borders);
    borderPlots = new Map((layout.manual_borders || []).map(item => [
      key((+item.row || 1) - 1, (+item.col || 1) - 1),
      { accession: item.accession || '' }
    ]));
    fillerPlots = new Map((layout.filler_plots || []).map(item => [
      key((+item.row || 1) - 1, (+item.col || 1) - 1),
      { accession: item.accession || '' }
    ]));
    setInputValue('planting-rows-per-plot', layout.planting_settings?.rows_per_plot);
    setInputValue('planting-plants-per-plot', layout.planting_settings?.plants_per_plot);
    setInputValue('planting-plant-spacing', layout.planting_settings?.plant_spacing);
    setInputValue('planting-row-spacing', layout.planting_settings?.row_spacing);
    setInputValue('planting-alley-spacing', layout.planting_settings?.alley_spacing);
    setSelectValue('planting-direction', layout.planting_settings?.planting_direction);
    setInputValue('planting-notes', layout.planting_settings?.notes);

    lastUnusedRows = layout.unused_rows || '';
    lastUnusedCols = layout.unused_cols || '';

    drawGrid();
    (layout.placed_trials || []).forEach(trial => drawSavedTrial(trial, inDatabase(trial)));
    lockLayoutContext(true);
    loadExistingTrialsForContext();
    selectedRoot = null;
    renderVisibleCells(lastRow, lastCol);
    lastSavedAt = layout.saved_at ? new Date(layout.saved_at) : null;
    unsavedChanges = false;
    } finally {
      applyingSavedLayout = false;
    }
  }

  // A layout that was not opened here is not replaced without asking
  function confirmReplace() {
    if (savedLayoutContext) return $.Deferred().resolve(true).promise();
    return findSavedLayout().then(found => !found ||
      window.confirm('Another layout is already saved for this location, year and season. Replace it with this one?'));
  }

  function saveCurrentLayout() {
    if (!layoutIsDefined()) return;
    const buttons = qsa('[data-save-layout]');
    buttons.forEach(button => { button.disabled = true; });

    confirmReplace()
      .then(confirmed => {
        if (!confirmed) return null;
        const layout = collectLayoutJson();
        return saveLayoutView(layout).then(response => {
          if (!response.success) {
            notify(response.error || 'Could not save layout.', 'error');
            return;
          }
          markLayoutViewSaved(layout);
          notify('Layout saved.', 'success');
        });
      })
      .fail((xhr, status, error) => {
        console.error('Save layout failed:', error);
        notify('Could not save layout.', 'error');
      })
      .always(() => buttons.forEach(button => { button.disabled = false; }));
  }

  function saveLayoutView(layout) {
    return $.ajax({
      url: '/ajax/trialallocation/save_layout',
      method: 'POST',
      dataType: 'json',
      data: { layout: JSON.stringify(layout) }
    });
  }

  function markLayoutViewSaved(layout) {
    savedLayoutContext = {
      year: layout.year || '',
      season: layout.season || '',
      farm: Object.assign({}, layout.farm || {}),
      breeding_program: Object.assign({}, layout.breeding_program || {})
    };
    qs('#saved-layout-note').classList.add('hidden');
    // saving also stores the coordinates of the existing trials
    lockPlacedTrials(true, layout.placed_trials.filter(trial => trial.in_database).map(trial => trial.root));
    lockLayoutContext(true);
    lastSavedAt = new Date(layout.saved_at);
    showLayoutInUrl();
    markUnchanged();
    loadSavedLayouts();
    loadExistingTrialsForContext();
  }

  function showLayoutInUrl() {
    const query = new URLSearchParams({
      location_id: savedLayoutContext.farm.location_id,
      year: savedLayoutContext.year,
      season: savedLayoutContext.season
    });
    window.history.replaceState(null, '', `${window.location.pathname}?${query}`);
  }

  function setSavingTrials(saving) {
    const button = qs('#save-trials-db-btn');
    button.disabled = saving;
    if (saving) {
      button.dataset.saving = '1';
      button.querySelector('.ta-label').textContent = 'Creating trials...';
    } else {
      delete button.dataset.saving;
      refreshWorkspace();
    }
  }

  function trialSaveSuccessMessage(response) {
    const names = (response.trials || []).map(trial => `${trial.name} (${trial.trial_id})`).join('\n');
    const updated = response.existing_trials_updated || 0;
    if (names && updated) return `Trials saved:\n${names}\n\nExisting trial coordinate updates: ${updated}`;
    if (names) return `Trials saved:\n${names}`;
    if (updated) return `Existing trial coordinate updates saved: ${updated}`;
    return 'Trials saved in the database.';
  }

  function finishTrialsDatabaseSave(layout, newTrialLayout, response) {
    const savedIndexes = new Set(newTrialLayout.placed_trials.map(trial => String(trial.trial_index)));
    savedIndexes.forEach(index => databaseSavedTrialIndexes.add(index));
    layout.placed_trials.forEach(trial => {
      if (savedIndexes.has(String(trial.trial_index))) trial.in_database = true;
    });
    lockPlacedTrials(true, layout.placed_trials.filter(trial => trial.in_database).map(trial => trial.root));

    const message = trialSaveSuccessMessage(response);
    saveLayoutView(layout)
      .done(layoutResponse => {
        if (layoutResponse.success) {
          markLayoutViewSaved(layout);
          notify(`${message}\n\nLayout saved.`, 'success');
        } else {
          markChanged();
          notify(`${message}\n\nThe trials were created, but the layout was not saved: ${layoutResponse.error || 'unknown error'}. Click Save layout.`, 'error');
        }
      })
      .fail((xhr, status, error) => {
        console.error('Save layout after trial database save failed:', error, xhr?.responseText);
        markChanged();
        notify(`${message}\n\nThe trials were created, but the layout was not saved. Click Save layout.`, 'error');
      })
      .always(() => setSavingTrials(false));
  }

  function saveTrialsInDatabase() {
    if (!layoutIsDefined()) return;
    const layout = collectLayoutJson();
    const newTrialLayout = filterLayoutToUnsavedDatabaseTrials(layout);
    const newTrials = newTrialLayout.placed_trials.filter(trial => !trial.existing_project_id);
    if (newTrials.length && !layout.breeding_program.program_id) {
      notify('Select a breeding program in the Layout step before creating the trials.');
      return;
    }
    if (!newTrialLayout.placed_trials.length) {
      notify('There are no new trials or existing-trial coordinate updates to save in the database.');
      return;
    }
    const placedTrialIndexes = new Set(newTrialLayout.placed_trials.map(trial => String(trial.trial_index)));
    const missingTrials = (layout.trial_forms || [])
      .filter(form => !form.existing_project_id)
      .filter(form => !isDatabaseSavedTrialIndex(form.trial_index))
      .filter(form => !placedTrialIndexes.has(String(form.trial_index)));
    if (missingTrials.length) {
      const names = missingTrials.map(form => sanitizeTrialName(form.name) || `Trial ${form.trial_index}`).join(', ');
      notify(`These trials are not placed in the field yet: ${names}. Place or remove them before creating the trials.`);
      return;
    }
    const names = newTrials.map(trial => trialDisplayName(layout, trial.trial_index));
    const question = names.length
      ? `Create ${names.length === 1 ? 'this trial' : 'these trials'} in the database?\n\n${names.join('\n')}\n\nTheir position in the field cannot be changed here afterwards. The coordinates of placed existing trials are updated too.`
      : 'Update the coordinates of the placed existing trials in the database?';
    if (!window.confirm(question)) return;

    setSavingTrials(true);
    confirmReplace()
      .then(confirmed => {
        if (!confirmed) {
          setSavingTrials(false);
          return null;
        }
        return $.ajax({
          url: '/ajax/trialallocation/save_trials_database',
          method: 'POST',
          dataType: 'json',
          data: { layout: JSON.stringify(newTrialLayout) }
        }).then(response => {
          if (response.success) {
            finishTrialsDatabaseSave(layout, newTrialLayout, response);
          } else {
            // messages of the upload parser are HTML
            notify($('<div>').html(response.error || 'Could not save trials in the database.').text(), 'error');
            setSavingTrials(false);
          }
        });
      })
      .fail((xhr, status, error) => {
        console.error('Save trials failed:', error, xhr?.responseText);
        notify('Could not save trials in the database.', 'error');
        setSavingTrials(false);
      });
  }

  // The saved layout of a location, year and season (default: the selected ones), or null
  function findSavedLayout(layoutKey = null) {
    const { locationId, year, season } = currentLayoutContext();
    return $.ajax({
      url: '/ajax/trialallocation/get_layout',
      method: 'GET',
      dataType: 'json',
      data: layoutKey || { location_id: locationId, year, season }
    }).then(response => {
      if (!response.success) {
        notify(response.error || 'Could not load the saved layout.', 'error');
        return $.Deferred().reject();
      }
      return response.found ? response.layout : null;
    });
  }

  function openSavedLayout({ location_id, year, season }) {
    if (unsavedChanges && !window.confirm('Open the saved layout? The changes you have not saved will be lost.')) return;
    metadataReady
      .then(() => findSavedLayout({ location_id, year, season: season || '' }))
      .then(layout => {
        if (!layout) {
          notify('No layout is saved for this location, year and season.');
          return;
        }
        applySavedLayout(layout);
        startChosen = true;
        showStartPanel('new');
        showLayoutInUrl();
        showStep(2);
        window.scrollTo(0, 0);
      })
      .fail(() => notify('Could not open the saved layout.', 'error'));
  }

  // Tells that a layout exists for the selected location, year and season; the user decides to open it
  function checkSavedLayout() {
    if (applyingSavedLayout || savedLayoutContext) return;
    const note = qs('#saved-layout-note');
    note.classList.add('hidden');
    const { locationId, year, season } = currentLayoutContext();
    if (!locationId || !isValidLayoutYear(year)) return;
    findSavedLayout().then(found => {
      const now = currentLayoutContext();
      const same = now.locationId === locationId && now.year === year && now.season === season;
      if (same && !savedLayoutContext) note.classList.toggle('hidden', !found);
    });
  }

  window.onload = ()=>{
    initSteps();
    // the dropdowns are inside labels: without this a click moves the focus to the hidden select
    qs('#trial-allocation-page').addEventListener('click', e => {
      if (e.target.closest('.select2-container')) e.preventDefault();
    });
    $(document).on('select2:open', e => {
      const search = $(e.target).data('select2')?.dropdown.$search?.[0];
      search?.setAttribute('placeholder', 'Type to search');
      // select2 does not manage it with jQuery 3.6; wait for the click to finish
      setTimeout(() => search?.focus(), 0);
    });
    metadataReady = $.when(
      loadBreedingProgramDropdown(),
      loadGlobalFarmDropdown(),
      loadSeasonDropdown(),
      loadTrialTypes(),
      loadTrialDesigns()
    );
    initSavedLayouts();
    initDownloadTools();
    initAccessionAutocomplete('#border-accession', 'Search border accession', $('.ta-tools'));
    initAccessionAutocomplete('#filler-accession', 'Search filler accession');
    loadExistingTrialsForContext();
    makeTrials();
    drawGrid();
    qs('#edit-toggle').addEventListener('change',()=>{
      if(qs('#edit-toggle').checked) {
        qs('#border-toggle').checked=false;
        if (qs('#filler-toggle')) qs('#filler-toggle').checked=false;
      }
    });
    ['edit-toggle', 'border-toggle'].forEach(id => qs(`#${id}`).addEventListener('change', () => {
      setTimeout(() => qs('#border-accession-label').classList.toggle('hidden', !qs('#border-toggle').checked), 0);
    }));
    qs('#border-toggle').addEventListener('change',()=>{
      if(qs('#border-toggle').checked) {
        qs('#edit-toggle').checked=false;
        if (qs('#filler-toggle')) qs('#filler-toggle').checked=false;
      }
    });
    qs('#filler-toggle')?.addEventListener('change',()=>{
      if(qs('#filler-toggle').checked) {
        qs('#edit-toggle').checked=false;
        qs('#border-toggle').checked=false;
      }
    });
    lastUnusedRows = qs('#unused-rows').value;
    lastUnusedCols = qs('#unused-cols').value;

    qs('#unused-rows').addEventListener('change', function (e) {
      const val = e.target.value.trim();
      const rowList = val ? val.split(',').map(v => +v.trim() - 1).filter(n => !isNaN(n)) : [];
      const cols = +qs('#farm-cols')?.value || 0;

      const conflict = rowList.some(row => {
        return [...document.querySelectorAll('.trial-group')].some(group => {
          const gr = +group.dataset.row;
          const gh = groupHeight(group);
          return row >= gr && row < gr + gh;
        }) || Array.from({ length: cols }).some((_, c) => manualBorders.has(key(row, c)) || fillerPlots.has(key(row, c)));
      });

      if (conflict) {
        notify("It is not possible to turn entire row or column unutilized because there is a trial or border already placed.");
        e.target.value = lastUnusedRows;
        return;
      }

      lastUnusedRows = val;
      updateUnusedRowHighlights(rowList);  // <-- efficient, no redraw
    });



    qs('#unused-cols').addEventListener('change', function (e) {
      const val = e.target.value.trim();
      const colList = val ? val.split(',').map(v => +v.trim() - 1).filter(n => !isNaN(n)) : [];
      const rows = +qs('#farm-rows')?.value || 0;

      const conflict = colList.some(col => {
        return [...document.querySelectorAll('.trial-group')].some(group => {
          const gc = +group.dataset.col;
          const gw = groupWidth(group);
          return col >= gc && col < gc + gw;
        }) || Array.from({ length: rows }).some((_, r) => manualBorders.has(key(r, col)) || fillerPlots.has(key(r, col)));
      });

      if (conflict) {
        notify("It is not possible to turn entire row or column unutilized because there is a trial or border already placed.");
        e.target.value = lastUnusedCols;
        return;
      }

      lastUnusedCols = val;
      updateUnusedColHighlights(colList);
    });



    qs('#add-trial-btn')?.addEventListener('click', addTrialFromButton);
    qs('#open-existing-btn').addEventListener('click', () => openDrawer('Include an existing trial'));
    qs('#add-existing-trial-btn').addEventListener('click', addExistingTrialToPalette);
    qs('#ta-drawer-close').addEventListener('click', closeDrawer);
    document.addEventListener('keydown', e => {
      if (e.key === 'Escape' && !qs('.select2-container--open') && !qs('.modal.in')) closeDrawer();
    });
    qs('#delete-layout-btn').addEventListener('click', deleteCurrentLayoutView);
    qsa('[data-save-layout]').forEach(button => button.addEventListener('click', saveCurrentLayout));
    qs('#save-trials-db-btn').addEventListener('click', saveTrialsInDatabase);
    qsa('[data-start]').forEach(button => button.addEventListener('click', () => {
      startChosen = true;
      showStartPanel(button.dataset.start);
    }));
    qs('#open-found-layout-btn').addEventListener('click', () => {
      const { locationId, year, season } = currentLayoutContext();
      openSavedLayout({ location_id: locationId, year, season });
    });
    ['export-full-jpg-btn', 'export-jpg-btn'].forEach(id => {
      qs(`#${id}`).addEventListener('click', e => e.preventDefault());
    });
    qs('#layout-year').addEventListener('change', () => {
      checkSavedLayout();
      loadExistingTrialsForContext();
    });
    qs('#layout-season').addEventListener('change', checkSavedLayout);

    // what the user types or selects is a change to save, except the controls of the view
    const isView = target => ['zoom-slider', 'edit-toggle', 'border-toggle', 'border-accession', 'existing-trial-select'].includes(target.id) || target.id.startsWith('saved-layout-');
    ['input', 'change'].forEach(type => qs('#trial-allocation-page').addEventListener(type, e => {
      if (e.isTrusted && !isView(e.target) && !e.target.classList.contains('select2-search__field')) markChanged();
      else refreshWorkspace();
    }));
    $('#trial-allocation-page').on('select2:select select2:clear', e => {
      if (!isView(e.target)) markChanged();
    });
    window.addEventListener('beforeunload', e => {
      if (unsavedChanges && (+qs('#num-trials').value || savedLayoutContext)) e.preventDefault();
    });

    const query = new URLSearchParams(window.location.search);
    if (query.get('location_id') && query.get('year')) {
      openSavedLayout({ location_id: query.get('location_id'), year: query.get('year'), season: query.get('season') || '' });
    }
    $('#breeding_program_dropdown').on('change', loadPlotNameTemplates);
    $('#farm_dropdown').on('change', () => {
      checkSavedLayout();
      loadExistingTrialsForContext();
    });
  };
}
