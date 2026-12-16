import '../legacy/jquery.js';
import '../legacy/d3/d3v4Min.js';

var version = '0.01';

export function init(main_div) {
    if (!(main_div instanceof HTMLElement)) {
        main_div = document.getElementById(main_div.startsWith("#") ? main_div.slice(1) : main_div);
    }

    var dataset_id;
    get_select_box("datasets", "qc_dataset_select", { "checkbox_name": "qc_dataset_select_checkbox" });

    jQuery('#qc_analysis_prepare_button').removeClass('active').addClass('inactive');

    $(document).on('click', 'input[name=select_engine]', function (e) {
        get_model_string();
    });

    let outliers = [];
    var trait_selected;
    var tempfile;
    let allData = [];
    var all_traits;

    $(function() {
            var handle = $("#custom-handle");
            $("#outliers_range").slider({
                orientation: "horizontal",
                range: "min",
                max: 10,
                min: 0,
                value: 1.5,
                step: 0.1,
                create: function() {
                    handle.text($(this).slider("value"));
                },
                slide: function(event, ui) {
                    handle.text(ui.value);
                    isFixedMinMax = false;
                    // During a slide the widget still holds the old value: pass the new one.
                    updateBoxplot(isFixedMinMax, minVal, maxVal, ui.value);
                }
            });
        });

    $('#qc_analysis_prepare_button').click(function () {
        dataset_id = get_dataset_id();
        if (dataset_id != false) {
            $.ajax({
                url: '/ajax/qualitycontrol/prepare',
                data: { 'dataset_id': dataset_id },  // No need to call get_dataset_id() again
                success: function (r) {
                    if (r.error) {
                        alert(r.error);
                    } else {
                          if (r.selected_variable) {
                            populateTraitDropdown(r.selected_variable);  // Populate dropdown with traits
                            all_traits = r.selected_variable;
                        }
                        if (r.tempfile) {
                            $('#tempfile').html(r.tempfile);
                        }
                    }
                },
                error: function (jqXHR, textStatus, errorThrown) {
                    alert('Error in AJAX request: ' + errorThrown);
                }
            });
        }
    });

    let isFixedMinMax = false;
    let minVal;
    let maxVal;
    
    $('#selected_variable').on('change', function () {
        trait_selected = $('#trait_select').val();  // Get the selected trait from the dropdown

        if (!trait_selected) {
            $('#trait_boxplot').html('Please select a trait to see the boxplot!');
            return;
        }

        // Fetch tempfile value
        tempfile = $('#tempfile').html();  

        // Check if tempfile is not empty
        if (!tempfile || tempfile.trim() === '') {
            return; // Exit if tempfile is empty
        }

        var outlierMultiplier = multiplierOr15($('#outliers_range').slider("value"));

        $.ajax({
            url: '/ajax/qualitycontrol/grabdata',
            data: { 'file': tempfile, 'trait': trait_selected },
            success: function (r) {
                $('#working_modal').modal("hide");
                showValidatedTrials(r.validated_trials, trait_selected);
                if (r.message) {
                    // Every trial of the dataset is already validated for this trait.
                    traitData = [];
                    globalOutliers = [];
                    d3.select("#trait_boxplot").select("svg").remove();
                    $('#outlier_table tbody, #clean_table tbody').empty();
                    alert(r.message);
                    return;
                } else {
                    traitData = r.data || [];
                    const result = drawBoxplot(traitData, trait_selected, outlierMultiplier, isFixedMinMax, minVal, maxVal );
                    outliers = result.outliers;  // Extract the outliers
                    globalOutliers = outliers;
                    allData = traitData;
                    populateOutlierTable(traitData, trait_selected);
                    populateCleanTable(traitData, outliers, trait_selected);
                }

            },
            error: function (e) {
                alert('Error during AJAX request!');
            }
        });

    });
    
    $("#fixed-min-max").click(function() {
        isFixedMinMax = true;  

        let dataset_id = get_dataset_id();
        minVal = parseFloat(document.getElementById("min-limit").value);
        maxVal = parseFloat(document.getElementById("max-limit").value);

        if (dataset_id) {
            $.ajax({
                url: '/ajax/qualitycontrol/prepare',
                data: { 'dataset_id': dataset_id },
                success: function (r) {
                    if (r.error) {
                        alert(r.error);
                    } else {
                        if (r.selected_variable) {
                            updateBoxplot(isFixedMinMax, minVal, maxVal);
                        }
                        if (r.tempfile) {
                            $('#tempfile').html(r.tempfile);
                        }
                    }
                },
                error: function (jqXHR, textStatus, errorThrown) {
                    alert('Error in AJAX request: ' + errorThrown);
                }
            });
        }
    });
    
    $('#select_traits_button').on('click', function () {
        populateOtherTraits(all_traits, trait_selected);
    });


    $('#store_outliers_button').click(function () {
        // The other traits ticked now (an unticked box is not sent), and every trial
        // checked for this trait, with or without an outlier.
        const checkedTraits = $('input[name="new_trait_options"]:checked').map(function () {
            return $(this).val();
        }).get();
        $.ajax({
            url: '/ajax/qualitycontrol/storeoutliers',
            method: "POST",
            data: {"outliers": JSON.stringify(globalOutliers), "trait":trait_selected, "othertraits": JSON.stringify(checkedTraits),
                   "trials": JSON.stringify(trialNames(traitData))
            },
            success: function(response) {
                if(response.is_curator === 1) {
                    $('#store_outliers_button').prop("disabled", false);
                    alert('Outliers successfully stored!');
                } else {
                    $('#store_outliers_button').prop("disabled", true);
                    alert("Only curators or breeders are allowed to validated trials. Please contact a curator.", response.is_curator);
                }
                

            },
            error: function(xhr, status, error) {
                alert('Error saving outliers: ' + error);
                console.log(xhr, status);
            }
        });
    });

    $('#restore_outliers_button').click(function () {
        $.ajax({
            url: '/ajax/qualitycontrol/datarestore',
            data: { 'file': tempfile, 'trait': trait_selected },
            success: function (r) {
                $('#working_modal').modal("hide");
                if (r.message) {
                    alert(r.message); 
                    return;
                } else {
                    var trialNames = r.data;
                    $.ajax({
                        url: '/ajax/qualitycontrol/restoreoutliers',
                        method: "POST",
                        data: {"outliers": JSON.stringify(trialNames), "trait":trait_selected,
                        },
                        success: function (r) {
                            if (r.is_curator === 1) {
                                $('#restore_outliers_button').prop("disabled", false);
                                alert("Data successfully restored!");
                            } else {
                                $('#restore_outliers_button').prop("disabled", true);
                                alert("Only curators are allowed undo validated trial. Please contact a curator.");
                            }
                        },
                        error: function () {
                            alert('Error during restore!');
                        }
                    });
                }
            },
            error: function () {
                alert('Error during AJAX request!');
            }
        });
    });

}

