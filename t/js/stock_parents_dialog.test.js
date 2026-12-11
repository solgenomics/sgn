// Run with the existing harness: cd js && node run-tests.js ../t/js/stock_parents_dialog.test.js
import test from "tape";
import "../../js/source/legacy/jquery.js";
import "../../js/source/legacy/CXGN/Stock.js";

test("the stock parents dialog saves selected IDs after replacement is confirmed", t => {
    const $ = jQuery;
    const fixture = $(`
        <button id="add_parent_link">Edit parents</button>
        <div id="add_parent_dialog">
            <form id="add_parent_dialog_form" data-stock-id="12">
                <input id="add_parent_female">
                <input id="add_parent_male">
                <select id="add_parent_cross_type"><option value="biparental">biparental</option></select>
                <div id="replace_saved_parents_option">
                    <input type="checkbox" id="replace_saved_parents">
                    <span id="replace_saved_parents_label"></span>
                </div>
                <p id="add_parent_error"></p>
                <button id="add_parent_submit">Save</button>
            </form>
        </div>`).appendTo(document.body);
    const ajax = $.ajax;
    const autocomplete = $.fn.autocomplete;
    const modal = $.fn.modal;
    const posts = [];
    $.fn.modal = function () { return this; };
    $.fn.autocomplete = function (options) { return this.data("select-parent", options.select); };
    $.ajax = options => {
        const result = $.Deferred();
        if (options.type === "POST") {
            posts.push(options.data);
            result.resolve({ error: "Could not save the parents." });
        } else {
            result.resolve({ female: { id: 21, name: "Female" }, male: { id: 22, name: "Male" }, cross_type: "biparental" });
        }
        return result.promise();
    };

    window.init_stock_parents_dialog();
    $("#add_parent_link").trigger("click");
    t.equal($("#add_parent_female").val(), "Female", "shows the saved female parent");
    $("#add_parent_female").data("select-parent")(null, { item: { id: 23, value: "Female" } });
    t.notOk($("#replace_saved_parents_option").prop("hidden"), "a different ID with the same name needs confirmation");
    $("#add_parent_dialog_form").trigger("submit");
    t.equal(posts.length, 0, "save waits for confirmation");
    $("#replace_saved_parents").prop("checked", true);
    $("#add_parent_dialog_form").trigger("submit");
    t.deepEqual(posts[0], {
        stock_id: 12, female_parent_id: 23, male_parent_id: 22, cross_type: "biparental",
        replace_existing: 1, expected_female_parent_id: 21, expected_male_parent_id: 22
    }, "posts the selection and the IDs reviewed for replacement");

    $.ajax = ajax;
    $.fn.autocomplete = autocomplete;
    $.fn.modal = modal;
    fixture.remove();
    t.end();
});
