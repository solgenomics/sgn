import { DOT, TIMES } from "./symbols.js";

// The gallery of saved layouts in the first step
const SVG = "http://www.w3.org/2000/svg";

function svgRect(x, y, width, height, className) {
  const rect = document.createElementNS(SVG, "rect");
  Object.entries({ x, y, width, height, class: className }).forEach(
    ([name, value]) => rect.setAttribute(name, value),
  );
  return rect;
}

// Small map of the field, one rectangle per run of plots
function fieldMap(layout, colourFor) {
  const ends = layout.trials.flatMap((trial) => trial.segments);
  const rows = Math.max(layout.rows, ...ends.map(([row]) => row), 1);
  const cols = Math.max(
    layout.cols,
    ...ends.map(([, col, length]) => col + length - 1),
    1,
  );
  const svg = document.createElementNS(SVG, "svg");
  svg.setAttribute("viewBox", `0 0 ${cols} ${rows}`);
  svg.setAttribute("aria-hidden", "true");
  svg.appendChild(svgRect(0, 0, cols, rows, "ta-map-field"));
  layout.trials.forEach((trial, index) => {
    trial.segments.forEach(([row, col, length]) => {
      svg.appendChild(
        svgRect(col - 1, row - 1, length, 1, `ta-map-${colourFor(index + 1)}`),
      );
    });
  });
  return svg;
}

function element(tag, className, text) {
  const el = document.createElement(tag);
  el.className = className;
  if (text !== undefined) el.textContent = text;
  return el;
}

function layoutCard(layout, colourFor, onOpen) {
  const card = element("button", "ta-saved-card");
  card.type = "button";
  const map = element("span", "ta-saved-map");
  map.appendChild(fieldMap(layout, colourFor));

  const plots = layout.trials.reduce((sum, trial) => sum + trial.plot_count, 0);
  const trials = layout.trials.length;
  const text = element("span", "ta-saved-text");
  text.append(
    element("b", "", layout.location_name),
    element(
      "span",
      "ta-saved-when",
      [layout.year, layout.season].filter(Boolean).join(DOT),
    ),
    element(
      "span",
      "bb-help",
      `${trials} trial${trials === 1 ? "" : "s"}${DOT}${plots} plots${DOT}field ${layout.rows} ${TIMES} ${layout.cols}`,
    ),
  );
  const names = layout.trials
    .map((trial) => trial.name)
    .filter(Boolean)
    .join(", ");
  if (names) {
    const list = element("span", "ta-saved-names", names);
    list.title = names;
    text.appendChild(list);
  }
  const drafts = layout.trials.filter((trial) => !trial.in_database).length;
  const foot = element("span", "ta-saved-foot");
  foot.appendChild(
    drafts
      ? element("span", "bb-pill bb-pill-warn", `${drafts} not created yet`)
      : element("span", "bb-pill bb-pill-ok", "Trials in database"),
  );
  const saved = new Date(layout.saved_at);
  if (!Number.isNaN(saved.getTime())) {
    foot.appendChild(
      element("span", "bb-help", `Saved ${saved.toLocaleDateString()}`),
    );
  }
  text.appendChild(foot);

  card.append(map, text);
  card.addEventListener("click", () => onOpen(layout));
  return card;
}

// Page numbers to show: the first, the last and the ones around the current; null is a gap
export function pageNumbers(page, pages) {
  const numbers = [];
  for (let n = 1; n <= pages; n++) {
    if (n === 1 || n === pages || Math.abs(n - page) <= 2) {
      numbers.push(n);
    } else if (numbers[numbers.length - 1] !== null) {
      numbers.push(null);
    }
  }
  return numbers;
}

