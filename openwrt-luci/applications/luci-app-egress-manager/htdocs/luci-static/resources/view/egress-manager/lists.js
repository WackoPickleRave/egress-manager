// SPDX-License-Identifier: MIT

'use strict';
'require view';
'require form';
'require uci';
'require fs';
'require rpc';
'require ui';

var SOURCES_DIR = '/etc/egress-manager/sources/';

var callListStatus = rpc.declare({
	object: 'luci.egress-manager',
	method: 'list_status',
	expect: { '': { lists: {}, read_error: null } }
});

var callUpdateList = rpc.declare({
	object: 'luci.egress-manager',
	method: 'update_list',
	params: [ 'id' ],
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

function sourcePath(sectionId) {
	return SOURCES_DIR + sectionId + '.source';
}

function stagedChoices(type) {
	return uci.sections('egress-manager', type).map(function(section) {
		return {
			id: section['.name'],
			label: section.name || section['.name']
		};
	});
}

function allocateSectionId(prefix) {
	var used = {};
	uci.sections('egress-manager').forEach(function(section) {
		used[section['.name']] = true;
	});
	for (var id = 1; ; id++)
		if (!used[prefix + id]) return prefix + id;
}

function statusFor(statuses, sectionId) {
	return statuses[sectionId] || {};
}

function legacyJsonKeysToPath(keys) {
	var list = L.toArray(keys).filter(function(key) { return key !== ''; });
	if (!list.length)
		return '';
	return list.map(function(key) {
		return /^[A-Za-z0-9_]+$/.test(key) ? '.' + key : '[' + JSON.stringify(key) + ']';
	}).join('').replace(/^\./, '') + '[*]';
}

function formatErrors(statuses, sectionId) {
	var status = statusFor(statuses, sectionId);
	var errors = [];

	if (status.read_error)
		errors.push(status.read_error);
	if (status.source_error)
		errors.push(status.source_error);

	L.toArray(status.domain_errors).forEach(function(item) {
		if (item && item.domain)
			errors.push('%s: %s'.format(item.domain, item.error || _('DNS lookup failed')));
	});

	return errors.length ? errors.join('\n') : '-';
}

function hasLocalStagedChanges(sectionId) {
	var state = uci.state || {};
	var creates = state.creates && state.creates['egress-manager'];
	var changes = state.changes && state.changes['egress-manager'];
	var deletes = state.deletes && state.deletes['egress-manager'];
	return Boolean((creates && creates[sectionId]) ||
		(changes && changes[sectionId]) ||
		(deletes && deletes[sectionId]));
}

function hasPendingListChanges(sectionId) {
	if (hasLocalStagedChanges(sectionId))
		return Promise.resolve(true);
	return uci.changes().then(function(changes) {
		var list = changes && changes['egress-manager'];
		return Array.isArray(list) && list.some(function(entry) {
			return Array.isArray(entry) && entry[1] === sectionId;
		});
	}).catch(function() {
		return false;
	});
}

function rememberMap(view, map) {
	return map.render().then(function(node) {
		view.mapNode = node;
		return node;
	});
}

function updateRuntimeCells(view, statuses, sectionId) {
	if (!view.mapNode)
		return;

	var rows = view.mapNode.querySelectorAll('[data-sid]');
	for (var i = 0; i < rows.length; i++) {
		if (rows[i].getAttribute('data-sid') !== sectionId)
			continue;

		var lastUpdate = rows[i].querySelector('[data-name="_last_update"]');
		var errors = rows[i].querySelector('[data-name="_errors"]');
		if (lastUpdate)
			lastUpdate.textContent = statusFor(statuses, sectionId).last_success || '-';
		if (errors) {
			errors.textContent = formatErrors(statuses, sectionId);
			errors.style.whiteSpace = 'pre-line';
		}
		break;
	}
}

function refreshRuntimeStatus(view, statuses, sectionId) {
	return callListStatus().then(function(result) {
		var next = result && result.lists || statuses;
		updateRuntimeCells(view, next, sectionId);
		return next;
	}).catch(function(error) {
		ui.addNotification(null, E('p',
			_('The List operation completed, but its status could not be refreshed: %s').format(
				error.message || error)), 'warning');
		return statuses;
	});
}

return view.extend({
	load: function() {
		return Promise.all([
			uci.load('egress-manager'),
			callListStatus().catch(function() { return { lists: {} }; })
		]);
	},

	render: function(data) {
		var m, s, o;
		var view = this;
		var statuses = data[1] && data[1].lists || {};
		var groups = stagedChoices('group');
		if (data[1] && data[1].read_error)
			ui.addNotification(null, E('p', data[1].read_error), 'warning');

		m = new form.Map('egress-manager', _('Lists'),
			_('Route IPv4/CIDR or resolved domain addresses through an Egress Group. Changes remain visible while staged and are activated with Save & Apply.'));

		s = m.section(form.GridSection, 'list', _('Lists'));
		s.anonymous = true;
		s.addremove = true;
		s.nodescriptions = true;
		s.modaltitle = _('Edit List');
		s.addbtntitle = _('Add List');
		var inheritedAdd = s.handleAdd;
		s.handleAdd = function(ev) {
			var generatedSectionId = allocateSectionId('list_');
			return inheritedAdd.call(this, ev, generatedSectionId);
		};

		o = s.option(form.Value, 'name', _('Name'));
		o.rmempty = false;

		o = s.option(form.ListValue, 'source_type', _('Source'));
		o.value('inline', _('Inline Editor'));
		o.value('local', _('Local File'));
		o.value('remote', _('Remote URL'));
		o.default = 'inline';
		o.rmempty = false;

		o = s.option(form.ListValue, 'content_type', _('Content Type'));
		o.value('ip', _('IPv4 / CIDR'));
		o.value('domain', _('Domains'));
		o.default = 'ip';
		o.rmempty = false;

		o = s.option(form.ListValue, 'group', _('Egress Group'));
		o.rmempty = false;
		groups.forEach(function(group) {
			o.value(group.id, group.label);
		});

		o = s.option(form.Flag, 'enabled', _('Enabled'));
		o.default = '1';
		o.rmempty = false;

		o = s.option(form.Value, 'path', _('Local Path'));
		o.placeholder = '/etc/egress-manager/example.source';
		o.rmempty = false;
		o.modalonly = true;
		o.depends('source_type', 'local');
		o.validate = function(sectionId, value) {
			return value && value.charAt(0) === '/' ? true : _('Local Path must be absolute.');
		};

		o = s.option(form.Value, 'url', _('Remote URL'));
		o.datatype = 'url';
		o.placeholder = 'https://example.com/list.txt';
		o.rmempty = false;
		o.modalonly = true;
		o.depends('source_type', 'remote');
		o.validate = function(sectionId, value) {
			return /^https?:\/\//i.test(value || '') ? true : _('Remote URL must use HTTP or HTTPS.');
		};

		o = s.option(form.ListValue, 'download_egress', _('Download via Egress'),
			_('Egress used to download the Remote URL.'));
		o.value('', _('Default routing'));
		stagedChoices('egress').forEach(function(egress) {
			o.value(egress.id, egress.label);
		});
		o.rmempty = true;
		o.modalonly = true;
		o.depends('source_type', 'remote');

		o = s.option(form.Value, 'json_path', _('JSON Path'),
			_('Optional jsonfilter expression to extract entries from a JSON source (leading @ is added automatically). Use [*] for arrays, .key or ["key-name"] for object fields, and [@.field="value"] to filter array objects (operators: =, !=, <, <=, >, >=, &&, ||). Examples: ru.msk[*], response.servers[*].host, response.servers[@.type="SteamCache"].host.'));
		o.placeholder = 'response.servers[*].host';
		o.rmempty = true;
		o.modalonly = true;
		o.cfgvalue = function(sectionId) {
			var path = uci.get('egress-manager', sectionId, 'json_path');
			if (path)
				return path;
			return legacyJsonKeysToPath(uci.get('egress-manager', sectionId, 'json_key'));
		};
		o.write = function(sectionId, value) {
			uci.unset('egress-manager', sectionId, 'json_key');
			return form.Value.prototype.write.call(this, sectionId, value.trim());
		};
		o.remove = function(sectionId) {
			uci.unset('egress-manager', sectionId, 'json_key');
			return form.Value.prototype.remove.call(this, sectionId);
		};
		o.validate = function(sectionId, value) {
			if (!value)
				return true;
			var trimmed = value.trim();
			if (!trimmed || trimmed === '@')
				return _('JSON Path must be a single-line jsonfilter expression.');
			for (var i = 0; i < trimmed.length; i++) {
				var code = trimmed.charCodeAt(i);
				if (code < 32 || code === 127)
					return _('JSON Path must be a single-line jsonfilter expression.');
			}
			return true;
		};

		o = s.option(form.TextValue, '_inline_content', _('Content'));
		o.rows = 14;
		o.modalonly = true;
		o.depends('source_type', 'inline');
		o.load = function(sectionId) {
			return fs.read(sourcePath(sectionId)).catch(function() { return ''; });
		};
		o.write = function(sectionId, value) {
			// The file is outside UCI; a staged revision makes Save & Apply
			// reload the service, which re-materializes and applies it.
			uci.set('egress-manager', sectionId, 'source_revision', String(Date.now()));
			return fs.write(sourcePath(sectionId), value);
		};
		o.validate = function(sectionId, value) {
			return value && value.trim() ? true : _('The inline source must not be empty.');
		};

		o = s.option(form.Flag, 'fallback_default', _('Fallback to Default Group'),
			_('If every Egress in this Group is unavailable, route this List through the default Group. Disable this option to block the matching traffic instead.'));
		o.default = '1';
		o.rmempty = false;
		o.modalonly = true;

		o = s.option(form.DummyValue, '_last_update', _('Last Update'));
		o.cfgvalue = function(sectionId) {
			return statusFor(statuses, sectionId).last_success || '-';
		};

		o = s.option(form.DummyValue, '_errors', _('Errors'));
		o.cfgvalue = function(sectionId) {
			return formatErrors(statuses, sectionId);
		};

		o = s.option(form.Button, '_update', _('Refresh'));
		o.inputtitle = _('Update Now');
		o.inputstyle = 'apply';
		o.depends('source_type', 'remote');
		o.depends('content_type', 'domain');
		o.onclick = function(sectionId) {
			return hasPendingListChanges(sectionId).then(function(pending) {
				if (pending) {
					ui.addNotification(null, E('p',
						_('This List has uncommitted changes. Click Save & Apply before running Update Now.')), 'warning');
					return;
				}
				return runJob(function() {
					return callUpdateList(sectionId);
				}).then(function(status) {
					var output = status.output || '';
					var message = status.error || output.trim();

					return refreshRuntimeStatus(view, statuses, sectionId).then(function(next) {
						statuses = next;
						if (status.rc === 0) {
							ui.addNotification(null, E('p', output.indexOf('applied=1') >= 0 ?
								_('List updated and routing rules applied.') :
								_('List is already up to date.')), 'info');
						}
						else if (output.indexOf('source_updated=1') >= 0) {
							ui.addNotification(null, E('p',
								_('The List was updated, but routing apply failed: %s').format(
									message || _('Unknown apply error'))), 'warning');
						}
						else {
							throw new Error(message ||
								_('List update failed. Apply pending configuration first.'));
						}
					});
				});
			}).catch(function(error) {
				ui.addNotification(null, E('p', _('List update failed: %s').format(error.message || error)), 'error');
			});
		};

		return rememberMap(this, m);
	}
});
