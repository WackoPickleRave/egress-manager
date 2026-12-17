// SPDX-License-Identifier: MIT

'use strict';
'require view';
'require uci';
'require rpc';
'require ui';

var callRuntime = rpc.declare({
	object: 'luci.egress-manager',
	method: 'runtime',
	expect: { '': { egresses: {}, groups: {}, state: {}, read_error: null } }
});

var callListStatus = rpc.declare({
	object: 'luci.egress-manager',
	method: 'list_status',
	expect: { '': { lists: {}, read_error: null } }
});

var callApply = rpc.declare({
	object: 'luci.egress-manager',
	method: 'apply',
	nobatch: true,
	expect: { '': { rc: 1, output: '', error: '' } }
});

var callCleanup = rpc.declare({
	object: 'luci.egress-manager',
	method: 'cleanup',
	nobatch: true,
	expect: { '': { rc: 1, output: '', error: '' } }
});

var callJobStatus = rpc.declare({
	object: 'luci.egress-manager',
	method: 'job_status',
	expect: { '': { state: 'idle' } }
});

// Long operations run as background jobs on the router; poll until done.
function runJob(start) {
	return start().then(function(started) {
		if (started.rc !== 0 || !started.job)
			throw new Error(started.error || _('Unable to start the operation.'));
		return waitForJob(started.job);
	});
}

function waitForJob(id) {
	return new Promise(function(resolve) {
		window.setTimeout(resolve, 1000);
	}).then(function() {
		return callJobStatus();
	}).then(function(status) {
		if (status.id !== id)
			throw new Error(_('Another Egress Manager operation replaced this one.'));
		return status.state === 'running' ? waitForJob(id) : status;
	});
}

function countWhere(object, predicate) {
	return Object.keys(object || {}).filter(function(key) {
		return predicate(object[key]);
	}).length;
}

function configLabel(type, id) {
	var sections = uci.sections('egress-manager', type);
	for (var i = 0; i < sections.length; i++)
		if (sections[i]['.name'] === id)
			return sections[i].name || id;
	return id || '-';
}

function currentErrors(runtime, listStatus) {
	var errors = [];

	if (runtime.read_error)
		errors.push(runtime.read_error);
	if (listStatus.read_error)
		errors.push(listStatus.read_error);

	Object.keys(runtime.groups || {}).forEach(function(id) {
		var group = runtime.groups[id] || {};
		if (group.error)
			errors.push('%s: %s'.format(id, group.error));
	});

	Object.keys(runtime.egresses || {}).forEach(function(id) {
		var egress = runtime.egresses[id] || {};
		if (egress.error)
			errors.push('%s: %s'.format(id, egress.error));
	});

	Object.keys(listStatus.lists || {}).forEach(function(id) {
		var list = listStatus.lists[id] || {};
		if (list.source_error)
			errors.push('%s: %s'.format(id, list.source_error));
		L.toArray(list.domain_errors).forEach(function(error) {
			if (error && error.domain)
				errors.push('%s: %s'.format(error.domain, error.error || _('DNS lookup failed')));
		});
	});

	return errors.length ? errors.join('\n') : '-';
}

function valueRow(title, value) {
	return E('div', { class: 'cbi-value' }, [
		E('label', { class: 'cbi-value-title' }, title),
		E('div', { class: 'cbi-value-field', style: 'white-space:pre-wrap' }, String(value))
	]);
}

function replaceOverview(self) {
	return self.load().then(function(data) {
		var next = self.render(data);
		var current = document.querySelector('#maincontent .cbi-map');
		if (current && current.parentNode)
			current.parentNode.replaceChild(next, current);
		return next;
	});
}

