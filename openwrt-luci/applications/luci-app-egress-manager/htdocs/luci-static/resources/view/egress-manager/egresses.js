// SPDX-License-Identifier: MIT

'use strict';
'require view';
'require form';
'require uci';
'require rpc';
'require ui';

var DEFAULT_CHECK = 'ping -I {device} -c 1 -W 2 {gateway}';

var callNetworks = rpc.declare({
	object: 'luci.egress-manager',
	method: 'get_network_interfaces',
	expect: { '': { interfaces: [] } }
});

var callRuntime = rpc.declare({
	object: 'luci.egress-manager',
	method: 'runtime',
	expect: { '': { egresses: {}, groups: {}, state: {}, read_error: null } }
});

function allocateSectionId(prefix) {
	var used = {};
	uci.sections('egress-manager').forEach(function(section) {
		used[section['.name']] = true;
	});
	for (var id = 1; ; id++)
		if (!used[prefix + id]) return prefix + id;
}

return view.extend({
	load: function() {
		return Promise.all([
			uci.load('egress-manager'),
			callNetworks().catch(function() { return { interfaces: [] }; }),
			callRuntime().catch(function() { return { egresses: {} }; })
		]);
	},

	render: function(data) {
		var m, s, o;
		var runtime = data[2] && data[2].egresses || {};
		var networks = L.toArray(data[1] && data[1].interfaces);
		var configured = uci.sections('egress-manager', 'egress');

		configured.forEach(function(section) {
			var current = uci.get('egress-manager', section['.name'], 'network');
			if (current && networks.indexOf(current) < 0)
				networks.unshift(current);
		});

		m = new form.Map('egress-manager', _('Egresses'),
			_('Define reusable outbound networks. Health is shared everywhere an Egress is used.'));

		s = m.section(form.GridSection, 'egress', _('Egresses'));
		s.anonymous = true;
		s.addremove = true;
		s.nodescriptions = true;
		s.modaltitle = _('Edit Egress');
		var inheritedAdd = s.handleAdd;
		var inheritedRemove = s.handleRemove;
		s.handleAdd = function(ev) {
			var generatedSectionId = allocateSectionId('egress_');
			return inheritedAdd.call(this, ev, generatedSectionId);
		};
		s.handleRemove = function(sectionId, ev) {
			var usedInGroup = uci.sections('egress-manager', 'group_member').some(function(member) {
				return member.egress === sectionId;
			});
			if (usedInGroup) {
				ui.addNotification(null, E('p',
					_('Remove this Egress from every Group before deleting it.')), 'warning');
				return Promise.resolve();
			}
			var usedByList = uci.sections('egress-manager', 'list').some(function(list) {
				return list.download_egress === sectionId;
			});
			if (usedByList) {
				ui.addNotification(null, E('p',
					_('Remove this Egress from every List Download via Egress setting before deleting it.')), 'warning');
				return Promise.resolve();
			}
			return inheritedRemove.call(this, sectionId, ev);
		};

		var name = s.option(form.Value, 'name', _('Name'));
		name.rmempty = false;

		var network = s.option(form.ListValue, 'network', _('OpenWrt Network'));
		network.rmempty = false;
		networks.forEach(function(networkName) { network.value(networkName, networkName); });

		o = s.option(form.Flag, 'enabled', _('Enabled'));
		o.default = '1';
		o.rmempty = false;

		o = s.option(form.Flag, 'externally_managed', _('Interface Managed Externally'),
			_('Only check and route through this interface. Never bring it up or down.'));
		o.default = '1';
		o.rmempty = false;
		o.modalonly = true;

		o = s.option(form.Value, 'check_cmd', _('Check Command'),
			_('Shell command run as root; exit status 0 means online. It is stopped after 15 seconds. {device}, {network} and {gateway} are substituted; on tunnels without a gateway, {gateway} probes 8.8.8.8 through the device.'));
		o.default = DEFAULT_CHECK;
		o.placeholder = DEFAULT_CHECK;
		o.rmempty = false;
		o.modalonly = true;
		o.validate = function(sectionId, value) {
			return value && value.indexOf('{device}') >= 0 ? true :
				_('Check command must contain {device}.');
		};

		o = s.option(form.Value, 'connect_delay', _('Connect Delay'));
		o.datatype = 'uinteger';
		o.modalonly = true;

		o = s.option(form.DummyValue, 'status', _('Status'));
		o.cfgvalue = function(sectionId) {
			return runtime[sectionId] && runtime[sectionId].status || _('Unknown');
		};

		o = s.option(form.DummyValue, 'last_check', _('Last Check'));
		o.cfgvalue = function(sectionId) {
			return runtime[sectionId] && runtime[sectionId].last_check || '-';
		};

		o = s.option(form.DummyValue, 'error', _('Error'));
		o.cfgvalue = function(sectionId) {
			return runtime[sectionId] && runtime[sectionId].error || '-';
		};

		return m.render();
	}
});
