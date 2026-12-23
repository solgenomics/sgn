
function stock_detail_page_init_dialogs() {
        jQuery('#stock_trials_info_popup').dialog({
	'autoOpen' : false,
	'modal' : true,
	'height' : 600,
	'width' : 700,
	'buttons' : {
	    'OK' : function() {
		jQuery('#stock_trials_info_popup').dialog("close");
	    }
	}

    });

    jQuery('#remove_parent_dialog').dialog({
	'autoOpen' : false,
	'modal' : true,
	'title' : 'Remove a parent',
	'height' : 300,
	'width' : 400,
	'buttons' : {
	    'Done' : function() {
		jQuery('#remove_parent_dialog').dialog("close");
	    },

	}

    });


}

function show_stock_trial_detail(stock_id, stock_name, trial_id, trial_name) {
    jQuery('#stock_trials_info_popup').dialog("option", "title", "Phenotypic data for "+stock_name+" from trial "+trial_name);
    jQuery('#stock_trials_info_popup').dialog("open");
    jQuery('#stock_trials_info_table').DataTable().destroy();

    jQuery('#stock_trials_info_table').DataTable( {
	ajax: '/stock/'+stock_id+'/datatables/trial/'+trial_id,
    });
}

function get_remove_parents_list(stock_id) {
    jQuery.ajax( {
	url : '/ajax/stock/parents?stock_id='+stock_id,
	success: function(response) {
	    var html = "";
	    for (var n=0; n<response.relationships.length; n++) {
		var parent = response.relationships[n];
		html += jQuery('<span>').text(parent.parent_name).html() + ' (' + parent.parent_type + ')&nbsp;&nbsp;<a href="javascript:remove_parents('+response.stock_id+','+ parent.parent_id+ ',\'' + parent.parent_type + '\');" ><font color="red" >X</font></a><br /><br />';

	    }

	    jQuery('#remove_parent_list').html(html);
	},
	error: function(response) {
	    alert("an error occurred.");
	}
    });

}

function remove_parents(stock_id, parent_id, parent_type) {
    var yes = confirm("Are you sure you want to remove this parent?");
    if (yes) {
	jQuery.ajax( {
	    url: '/ajax/stock/parent/remove',
	    type: 'POST',
	    data: { 'stock_id' : stock_id, 'parent_id' : parent_id, 'parent_type' : parent_type },
	    success : function(response) {
		if (response.error) {
		    alert(response.error);
		}
		else {
		    alert("The parent has been removed.");
		    jQuery('#remove_parent_dialog').dialog("close");
		    window.location.href = '/stock/'+stock_id+'/view';

		}
	    }
	});

    }

}

/** Load the paired parents dialog and save selected stock IDs. */
function init_stock_parents_dialog() {
    const $ = jQuery;
    const form = $('#add_parent_dialog_form');
    if (!form.length) { return; }

    const stockId = form.data('stock-id');
    const modal = $('#add_parent_dialog');
    const fields = { female: $('#add_parent_female'), male: $('#add_parent_male') };
    const crossType = $('#add_parent_cross_type');
    const save = $('#add_parent_submit');
    const error = $('#add_parent_error');
    const replace = $('#replace_saved_parents');
    const roles = Object.keys(fields);
    const minParentLength = 2;
    let saved;
    let selected = {};
    let pending = false;

    function updateReplacement() {
        const changed = roles.filter(role => saved[role] && selected[role]
            && String(saved[role].id) !== String(selected[role].id));
        $('#replace_saved_parents_option').prop('hidden', !changed.length);
        $('#replace_saved_parents_label').text('Replace ' + changed.map(role => role + ' parent ' + saved[role].name).join(' and '));
        replace.prop('checked', false);
    }

    roles.forEach(role => {
        fields[role].on('input', () => {
            selected[role] = null;
            if (saved) { updateReplacement(); }
        }).autocomplete({
            appendTo: modal,
            minLength: minParentLength,
            source: (request, respond) => {
                const term = request.term.trim();
                if (Array.from(term).length < minParentLength) { respond([]); return; }
                $.getJSON('/ajax/stock/pedigree_parent_autocomplete', { parent_type: role, term })
                    .done(respond).fail(() => respond([]));
            },
            focus: () => false,
            select: (event, ui) => {
                selected[role] = ui.item;
                fields[role].val(ui.item.value);
                if (saved) { updateReplacement(); }
                return false;
            }
        });
    });

    $('#add_parent_link').on('click', () => {
        if (pending) { return; }
        saved = null;
        selected = {};
        pending = true;
        save.prop('disabled', true);
        error.text('');
        roles.forEach(role => fields[role].val('').prop('disabled', true));
        crossType.find('.saved-cross-type').remove();
        crossType.val('').prop('disabled', true);
        $('#replace_saved_parents_option').prop('hidden', true);
        modal.modal('show');
        $.ajax({ url: '/stock/' + stockId + '/edit_parents', dataType: 'json', cache: false })
            .done(response => {
                if (!response || response.error || !Object.prototype.hasOwnProperty.call(response, 'cross_type')) {
                    error.text(response && response.error || 'Could not load the saved parents.');
                    return;
                }
                saved = response;
                roles.forEach(role => {
                    selected[role] = saved[role];
                    fields[role].val(saved[role] ? saved[role].name : '').prop('disabled', false);
                });
                const type = saved.cross_type || (saved.female || saved.male ? '' : 'biparental');
                crossType.val(type);
                if (crossType.val() === null) {
                    crossType.append($('<option>').addClass('saved-cross-type').val(type).text(type)).val(type);
                }
                crossType.prop('disabled', false);
                updateReplacement();
                save.prop('disabled', false);
            })
            .fail(() => error.text('Could not load the saved parents.'))
            .always(() => { pending = false; });
    });

    form.on('submit', event => {
        event.preventDefault();
        if (!saved || pending) { return; }
        error.text('');
        if (!selected.female || (fields.male.val() && !selected.male)) {
            error.text('Select the parents from the suggestions.');
            return;
        }
        if (!$('#replace_saved_parents_option').prop('hidden') && !replace.prop('checked')) {
            error.text('Confirm replacement of the saved parents.');
            return;
        }
        const data = { stock_id: stockId, cross_type: crossType.val() };
        roles.forEach(role => {
            if (selected[role]) { data[role + '_parent_id'] = selected[role].id; }
            if (replace.prop('checked') && saved[role]) {
                data.replace_existing = 1;
                data['expected_' + role + '_parent_id'] = saved[role].id;
            }
        });
        pending = true;
        save.prop('disabled', true);
        $.ajax({ url: '/ajax/stock/add_stock_parents', type: 'POST', dataType: 'json', data: data })
            .done(response => {
                if (response && response.success === 1) {
                    location.reload(); // Pedigree information appears in several sections.
                    return;
                }
                error.text(response && response.error || 'Could not save the parents.');
            })
            .fail(() => error.text('Could not save the parents. Reopen the dialog before trying again.'))
            .always(() => {
                pending = false;
                save.prop('disabled', false);
            });
    });
}

