// SPDX-License-Identifier: MIT

'use strict';
'require view';
'require form';
'require uci';
'require rpc';

var callGetInterfaces = rpc.declare({
	object: 'luci.egress-manager',
	method: 'get_interfaces',
	expect: { interfaces: [] }
});

function normalizeRpcList(result) {
	return L.toArray(result && result.interfaces ? result.interfaces : result);
}

function stagedChoices(type) {
	return uci.sections('egress-manager', type).map(function(section) {
		return {
			id: section['.name'],
			label: section.name || section['.name']
		};
	});
}

function parseUint(value) {
	if (typeof value !== 'string')
		return null;
	var trimmed = value.trim();
	var parsed;
	if (/^0x[0-9a-f]+$/i.test(trimmed))
		parsed = parseInt(trimmed.slice(2), 16);
	else if (/^[0-9]+$/.test(trimmed))
		parsed = parseInt(trimmed, 10);
	else
		return null;
	if (!isFinite(parsed) || parsed < 0 || parsed > 4294967295)
		return null;
	return parsed;
}

function isContiguousMask(mask) {
	if (mask == null || mask <= 0 || mask > 4294967295)
		return false;
	var step = (mask & -mask) >>> 0;
	var width = Math.floor(mask / step);
	return ((width & (width + 1)) >>> 0) === 0;
}

function currentOptionValue(option, sectionId, fallback) {
	var value = option ? option.formvalue(sectionId) : null;
	if (value == null)
		value = option ? uci.get('egress-manager', sectionId, option.option) : null;
	return value != null ? value : fallback;
}