export function createSavedLayouts({ qs, colourFor, onOpen, onLoaded }) {
  let page = 1;
  let lastRequest = 0;
  const FILTERS = {
    location_id: "#saved-layout-location",
    year: "#saved-layout-year",
    season: "#saved-layout-season",
  };

  function currentFilters() {
    const filters = { search: qs("#saved-layout-search").value.trim() };
    Object.entries(FILTERS).forEach(([name, id]) => {
      filters[name] = qs(id).value;
    });
    return filters;
  }

  // Keeps the first option (all) and the selected one
  function fillFilter(id, options) {
    const select = qs(id);
    const selected = select.selectedOptions[0];
    const kept =
      selected.value && !options.some(([value]) => value === selected.value)
        ? [[selected.value, selected.textContent]]
        : [];
    const value = select.value;
    select.length = 1;
    [...kept, ...options].forEach(([optionValue, label]) =>
      select.add(new Option(label, optionValue)),
    );
    select.value = value;
  }

  function renderPages(response) {
    const nav = qs("#saved-layout-pages");
    nav.innerHTML = "";
    const first = (response.page - 1) * response.page_size + 1;
    const last = first + response.layouts.length - 1;
    qs("#saved-layout-range").textContent = response.total
      ? `${first} to ${last} of ${response.total.toLocaleString()}`
      : "";
    if (response.pages < 2) return;

    const add = (label, target, title) => {
      const item = element(
        "li",
        target === response.page ? "active" : target ? "" : "disabled",
      );
      const button = element("button", "btn btn-default btn-sm", label);
      button.type = "button";
      button.disabled = !target || target === response.page;
      if (title) button.setAttribute("aria-label", title);
      if (target === response.page) {
        button.setAttribute("aria-current", "page");
      }
      button.addEventListener("click", () => {
        page = target;
        loadSavedLayouts();
        qs("#ta-start").scrollIntoView({ block: "center" });
      });
      item.appendChild(button);
      nav.appendChild(item);
    };
    add("Previous", response.page > 1 ? response.page - 1 : 0);
    pageNumbers(response.page, response.pages).forEach((number) =>
      number ? add(String(number), number, `Page ${number}`) : add("...", 0),
    );
    add("Next", response.page < response.pages ? response.page + 1 : 0);
  }

  function render(response, filtered) {
    const list = qs("#saved-layout-list");
    list.innerHTML = "";
    response.layouts.forEach((layout) =>
      list.appendChild(layoutCard(layout, colourFor, onOpen)),
    );
    if (!response.layouts.length) {
      list.appendChild(
        element(
          "p",
          "bb-help",
          filtered
            ? "No saved layout matches the search and filters."
            : "No layout has been saved yet.",
        ),
      );
    }
    fillFilter(
      FILTERS.location_id,
      response.filters.locations.map((location) => [
        String(location.location_id),
        location.name,
      ]),
    );
    fillFilter(
      FILTERS.year,
      response.filters.years.map((year) => [String(year), String(year)]),
    );
    fillFilter(
      FILTERS.season,
      response.filters.seasons.map((season) => [season, season]),
    );
    renderPages(response);
  }

  function showFailure(message) {
    qs("#saved-layout-list").textContent = message;
    qs("#saved-layout-pages").innerHTML = "";
    qs("#saved-layout-range").textContent = "";
    onLoaded(null);
  }

  function loadSavedLayouts() {
    const request = ++lastRequest;
    const filters = currentFilters();
    const filtered = Object.values(filters).some(Boolean);
    const list = qs("#saved-layout-list");
    list.classList.add("loading");
    qs("#saved-layout-clear").classList.toggle("hidden", !filtered);

    return $.ajax({
      url: "/ajax/trialallocation/list_layouts",
      method: "GET",
      dataType: "json",
      data: { ...filters, page },
    })
      .then(
        (response) => {
          // an older answer can arrive after a newer one
          if (request !== lastRequest) return;
          if (!response.success) {
            showFailure(response.error || "Could not list the saved layouts.");
            return;
          }
          page = response.page;
          render(response, filtered);
          // the number of all saved layouts is only known without filters
          if (!filtered) onLoaded(response.total);
        },
        (xhr, status, error) => {
          if (request !== lastRequest) return;
          console.error("Failed to list the saved layouts:", error);
          showFailure("Could not list the saved layouts.");
        },
      )
      .always(() => {
        if (request === lastRequest) list.classList.remove("loading");
      });
  }

  function initSavedLayouts() {
    const loadFirstPage = () => {
      page = 1;
      loadSavedLayouts();
    };
    let typing = null;
    qs("#saved-layout-search").addEventListener("input", () => {
      clearTimeout(typing);
      typing = setTimeout(loadFirstPage, 300);
    });
    Object.values(FILTERS).forEach((id) =>
      qs(id).addEventListener("change", loadFirstPage),
    );
    qs("#saved-layout-clear").addEventListener("click", () => {
      clearTimeout(typing);
      ["#saved-layout-search", ...Object.values(FILTERS)].forEach((id) => {
        qs(id).value = "";
      });
      loadFirstPage();
    });
    return loadSavedLayouts();
  }

  return { initSavedLayouts, loadSavedLayouts };
}