function populateOtherTraits(traitsHTML, traitSelected) {
    const $traitContainer = $('#other_traits');
    $traitContainer.empty();

    const $traits = $(traitsHTML);  // Parse the HTML into jQuery elements
    const traitsArray = $traits.map(function() {
        return $(this).val();  // Get the value of each trait input element
    }).get();  // Convert jQuery object to a regular array

    const filteredTraits = traitsArray.filter(trait => !traitSelected.includes(trait));

    filteredTraits.forEach(trait => {
        const $checkbox = $('<input>', {
            type: 'checkbox',
            name: 'new_trait_options',
            value: trait
        });

        const $label = $('<label>').text(trait);

        const $div = $('<div>').append($checkbox).append($label);
        $traitContainer.append($div);
    });
}

var globalOutliers = [];
// The rows of the selected trait, as /ajax/qualitycontrol/grabdata returned them
// (trials already validated for the trait are left out by the server).
var traitData = [];

// A phenotype value as a number; a decimal comma is read as a decimal point.
export function toNumber(value) {
    if (value === null || value === undefined) { return NaN; }
    const text = String(value).trim();
    if (text === '') { return NaN; }
    return parseFloat(text.replace(',', '.'));
}

// The slider's multiplier; 0 is a valid value (fences at Q1 and Q3).
export function multiplierOr15(value) {
    const m = (typeof value === 'number') ? value : parseFloat(value);
    return isNaN(m) ? 1.5 : m;
}

