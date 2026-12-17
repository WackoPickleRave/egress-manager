// SPDX-License-Identifier: MIT

'use strict';
'require view';
'require rpc';
'require ui';

var callLogs = rpc.declare({
	object: 'luci.egress-manager',
	method: 'logs',
	expect: { '': { logs: '', error: '' } }
});

function formatLogData(data) {
	if (data && data.error)
		return _('Error: %s').format(data.error);
	if (data && data.logs)
		return data.logs;
	return _('No Egress Manager log entries found.');
}

return view.extend({
	load: function() {
		return callLogs().catch(function(error) {
			return { logs: '', error: error.message || String(error) };
		});
	},

	render: function(data) {
		if (data && data.error)
			ui.addNotification(null, E('p', _('Unable to read logs: %s').format(data.error)), 'error');

		this.logNode = E('textarea', {
			style: 'width:100%; height:400px; font-family:monospace;',
			readonly: 'readonly'
		});
		this.logNode.value = formatLogData(data);

		return E('div', { class: 'cbi-map' }, [
			E('h2', _('Egress Manager Logs')),
			E('div', { class: 'cbi-section' }, [ this.logNode ]),
			E('div', { class: 'cbi-section' }, [
				E('button', {
					class: 'cbi-button cbi-button-refresh',
					click: ui.createHandlerFn(this, this.handleRefresh)
				}, _('Refresh'))
			])
		]);
	},

	handleRefresh: function() {
		var self = this;
		return callLogs().catch(function(error) {
			return { logs: '', error: error.message || String(error) };
		}).then(function(data) {
			self.logNode.value = formatLogData(data);
			if (data && data.error)
				ui.addNotification(null, E('p', _('Unable to read logs: %s').format(data.error)), 'error');
		});
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