return view.extend({
	load: function() {
		return Promise.all([
			uci.load('egress-manager'),
			callRuntime().catch(function(error) {
				return { egresses: {}, groups: {}, state: {}, read_error: error.message || String(error) };
			}),
			callListStatus().catch(function(error) {
				return { lists: {}, read_error: error.message || String(error) };
			})
		]);
	},

	render: function(data) {
		var runtime = data[1] || {};
		var listStatus = data[2] || {};
		var state = runtime.state || {};
		var defaultGroupId = uci.get('egress-manager', 'global', 'default_group');
		var defaultGroup = configLabel('group', defaultGroupId);
		var defaultState = runtime.groups && runtime.groups[defaultGroupId] || {};
		var defaultActiveEgress = configLabel('egress', defaultState.egress);
		var configuredGroups = uci.sections('egress-manager', 'group').length;
		var activeGroups = Object.keys(runtime.groups || {}).length;
		var configuredEgresses = uci.sections('egress-manager', 'egress').length;
		var onlineEgresses = countWhere(runtime.egresses, function(egress) {
			return egress && egress.status === 'online';
		});

		return E('div', { class: 'cbi-map' }, [
			E('h2', _('Egress Manager')),
			E('div', { class: 'cbi-section' }, [
				E('div', { class: 'cbi-section-node' }, [
					valueRow(_('Service Status'), state.enabled ? _('Active') : _('Inactive')),
					valueRow(_('Active / Total Groups'), '%s / %s'.format(activeGroups, configuredGroups)),
					valueRow(_('Online / Total Egresses'), '%s / %s'.format(onlineEgresses, configuredEgresses)),
					valueRow(_('Active Lists'), state.lists_count || 0),
					valueRow(_('Materialized Addresses'), state.cidrs_count || 0),
					valueRow(_('Default Group'), defaultGroup),
					valueRow(_('Default Group Status'), defaultState.status || '-'),
					valueRow(_('Default Group Active Egress'), defaultActiveEgress),
					valueRow(_('Default Group Device'), defaultState.device || '-'),
					valueRow(_('Last Apply'), state.timestamp || '-'),
					valueRow(_('Current Errors'), currentErrors(runtime, listStatus))
				])
			]),
			E('div', { class: 'cbi-section' }, [
				E('h3', _('Actions')),
				E('div', { class: 'cbi-section-node' }, [
					E('button', {
						class: 'cbi-button cbi-button-apply',
						click: ui.createHandlerFn(this, this.handleApply)
					}, _('Apply Rules')),
					' ',
					E('button', {
						class: 'cbi-button cbi-button-reset',
						click: ui.createHandlerFn(this, this.handleCleanup)
					}, _('Stop / Cleanup'))
				])
			])
		]);
	},

	handleApply: function() {
		var self = this;
		return runJob(callApply).then(function(result) {
			if (result.rc !== 0)
				throw new Error(result.error || (result.output || '').trim() || _('Unknown apply error'));
			ui.addNotification(null, E('p', _('Rules applied successfully.')), 'info');
			return replaceOverview(self);
		}).catch(function(error) {
			ui.addNotification(null, E('p', _('Failed to apply rules: %s').format(error.message || error)), 'error');
		});
	},

	handleCleanup: function() {
		var self = this;
		ui.showModal(_('Confirm'), [
			E('p', _('This stops Egress Manager and removes its routing and nftables rules until the next Apply Rules, configuration change, or reboot. Continue?')),
			E('div', { class: 'right' }, [
				E('button', {
					class: 'cbi-button cbi-button-remove',
					click: function() {
						ui.hideModal();
						return runJob(callCleanup).then(function(result) {
							if (result.rc !== 0)
								throw new Error(result.error || (result.output || '').trim() || _('Unknown cleanup error'));
							ui.addNotification(null, E('p', _('Rules removed.')), 'info');
							return replaceOverview(self);
						}).catch(function(error) {
							ui.addNotification(null, E('p', _('Failed to remove rules: %s').format(error.message || error)), 'error');
						});
					}
				}, _('Stop / Cleanup')),
				' ',
				E('button', { class: 'cbi-button cbi-button-reset', click: ui.hideModal }, _('Cancel'))
			])
		]);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