// The distinct trial names of the rows, in first-seen order.
export function trialNames(data) {
    const names = [];
    (data || []).forEach(row => {
        if (row.studyName && !names.includes(row.studyName)) { names.push(row.studyName); }
    });
    return names;
}

function showValidatedTrials(trials, trait) {
    let $note = $('#qc_validated_note');
    if (!$note.length) {
        $note = $('<div id="qc_validated_note" class="alert alert-info"></div>');
        $('#trait_boxplot').before($note);
    }
    if (trials && trials.length) {
        $note.text('Already validated for ' + trait + ', left out of this check: ' + trials.join(', ')).show();
    } else {
        $note.empty().hide();
    }
}

// Redraw from the rows already loaded; the multiplier is passed by the slider
// while it moves, otherwise read from it.
function updateBoxplot(isFixed, minValue, maxValue, multiplier) {
    var trait_selected = $('#trait_select').val();

    if (!trait_selected || !traitData.length) {
        return;
    }

    const outlierMultiplier = multiplierOr15(multiplier === undefined ? $("#outliers_range").slider("value") : multiplier);

    const result = drawBoxplot(traitData, trait_selected, outlierMultiplier, isFixed, minValue, maxValue);
    const outliers = result.outliers || [];
    populateCleanTable(traitData, outliers, trait_selected);
    globalOutliers = outliers;
}

function calculateStatistics(values) {
    if (values.length === 0) return { min: null, max: null, sd: null, cv: null };

    const min = Math.min(...values);
    const max = Math.max(...values);
    const mean = values.reduce((acc, val) => acc + val, 0) / values.length;
    const sd = Math.sqrt(values.reduce((acc, val) => acc + Math.pow(val - mean, 2), 0) / values.length);
    const cv = (sd / mean) * 100;

    return { min, max, mean, sd, cv };
}


function populateOutlierTable(data, trait) {
    const tableBody = document.querySelector("#outlier_table tbody"); 

    tableBody.innerHTML = ''; // Clear existing table content
    const groupedData = {};

    data.forEach(item => {
        const value = toNumber(item[trait]);


        if (item.locationDbId && item.studyName && !isNaN(value)) {
            const identifier = `${item.locationDbId}-${item.studyName}`;

            if (!groupedData[identifier]) {
                groupedData[identifier] = {
                    locationDbId: item.locationDbId,
                    locationName: item.locationName,
                    studyName: item.studyName,
                    values: [] 
                };
            }
            groupedData[identifier].values.push(value);
        }
    });


    for (const key in groupedData) {
        const dataGroup = groupedData[key];
        const stats = calculateStatistics(dataGroup.values); 
        const row = tableBody.insertRow();
        const cell1 = row.insertCell(0);
        const cell2 = row.insertCell(1);
        const cell3 = row.insertCell(2);
        const cell4 = row.insertCell(3);
        const cell5 = row.insertCell(4);
        const cell6 = row.insertCell(5);
        const cell7 = row.insertCell(6);
        const cell8 = row.insertCell(7);

        // Populate the cells with data, checking for null or undefined values
        cell1.innerHTML = dataGroup.locationDbId || 'N/A';
        cell2.innerHTML = dataGroup.locationName || 'N/A';
        cell3.innerHTML = dataGroup.studyName || 'N/A';
        cell4.innerHTML = stats.min !== null ? stats.min.toFixed(2) : 'N/A';
        cell5.innerHTML = stats.max !== null ? stats.max.toFixed(2) : 'N/A';
        cell6.innerHTML = stats.mean !== null ? stats.mean.toFixed(2) : 'N/A';
        cell7.innerHTML = stats.sd !== null && !isNaN(stats.sd) ? stats.sd.toFixed(2) : 'N/A';
        cell8.innerHTML = stats.cv !== null && !isNaN(stats.cv) ? stats.cv.toFixed(2) + '%' : 'N/A';
    }
}


