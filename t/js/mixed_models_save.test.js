// Run with the other JavaScript tests: cd js && npm install && node run-tests.js
import test from "tape";
import "../../js/source/legacy/jquery.js";
import { init } from "../../js/source/entries/mixedmodels.js";

test("mixed model results are saved with the dataset and model of their run", t => {
    const $ = jQuery;
    $(`<div id="mixedmodel_tool"></div>
        <input type="checkbox" name="mixed_model_dataset_select_checkbox" value="1">
        <input type="checkbox" name="mixed_model_dataset_select_checkbox" value="2">
        <button id="mixed_model_analysis_prepare_button"></button>
        <div id="tempfile"></div>
        <div id="model_string"></div>
        <button id="run_mixed_model_button"></button>
        <button id="open_store_adjusted_blups_dialog_button"></button>
        <button id="open_store_blups_dialog_button"></button>
        <button id="open_store_adjusted_blues_dialog_button"></button>
        <button id="open_store_blues_dialog_button"></button>
        <input id="generic_save_analysis_dataset_id">
        <input id="generic_save_analysis_protocol">
        <input id="generic_save_analysis_model_training_data_file">`).appendTo(document.body);
    window.get_select_box = () => {};
    window.alert = message => t.fail(message);
    $.fn.modal = $.fn.tab = $.fn.draggable = $.fn.droppable = function () { return this; };

    let prepare_error;
    $.ajax = options => options.success(options.url === "/ajax/mixedmodels/prepare"
        ? { error: prepare_error, factors: [], tempfile: "file_of_" + options.data.dataset_id }
        : { method: "random", accession_names: ["A"], traits: ["T"], input_file: options.data.tempfile });

    const select = id => $("input[name=mixed_model_dataset_select_checkbox]").each((i, box) => { box.checked = box.value === id; });
    const prepare = () => $("#mixed_model_analysis_prepare_button").trigger("click");
    const run = () => $("#run_mixed_model_button").trigger("click");
    const saved = button => {
        $("#open_store_" + button + "_dialog_button").trigger("click");
        return ["dataset_id", "protocol", "model_training_data_file"].map(field => $("#generic_save_analysis_" + field).val());
    };

    init("mixedmodel_tool");
    select("1");
    prepare();
    $("#model_string").text("T ~ (1|accession)");
    run();
    const first_run = ["1", "T ~ (1|accession)", "file_of_1"];
    t.deepEqual(saved("adjusted_blups"), first_run, "saved right after the run");

    select("2");
    $("#model_string").text("T ~ accession");
    for (const button of ["adjusted_blups", "blups", "adjusted_blues", "blues"]) {
        t.deepEqual(saved(button), first_run, button + ": another dataset and model are selected, but not run");
    }

    prepare();
    t.deepEqual(saved("blups"), first_run, "the other dataset is prepared, but not run");

    run();
    t.deepEqual(saved("blups"), ["2", "T ~ accession", "file_of_2"], "the other dataset is run");

    select("1");
    prepare_error = "no traits";
    window.alert = () => {};
    prepare();
    run();
    t.equal(saved("blups")[0], "2", "a dataset that could not be prepared does not label the next run");
    t.end();
});
