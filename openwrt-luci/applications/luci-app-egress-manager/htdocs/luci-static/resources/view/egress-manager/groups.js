// SPDX-License-Identifier: MIT

'use strict';
'require view';
'require form';
'require uci';
'require rpc';
'require ui';

var callRuntime = rpc.declare({
	object: 'luci.egress-manager',
	method: 'runtime',
	expect: { '': { egresses: {}, groups: {}, state: {}, read_error: null } }
});

var callForceEgress = rpc.declare({
	object: 'luci.egress-manager',
	method: 'force_egress',
	params: [ 'group', 'egress' ]
});

var callJobStatus = rpc.declare({
	object: 'luci.egress-manager',
	method: 'job_status'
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

function allocateRoutingId() {
	var used = {};
	uci.sections('egress-manager', 'group').forEach(function(group) {
		used[+group.routing_id || 0] = true;
	});
	for (var id = 1; ; id++)
		if (!used[id]) return id;
}

function allocateSectionId(prefix) {
	var used = {};
	uci.sections('egress-manager').forEach(function(section) {
		used[section['.name']] = true;
	});
	for (var id = 1; ; id++)
		if (!used[prefix + id]) return prefix + id;
}

function stagedChoices(type) {
	return uci.sections('egress-manager', type).map(function(section) {
		return {
			id: section['.name'],
			label: section.name || section['.name']
		};
	});
}

function resetChoices(option, type) {
	option.keylist = [];
	option.vallist = [];
	stagedChoices(type).forEach(function(choice) {
		option.value(choice.id, choice.label);
	});
}

function choiceLabel(type, id) {
	var choices = stagedChoices(type);
	for (var i = 0; i < choices.length; i++)
		if (choices[i].id === id)
			return choices[i].label;
	return id || '-';
}

function stagedOptionValue(map, optionName, sectionId) {
	var lookup = map.lookupOption(optionName, sectionId);
	var value = lookup ? lookup[0].formvalue(lookup[1]) : null;
	return value != null ? value : uci.get('egress-manager', sectionId, optionName);
}

function validateMembership(sectionId, groupId, egressId) {
	if (!groupId || !egressId)
		return true;

	var duplicate = uci.sections('egress-manager', 'group_member').some(function(member) {
		return member['.name'] !== sectionId && member.group === groupId &&
			member.egress === egressId;
	});
	return duplicate ? _('This Egress is already present in the selected Group.') : true;
}

return view.extend({
	load: function() {
		return Promise.all([
			uci.load('egress-manager'),
			callRuntime().catch(function() { return { groups: {} }; })
		]);
	},

	render: function(data) {
		var m, groups, members, o;
		var runtime = data[1] && data[1].groups || {};
		var egressRuntime = data[1] && data[1].egresses || {};

		m = new form.Map('egress-manager', _('Egress Groups'),
			_('Order reusable Egresses independently inside each traffic Group.'));

		groups = m.section(form.GridSection, 'group', _('Groups'));
		groups.anonymous = true;
		groups.addremove = true;
		groups.nodescriptions = true;
		var inheritedAdd = groups.handleAdd;
		var inheritedRemove = groups.handleRemove;
		var inheritedRenderModal = groups.renderMoreOptionsModal;
		var pendingRoutingId = null;
		groups.renderMoreOptionsModal = function(sectionId, ev) {
			if (sectionId && uci.get('egress-manager', sectionId) === 'group') {
				if (uci.get('egress-manager', sectionId, 'enabled') == null)
					uci.set('egress-manager', sectionId, 'enabled', '1');
				if (!uci.get('egress-manager', sectionId, 'routing_id'))
					uci.set('egress-manager', sectionId, 'routing_id',
						String(pendingRoutingId || allocateRoutingId()));
			}
			pendingRoutingId = null;
			return inheritedRenderModal.call(this, sectionId, ev);
		};
		groups.handleAdd = function(ev) {
			var routingId = allocateRoutingId();
			var requestedSectionId = allocateSectionId('group_');
			pendingRoutingId = routingId;
			var result = inheritedAdd.call(this, ev, requestedSectionId);
			var generatedSectionId = this.map.addedSection;
			if (generatedSectionId) {
				if (uci.get('egress-manager', generatedSectionId, 'enabled') == null)
					uci.set('egress-manager', generatedSectionId, 'enabled', '1');
				if (!uci.get('egress-manager', generatedSectionId, 'routing_id'))
					uci.set('egress-manager', generatedSectionId, 'routing_id', String(routingId));
			}
			pendingRoutingId = null;
			return result;
		};
		groups.handleRemove = function(sectionId, ev) {
			var defaultGroup = uci.get('egress-manager', 'global', 'default_group');
			var referenced = uci.sections('egress-manager', 'list').some(function(list) {
				return list.group === sectionId;
			});
			var hasMembers = uci.sections('egress-manager', 'group_member').some(function(member) {
				return member.group === sectionId;
			});

			if (sectionId === defaultGroup) {
				ui.addNotification(null, E('p',
					_('Choose another default Group in Settings before deleting this Group.')), 'warning');
				return Promise.resolve();
			}
			if (referenced || hasMembers) {
				ui.addNotification(null, E('p',
					_('Remove this Group from all Lists and delete its memberships first.')), 'warning');
				return Promise.resolve();
			}
			return inheritedRemove.call(this, sectionId, ev);
		};

		o = groups.option(form.Value, 'name', _('Name'));
		o.rmempty = false;
		o = groups.option(form.Flag, 'enabled', _('Enabled'));
		o.default = '1';
		o.validate = function(sectionId, value) {
			var defaultGroup = uci.get('egress-manager', 'global', 'default_group');
			if (value === '1')
				return true;
			if (sectionId === defaultGroup)
				return _('Choose another default Group in Settings before disabling this Group.');
			// The backend rejects the whole configuration in this case.
			var usedByEnabledList = uci.sections('egress-manager', 'list').some(function(list) {
				return list.group === sectionId && list.enabled !== '0';
			});
			return usedByEnabledList ?
				_('Disable or move every List using this Group before disabling it.') : true;
		};
		o = groups.option(form.Value, 'routing_id', _('Routing ID'));
		o.datatype = 'uinteger';
		o.readonly = true;
		o.rmempty = false;
		o.cfgvalue = function(sectionId) {
			var value = uci.get('egress-manager', sectionId, 'routing_id');
			if (!value && sectionId) {
				value = String(allocateRoutingId());
				uci.set('egress-manager', sectionId, 'routing_id', value);
			}
			return value;
		};
		o = groups.option(form.DummyValue, 'status', _('Status'));
		o.cfgvalue = function(sectionId) {
			return runtime[sectionId] && runtime[sectionId].status || _('Unknown');
		};
		o = groups.option(form.DummyValue, 'active_egress', _('Active Egress'));
		o.cfgvalue = function(sectionId) {
			return runtime[sectionId] ?
				choiceLabel('egress', runtime[sectionId].egress) : '-';
		};
		o = groups.option(form.DummyValue, 'error', _('Error'));
		o.cfgvalue = function(sectionId) {
			return runtime[sectionId] && runtime[sectionId].error || '-';
		};

		members = m.section(form.GridSection, 'group_member', _('Group Members'));
		members.anonymous = true;
		members.addremove = true;
		members.nodescriptions = true;
		var inheritedMemberAdd = members.handleAdd;
		members.handleAdd = function(ev) {
			var generatedSectionId = allocateSectionId('member_');
			return inheritedMemberAdd.call(this, ev, generatedSectionId);
		};

		var groupOption = members.option(form.ListValue, 'group', _('Group'));
		groupOption.rmempty = false;
		groupOption.load = function(sectionId) {
			resetChoices(this, 'group');
			return uci.get('egress-manager', sectionId, 'group');
		};
		groupOption.textvalue = function(sectionId) {
			return choiceLabel('group', uci.get('egress-manager', sectionId, 'group'));
		};
		groupOption.validate = function(sectionId, value) {
			return validateMembership(sectionId, value,
				stagedOptionValue(this.map, 'egress', sectionId));
		};

		var egressOption = members.option(form.ListValue, 'egress', _('Egress'));
		egressOption.rmempty = false;
		egressOption.load = function(sectionId) {
			resetChoices(this, 'egress');
			return uci.get('egress-manager', sectionId, 'egress');
		};
		egressOption.textvalue = function(sectionId) {
			return choiceLabel('egress', uci.get('egress-manager', sectionId, 'egress'));
		};
		egressOption.validate = function(sectionId, value) {
			return validateMembership(sectionId,
				stagedOptionValue(this.map, 'group', sectionId), value);
		};

		o = members.option(form.Value, 'priority', _('Priority'));
		o.datatype = 'uinteger';
		o.default = '100';
		o.rmempty = false;

		o = members.option(form.DummyValue, 'status', _('Status'));
		o.cfgvalue = function(sectionId) {
			var groupId = uci.get('egress-manager', sectionId, 'group');
			var egressId = uci.get('egress-manager', sectionId, 'egress');
			return runtime[groupId] && runtime[groupId].egress === egressId ?
				_('Active') : '-';
		};

		var forceActivate = function(groupId, egressId) {
			return runJob(function() {
				return callForceEgress(groupId, egressId);
			}).then(function(status) {
				if (status.rc !== 0)
					throw new Error(status.error || (status.output || '').trim() || _('Unknown error'));
				window.location.reload();
			}).catch(function(error) {
				ui.addNotification(null, E('p', _('Force Activate failed: %s').format(error.message || error)), 'error');
			});
		};

		// Force Activate sits with Edit/Delete in the row actions instead of its own column.
		members.renderRowActions = function(sectionId) {
			var tdEl = form.GridSection.prototype.renderRowActions.apply(this, arguments);
			var groupId = uci.get('egress-manager', sectionId, 'group');
			var egressId = uci.get('egress-manager', sectionId, 'egress');
			var online = egressRuntime[egressId] && egressRuntime[egressId].status === 'online';
			var active = runtime[groupId] && runtime[groupId].egress === egressId;
			var forced = runtime[groupId] && runtime[groupId].forced === egressId;

			// Show Release Force only when pinned; online inactive members can be forced.
			var label = forced ? _('Release Force') : _('Force Activate');
			var enabled = forced || (!active && online);
			tdEl.lastChild.insertBefore(E('button', {
				'class': 'cbi-button cbi-button-apply',
				'title': forced ? _('Return this Group to its priority order') : label,
				'disabled': enabled ? null : '',
				'click': ui.createHandlerFn(this, forceActivate, groupId, forced ? '' : egressId)
			}, label), tdEl.lastChild.firstChild);

			return tdEl;
		};

		return m.render();
	}
});