function populateCleanTable(data, outliers, trait) {
    const tableBody = document.querySelector("#clean_table tbody");
    tableBody.innerHTML = ''; // Clear existing table content

    // Create a Set of outlier plot names for quick lookup
    const outlierPlotNames = new Set(outliers.map(outlier => outlier.plotName));
    const groupedData = {};

    data.forEach(item => {
        if (outlierPlotNames.has(item.observationUnitName)) {
            return; // Skip this item if it's an outlier
        }

        // Extract the value from the specified trait
        const value = toNumber(item[trait]);

        if (item.locationDbId && item.studyName) {
            const identifier = `${item.locationDbId}-${item.studyName}`;
            if (!groupedData[identifier]) {
                groupedData[identifier] = {
                    locationDbId: item.locationDbId,
                    locationName: item.locationName,
                    studyName: item.studyName,
                    values: []
                };
            }
            groupedData[identifier].values.push(value);
        }
    });

    for (const key in groupedData) {
        const dataGroup = groupedData[key];
        const stats = calculateStatistics(dataGroup.values); 
        const row = tableBody.insertRow();
        const cell1 = row.insertCell(0);
        const cell2 = row.insertCell(1);
        const cell3 = row.insertCell(2);
        const cell4 = row.insertCell(3);
        const cell5 = row.insertCell(4);
        const cell6 = row.insertCell(5);
        const cell7 = row.insertCell(6);
        const cell8 = row.insertCell(7);

        // Populate the cells with data, checking for null or undefined values
        cell1.innerHTML = dataGroup.locationDbId || 'N/A';
        cell2.innerHTML = dataGroup.locationName || 'N/A';
        cell3.innerHTML = dataGroup.studyName || 'N/A';
        cell4.innerHTML = stats.min !== null ? stats.min.toFixed(2) : 'N/A';
        cell5.innerHTML = stats.max !== null ? stats.max.toFixed(2) : 'N/A';
        cell6.innerHTML = stats.mean !== null ? stats.mean.toFixed(2) : 'N/A';
        cell7.innerHTML = stats.sd !== null && !isNaN(stats.sd) ? stats.sd.toFixed(2) : 'N/A';
        cell8.innerHTML = stats.cv !== null && !isNaN(stats.cv) ? stats.cv.toFixed(2) + '%' : 'N/A';
    }
}



// Fences per trial: values of one trial are never pooled with another trial at the
// same location. Returns the boxes and the outlier rows (an empty list if none).
export function computeBoxplot(data, selected_trait, outlierMultiplier, isFixedMinMax, minVal, maxVal) {
  outlierMultiplier = multiplierOr15(outlierMultiplier);

  const groups = new Map();
  (data || []).forEach(row => {
    const key = row.studyName || 'N/A';
    if (!groups.has(key)) { groups.set(key, []); }
    groups.get(key).push(row);
  });

  let allOutliers = [];

  const boxplotData = Array.from(groups, ([trialName, rows]) => {
    const points = rows
      .map(row => ({ row: row, value: toNumber(row[selected_trait]), plotName: row.observationUnitName }))
      .filter(p => !isNaN(p.value));
    const values = points.map(p => p.value);

    if (values.length < 4) {
      return {
        trialName: trialName,
        values: [],
        points: [],
        outliers: [],
        q1: null,
        q3: null,
        iqr: null,
        lowerBound: null,
        upperBound: null,
        min: null,
        max: null,
        median: null
      };
    }

    values.sort(d3.ascending);
    const q1 = d3.quantile(values, 0.25);
    const q3 = d3.quantile(values, 0.75);
    const iqr = Math.max(0, q3 - q1);

    // Calculate lower and upper bounds based on isFixedMinMax
    let lowerBound, upperBound;
    if (isFixedMinMax) {
      // Use the provided minVal and maxVal for all trials
      lowerBound = minVal;
      upperBound = maxVal;
    } else {
      lowerBound = q1 - outlierMultiplier * iqr;
      upperBound = q3 + outlierMultiplier * iqr;
    }

    const median = d3.quantile(values, 0.5);

    points.forEach(p => { p.isOutlier = p.value < lowerBound || p.value > upperBound; });
    const outlierPoints = points.filter(p => p.isOutlier);

    allOutliers = allOutliers.concat(outlierPoints.map(p => ({
      locationDbId: p.row.locationDbId,
      studyName: p.row.studyName,
      locationName: p.row.locationName,
      plotName: p.plotName,
      trait: selected_trait,
      value: p.value
    })));

    return {
      trialName: trialName,
      values,
      points,
      outliers: outlierPoints.map(p => p.value),
      q1,
      q3,
      iqr,
      lowerBound,
      upperBound,
      min: d3.min(values),
      max: d3.max(values),
      median
    };
  });

  return { boxplotData: boxplotData, outliers: allOutliers };
}