function obsoleteStock(stock_id, stock_name){
    showObsoleteDialog(stock_id, stock_name, true);
}

function unObsoleteStock(stock_id, stock_name){
    showObsoleteDialog(stock_id, stock_name, false);
}

function showObsoleteDialog(stock_id, stock_name, obsolete) {
    let html = '';
    html = html + '<form class="form-horizontal"><div class="form-group"><label class="col-sm-4 control-label">Stock Name: </label><div class="col-sm-8" ><input class="form-control" id="obsolete_stock_name" name="obsolete_stock_name" value="'+stock_name+'" disabled></div></div>';
    html = html + '<div class="form-group"><label class="col-sm-4 control-label">Note: </label><div class="col-sm-8" ><input class="form-control" id="obsolete_note" name="obsolete_note" placeholder="Optional"></div></div></form>';
    html = html + '<div class="form-group"><input id="obsolete_stock_id" type="hidden" value="'+stock_id+'"/>';

    jQuery("#obsoleteStockDialog").html(obsolete ? "Obsolete This Stock" : "Un-Obsolete This Stock");
    jQuery("#obsolete_stock_submit").html(obsolete ? "Obsolete" : "Un-Obsolete");
    jQuery("#obsolete_stock_submit").data("obsolete", obsolete ? 'true' : 'false');
    jQuery('#obsolete_stock_div').html(html);
    jQuery('#obsolete_stock_dialog').modal('show');
}

jQuery(document).ready(function($) {
    init_stock_parents_dialog();

    jQuery('#obsolete_stock_submit').click( function() {
        const obsolete = jQuery(this).data("obsolete") === 'true';
        const note = jQuery('#obsolete_note').val();
        const stock_id = jQuery('#obsolete_stock_id').val();
        if (!stock_id) {
            alert ("Error retrieving stock id");
            return;
        }

        const stock_name = jQuery('#obsolete_stock_name').val();
        if (!stock_name) {
            alert ("Error retrieving stock name");
            return;
        }

        const confirmation = confirm('Are you sure you want to ' + (obsolete ? 'obsolete' : 'un-obsolete') + ' this stock?' + "  " + stock_name);

        if (confirmation) {
            jQuery.ajax({
                url: '/stock/obsolete',
                data : {
                    'stock_id' : stock_id,
                    'is_obsolete': obsolete ? 1 : 0,
                    'obsolete_note': note,
                },
                beforeSend: function(response){
                    jQuery('#working_modal').modal('show');
                },
                success: function(response){
                    console.log(response);
                    jQuery('#working_modal').modal('hide');
                    if (response.error) {
                        alert(response.error);
                    }
                    if (response.success == 1) {
                        jQuery('#obsolete_stock_dialog').modal('hide');
                        jQuery('#obsolete_stock_message_dialog').modal('show');
                    }
                },                
                error: function(response){
                    jQuery('#working_modal').modal('hide');
                    alert("Error obsoleting stock.");
                }
            });
        }
    });

    jQuery("#dismiss_obsolete_stock_message_dialog").click(function(){
        location.reload();
    });

});