return view.extend({
	load: function() {
		return Promise.all([
			callGetInterfaces().catch(function() { return { interfaces: [] }; }),
			uci.load('egress-manager')
		]);
	},

	render: function(data) {
		var m, s, o;
		var interfaces = normalizeRpcList(data && data[0]);
		var groups = stagedChoices('group');
		var configuredInterfaces = L.toArray(
			uci.get('egress-manager', 'global', 'ingress_interface'));
		var configuredReplyDevice = uci.get('egress-manager', 'global', 'wan_reply_device');

		configuredInterfaces.forEach(function(ifname) {
			if (ifname && interfaces.indexOf(ifname) < 0)
				interfaces.unshift(ifname);
		});
		if (configuredReplyDevice && interfaces.indexOf(configuredReplyDevice) < 0)
			interfaces.unshift(configuredReplyDevice);

		if (!interfaces.length)
			interfaces = ['br-lan'];

		m = new form.Map('egress-manager', _('Egress Manager Settings'),
			_('Configure ingress traffic handling, source refreshes, health timing, and routing identifiers.'));

		s = m.section(form.NamedSection, 'global', 'global', _('Global Settings'));

		o = s.option(form.Flag, 'enabled', _('Enable Egress Manager'));
		o.default = '1';
		o.rmempty = false;

		o = s.option(form.ListValue, 'default_group', _('Default Egress Group'),
			_('Traffic from an ingress interface that does not match any List uses this Group.'));
		o.rmempty = false;
		groups.forEach(function(group) {
			o.value(group.id, group.label);
		});
		o.validate = function(sectionId, value) {
			return uci.get('egress-manager', value, 'enabled') !== '0' ? true :
				_('The default Group must be enabled.');
		};

		var wanReplyDevice = s.option(form.ListValue, 'wan_reply_device', _('WAN Reply Output Device'),
			_('Source IPv4 and gateway are discovered from this device. Leave this and the table empty to disable.'));
		wanReplyDevice.rmempty = true;
		wanReplyDevice.value('', _('Disabled'));
		interfaces.forEach(function(ifname) {
			wanReplyDevice.value(ifname, ifname);
		});

		var wanReplyTable = s.option(form.Value, 'wan_reply_table', _('WAN Reply Routing Table'),
			_('Dedicated routing table number or name managed by Egress Manager for router replies.'));
		wanReplyTable.rmempty = true;

		function validateWanReplyPair(sectionId) {
			var devVal = wanReplyDevice.formvalue(sectionId) || '';
			var tblVal = wanReplyTable.formvalue(sectionId) || '';
			if ((devVal && !tblVal) || (!devVal && tblVal))
				return _('WAN Reply Output Device and WAN Reply Routing Table must be set together or both left empty.');
			return true;
		}
		wanReplyDevice.validate = validateWanReplyPair;
		wanReplyTable.validate = validateWanReplyPair;

		o = s.option(form.MultiValue, 'ingress_interface', _('Ingress Interfaces'),
			_('Traffic entering through these interfaces is processed by Egress Manager.'));
		o.create = false;
		o.widget = 'select';
		o.dropdown_size = 10;
		o.display_size = 3;
		o.rmempty = false;
		interfaces.forEach(function(ifname) {
			o.value(ifname, ifname);
		});

		o = s.option(form.Flag, 'auto_update', _('Automatic List Updates'),
			_('Download remote sources daily at the update hour and re-resolve domain Lists every hour.'));
		o.default = '1';
		o.rmempty = false;

		o = s.option(form.Value, 'update_hour', _('Update Hour'),
			_('Hour of day (0-23) used by the daily source refresh.'));
		o.datatype = 'range(0,23)';
		o.default = '4';
		o.rmempty = false;
		o.depends('auto_update', '1');

		o = s.option(form.Value, 'health_interval', _('Health Check Interval'),
			_('Seconds between health checks of every enabled Egress.'));
		o.datatype = 'min(1)';
		o.default = '60';
		o.rmempty = false;

		o = s.option(form.Value, 'connect_delay', _('Default Connect Delay'),
			_('Seconds to wait after activating an Egress before its first check.'));
		o.datatype = 'uinteger';
		o.default = '10';
		o.rmempty = false;

		o = s.option(form.Flag, 'tcp_mss_clamp', _('TCP MSS Clamping'),
			_('Clamp forwarded IPv4 TCP SYN MSS to the egress path MTU to avoid stalls on tunnels with smaller MTU.'));
		o.default = '1';
		o.rmempty = false;

		o = s.option(form.Flag, 'block_ingress_ipv6', _('Block Ingress IPv6'),
			_('Reject global IPv6 traffic (2000::/3) from ingress interfaces so clients do not bypass IPv4 policy routing. Requires an inet nftables table.'));
		o.default = '0';
		o.rmempty = false;
		var blockIngressIpv6 = o;

		o = s.option(form.Value, 'mark_base', _('Firewall Mark Base'),
			_('First firewall mark allocated to an Egress Group. Decimal and hexadecimal values are accepted.'));
		o.default = '0x10000000';
		o.rmempty = false;
		var markBase = o;

		o = s.option(form.Value, 'mark_mask', _('Firewall Mark Mask'),
			_('Contiguous 32-bit bitmask reserved for Egress Manager firewall marks. Must cover the Firewall Mark Base.'));
		o.default = '0x1fff0000';
		o.rmempty = false;
		var markMask = o;

		markBase.validate = function(sectionId, value) {
			var base = parseUint(value || '');
			if (base == null)
				return _('Enter a decimal integer or a hexadecimal value beginning with 0x.');
			if (base <= 0)
				return _('Firewall Mark Base must be greater than zero.');
			var mask = parseUint(currentOptionValue(markMask, sectionId, '0x1fff0000'));
			if (mask != null && isContiguousMask(mask)) {
				var keep = (~mask) >>> 0;
				if (((base & keep) >>> 0) !== 0)
					return _('Firewall Mark Base must fit inside the Firewall Mark Mask.');
			}
			return true;
		};

		markMask.validate = function(sectionId, value) {
			var mask = parseUint(value || '');
			if (mask == null)
				return _('Enter a decimal integer or a hexadecimal value beginning with 0x.');
			if (!isContiguousMask(mask))
				return _('Firewall Mark Mask must be a nonzero contiguous 32-bit bitmask.');
			var base = parseUint(currentOptionValue(markBase, sectionId, '0x10000000'));
			if (base != null && base > 0) {
				var keep = (~mask) >>> 0;
				if (((base & keep) >>> 0) !== 0)
					return _('Firewall Mark Mask must cover the Firewall Mark Base.');
			}
			return true;
		};

		o = s.option(form.Value, 'rt_table_base', _('Routing Table Base'));
		o.datatype = 'uinteger';
		o.default = '40000';
		o.rmempty = false;
		o.validate = function(sectionId, value) {
			if (!/^[0-9]+$/.test((value || '').trim()))
				return _('Routing Table Base must be a positive integer.');
			var num = parseInt(value, 10);
			if (num <= 0 || num === 253 || num === 254 || num === 255 || num > 2147483647)
				return _('Routing Table Base must be between 1 and 2147483647 and must not be 0, 253, 254, or 255.');
			return true;
		};

		o = s.option(form.Value, 'mark_rule_priority_base', _('Rule Priority Base'));
		o.datatype = 'uinteger';
		o.default = '20000';
		o.rmempty = false;
		o.validate = function(sectionId, value) {
			if (!/^[0-9]+$/.test((value || '').trim()))
				return _('Rule Priority Base must be a positive integer.');
			var num = parseInt(value, 10);
			var devVal = wanReplyDevice.formvalue(sectionId);
			var tblVal = wanReplyTable.formvalue(sectionId);
			if (devVal == null)
				devVal = uci.get('egress-manager', sectionId, 'wan_reply_device') || '';
			if (tblVal == null)
				tblVal = uci.get('egress-manager', sectionId, 'wan_reply_table') || '';
			var wanReplyEnabled = Boolean(String(devVal).trim() || String(tblVal).trim());
			if (wanReplyEnabled && num <= 1)
				return _('Rule Priority Base must be between 2 and 32765 when WAN Reply routing is enabled.');
			if (num <= 0 || num > 32765)
				return _('Rule Priority Base must be between 1 and 32765.');
			return true;
		};

		o = s.option(form.Value, 'nft_table', _('nftables Table'));
		o.default = 'inet egress_manager';
		o.rmempty = false;
		var nftTable = o;

		function validateNftTableFamily(sectionId, tableValue, blockIpv6Value) {
			var match = /^(inet|ip) ([A-Za-z0-9_.-]+)$/.exec((tableValue || '').trim());
			if (!match)
				return _('Enter a valid nftables table as "inet <name>" or "ip <name>".');
			if (blockIpv6Value === '1' && match[1] !== 'inet')
				return _('Blocking ingress IPv6 requires an inet nftables table family.');
			return true;
		}

		nftTable.validate = function(sectionId, value) {
			var blockVal = currentOptionValue(blockIngressIpv6, sectionId, '0');
			return validateNftTableFamily(sectionId, value, blockVal);
		};

		blockIngressIpv6.validate = function(sectionId, value) {
			if (value !== '1')
				return true;
			var tableVal = currentOptionValue(nftTable, sectionId, 'inet egress_manager');
			var match = /^(inet|ip) ([A-Za-z0-9_.-]+)$/.exec((tableVal || '').trim());
			if (match && match[1] !== 'inet')
				return _('Blocking ingress IPv6 requires an inet nftables table family.');
			return true;
		};

		return m.render();
	}
});