function drawBoxplot(data, selected_trait, outlierMultiplier, isFixedMinMax, minVal, maxVal) {
  const computed = computeBoxplot(data, selected_trait, outlierMultiplier, isFixedMinMax, minVal, maxVal);
  const boxplotData = computed.boxplotData;
  const allOutliers = computed.outliers;

    // Drawing the boxplot
    // Room on the left for the trial names
    const longestName = d3.max(boxplotData, d => String(d.trialName).length) || 0;
    const margin = {top: 10, right: 30, bottom: 50, left: Math.min(240, Math.max(40, 20 + 7 * longestName))},
          width = 800 - margin.left - margin.right,
          height = 400 - margin.top - margin.bottom;

    d3.select("#trait_boxplot").select("svg").remove();
    
    const svg = d3.select("#trait_boxplot")
        .append("svg")
        .attr("width", width + margin.left + margin.right)
        .attr("height", height + margin.top + margin.bottom)
        .append("g")
        .attr("transform", "translate(" + margin.left + "," + margin.top + ")");

    const x = d3.scaleLinear()
    .domain([d3.min(boxplotData, d => d.min), d3.max(boxplotData, d => d.max)])
    .range([0, width]);

    const y = d3.scaleBand()
        .domain(boxplotData.map(d => d.trialName))
        .range([0, height])
        .padding(0.1);

    const boxWidth = y.bandwidth() / 2; 

    const boxplotGroup = svg.selectAll(".boxplot")
        .data(boxplotData.filter(d => d.values.length > 0)) // Skip empty groups
        .enter().append("g")
        .attr("class", "boxplot")
        .attr("transform", d => "translate(0," + (y(d.trialName) + y.bandwidth() / 2) + ")");

    // Draw boxes
    boxplotGroup.append("rect")
        .attr("x", d => x(d.q1))
        .attr("y", -boxWidth / 2)
        .attr("width", d => x(d.q3) - x(d.q1))
        .attr("height", boxWidth)
        .attr("stroke", "black")
        .attr("fill", "#9c9ede");

    // Draw median line
    boxplotGroup.append("line")
        .attr("x1", d => x(d.median))
        .attr("x2", d => x(d.median))
        .attr("y1", -boxWidth / 2)
        .attr("y2", boxWidth / 2)
        .attr("stroke", "black");

    // Draw whiskers
    boxplotGroup.append("line")
        .attr("x1", d => x(d.min))
        .attr("x2", d => x(d.max))
        .attr("y1", 0)
        .attr("y2", 0)
        .attr("stroke", "black");

    // X-axis
    svg.append("g")
        .attr("transform", `translate(0,${height})`) // Position at the bottom
        .call(d3.axisBottom(x))
        .selectAll("text") // Add rotation if labels overlap
        .attr("transform", "translate(0,5)")
        .style("text-anchor", "middle");

    // X-axis label
    svg.append("text")
        .attr("class", "x-label")
        .attr("text-anchor", "middle")
        .attr("x", width / 2)
        .attr("y", height + margin.bottom - 10) // Ensure it's visible within margins
        .text(selected_trait); // Add trait name

    // Y-axis
    svg.append("g")
        .call(d3.axisLeft(y));

    // Y-axis label
    svg.append("text")
        .attr("class", "y-label")
        .attr("text-anchor", "middle")
        .attr("x", -height / 2) // Position in the center of the Y-axis
        .attr("y", -margin.left + 10) // Ensure it's within margins
        .attr("transform", "rotate(-90)") // Rotate to match Y-axis orientation
        .text("Trial");


    // Draw individual points with jitter
    const pointGroup = svg.selectAll(".point")
        .data(boxplotData.filter(d => d.values.length > 0)) // Skip empty groups
        .enter().append("g")
        .attr("class", "point")
        .attr("transform", d => "translate(0," + y(d.trialName) + ")");

    // Create a tooltip div (one at a time: drop the one of the previous drawing)
    d3.select("body").selectAll("div.qc-tooltip").remove();
    const tooltip = d3.select("body").append("div")
        .attr("class", "tooltip qc-tooltip")
        .style("opacity", 0)
        .style("position", "absolute") // Ensure it's positioned relative to the cursor
        .style("background", "#fff") // Tooltip background color
        .style("border", "1px solid #ccc") // Border for better visibility
        .style("border-radius", "4px")
        .style("padding", "5px") // Add padding for text readability
        .style("pointer-events", "none"); // Prevent mouse interaction with the tooltip

    // Draw circles for all points (including outliers)
    pointGroup.selectAll("circle")
        .data(d => d.points)
        .enter().append("circle")
        .attr("cx", d => x(d.value))
        .attr("cy", d => (Math.random() - 0.5) * boxWidth + boxWidth / 2) // Center and add jitter
        .attr("r", 3) // Set a fixed radius for points
        .attr("fill", d => d.isOutlier ? "#d9534f" : "#5cb85c") // Outliers are red, non-outliers are green
        .on("mouseover", function(d) {  // d3 v4: (datum, index), the event is d3.event
            const event = d3.event;
            tooltip.transition()
                .duration(200)
                .style("opacity", .9); // Fade in the tooltip

            // Add plotName and value to the tooltip content
            tooltip.html(`<strong>Plot:</strong> ${d.plotName}<br><strong>Value:</strong> ${d.value}`)
                .style("left", (event.pageX + 10) + "px") // Position tooltip near the cursor
                .style("top", (event.pageY - 28) + "px");
        })
        .on("mouseout", function(d) {
            tooltip.transition()
                .duration(500)
                .style("opacity", 0); // Fade out the tooltip
        });




    // Return both the boxplot data and the outliers (an empty list when there is none;
    // the trials to validate are sent separately)
    return {
        boxplotData: boxplotData,
        outliers: allOutliers
    };

}



function get_dataset_id() {
    var selected_datasets = [];
    jQuery('input[name="qc_dataset_select_checkbox"]:checked').each(function () {
        selected_datasets.push(jQuery(this).val());
    });
    if (selected_datasets.length < 1) {
        alert('Please select at least one dataset!');
        return false;
    } else if (selected_datasets.length > 1) {
        alert('Please select only one dataset!');
        return false;
    } else {
        var dataset_id = selected_datasets[0];
        return dataset_id;
    }
}

function populateTraitDropdown(selectedVariableHTML) {
    var traitSelect = $('#trait_select');  // Dropdown element
    traitSelect.empty();  // Clear previous options

    // Add default "Select a trait" option
    traitSelect.append('<option disabled selected value="">Select a trait</option>');

    // Create a temporary div to hold the HTML string
    var tempDiv = $('<div>').html(selectedVariableHTML);

    // Extract values from the checkboxes in the HTML
    tempDiv.find('input.trait_box').each(function () {
        var traitValue = $(this).val(); 
        traitSelect.append($('<option>', {
            value: traitValue,  
            text: traitValue    
        }));
    });
}
