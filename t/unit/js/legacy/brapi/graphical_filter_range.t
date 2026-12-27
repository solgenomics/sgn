use strict;
use warnings;

use File::Temp qw(tempfile);
use Test::More;

my $node = `which node 2>/dev/null`;
chomp($node);
plan skip_all => 'node is not installed' if !$node;
plan skip_all => 'jsdom is not installed (run npm install in js/)' if !-d 'js/node_modules/jsdom';

my ($fh, $harness) = tempfile(SUFFIX => '.js', UNLINK => 1);
print {$fh} do { local $/; <DATA> };
close($fh);

is(system($node, $harness), 0, 'typed bounds update and clear the graphical filter');
done_testing();

__DATA__
const assert = require('assert').strict;
const fs = require('fs');
const path = require('path');
const { JSDOM } = require(path.resolve('js/node_modules/jsdom'));

const dom = new JSDOM('<div id="filter"></div><table id="results"></table>', {
    runScripts: 'outside-only',
    pretendToBeVisual: true
});
const window = dom.window;
for (const file of ['jquery.js', 'jquery/dataTables.js', 'd3/d3v4Min.js', 'brapi/GraphicalFilter.js']) {
    window.eval(fs.readFileSync(path.join('js', 'source', 'legacy', file), 'utf8'));
}

function observations(records) {
    return {
        map: (fn) => observations(records.map(fn)),
        all: (fn) => { fn(records); return observations(records); }
    };
}

const document = window.document;
function change(field, value) {
    field.value = value;
    field.dispatchEvent(new window.Event('change', { bubbles: true }));
}

try {
    const values = [-1, 0, 0.125, 0.5, 2.5].map((weight) => ({weight}));
    const filter = window.GraphicalFilter(observations(values), (record) => record, () => ({}), []);
    filter.draw('#filter', '#results');
    document.querySelector('a.dropdown-item').click();
    change(document.querySelector('#filter select'), 'weight');
    const [lower, upper] = document.querySelectorAll('.filter-range-form');
    const matches = () => Array.from(filter.results_table.rows({search: 'applied'}).data(),
        (row) => row.traits.weight);

    change(lower, '0');
    assert.deepEqual(matches(), [-1, 0, 0.125, 0.5, 2.5]);
    change(upper, '0.125');
    assert.deepEqual(matches(), [0, 0.125]);
    change(lower, '0.125');
    assert.deepEqual(matches(), [0.125]);
    change(upper, '0');
    assert.equal(upper.validity.customError, true);
    assert.deepEqual(matches(), [0.125]);
    change(upper, '0.5');
    assert.equal(upper.validity.customError, false);
    assert.deepEqual(matches(), [0.125, 0.5]);
    change(lower, '1');
    change(upper, '2');
    assert.deepEqual(matches(), []);
    const brush = document.querySelector('#filter svg .brush');
    window.d3.select(brush).call(filter.root.children[0].brush.move, [10, 80]);
    assert.ok(window.d3.brushSelection(brush));
    change(lower, '');
    change(upper, '');
    assert.deepEqual(matches(), [-1, 0, 0.125, 0.5, 2.5]);
    assert.equal(window.d3.brushSelection(brush), null);
} finally {
    window.close();
}
