JSAN.use("CXGN.I18N");

if (typeof jQuery !== 'undefined' && jQuery.fn && jQuery.fn.dataTable) {
    const escapeHtml = text => jQuery('<span>').text(text).html();
    jQuery.extend(true, jQuery.fn.dataTable.defaults, { language: {
        lengthMenu: escapeHtml(gettext('Show _MENU_ entries')),
        search: escapeHtml(gettext('Search:')),
        info: escapeHtml(gettext('Showing _START_ to _END_ of _TOTAL_ entries')),
        infoEmpty: escapeHtml(gettext('Showing 0 to 0 of 0 entries')),
        infoFiltered: escapeHtml(gettext('(filtered from _MAX_ total entries)')),
        emptyTable: escapeHtml(gettext('No data available in table')),
        zeroRecords: escapeHtml(gettext('No matching records found')),
        loadingRecords: escapeHtml(gettext('Loading...')),
        processing: escapeHtml(gettext('Processing...')),
        paginate: { first: escapeHtml(gettext('First')), last: escapeHtml(gettext('Last')),
            next: escapeHtml(gettext('Next')), previous: escapeHtml(gettext('Previous')) }
    } });
}
