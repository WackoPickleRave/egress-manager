#!/usr/bin/env ucode
// SPDX-License-Identifier: MIT
'use strict';

import { readfile, popen, lsdir, realpath } from 'fs';
import { cursor } from 'uci';

const state_path = '/var/run/egress-manager/state.json';
const egress_state_path = '/var/run/egress-manager/egresses.json';
const group_state_path = '/var/run/egress-manager/groups.json';
const list_status_path = '/etc/egress-manager/list-status';
const sources_path = '/etc/egress-manager/sources';
const job_sh = '/usr/lib/egress-manager/job.sh';
const job_dir = '/var/run/egress-manager/job';

function valid_id(value) {
	return type(value) == 'string' && match(value, /^[A-Za-z0-9_-]+$/);
}

function read_json_result(path, fallback) {
	let raw = readfile(path);
	if (!raw)
		return { value: fallback, read_error: null };
	try {
		let value = json(raw);
		if (type(value) != 'object')
			return { value: fallback, read_error: 'JSON root is not an object' };
		return { value, read_error: null };
	}
	catch (e) {
		return { value: fallback, read_error: 'malformed JSON' };
	}
}

function shellquote(value) {
	return "'" + replace(value, "'", "'\\''") + "'";
}

function run_command(arguments) {
	let command = 'EGRESS_MANAGER_DEBUG=1 ' + join(' ', map(arguments, shellquote)) + ' 2>&1';
	let process = popen(command, 'r');
	if (!process)
		return { rc: 1, output: '', error: 'unable to start command' };
	let output = process.read('all') ?? '';
	let rc = process.close();
	return { rc: rc ?? 1, output };
}

// Long operations run detached; rpcd handles one request at a time.
function start_job(arguments) {
	let argv = [ job_sh, 'start' ];
	for (let argument in arguments)
		push(argv, argument);
	let result = run_command(argv);
	let job = trim(result.output);
	if (result.rc != 0 || !job)
		return { rc: 1, error: job || 'unable to start operation' };
	return { rc: 0, job };
}

function sorted_unique(values) {
	let seen = {};
	let result = [];
	for (let value in values) {
		if (type(value) == 'string' && value != '' && !seen[value]) {
			seen[value] = true;
			push(result, value);
		}
	}
	return sort(result);
}

function allowed_validate_path(path) {
	if (type(path) != 'string' || substr(path, 0, 1) != '/')
		return false;
	let canonical = realpath(path);
	if (!canonical)
		return false;
	let canonical_sources = realpath(sources_path);
	if (canonical_sources && index(canonical, canonical_sources + '/') == 0)
		return true;
	let allowed = false;
	let uci = cursor();
	uci.foreach('egress-manager', 'list', (section) => {
		if (type(section.path) == 'string' && realpath(section.path) == canonical) {
			allowed = true;
			return false;
		}
	});
	return allowed;
}

const methods = {
	status: {
		call: function() {
			let state = read_json_result(state_path, {}).value;
			state.enabled ??= false;
			return state;
		}
	},

	runtime: {
		call: function() {
			let egresses = read_json_result(egress_state_path, {});
			let groups = read_json_result(group_state_path, {});
			let state = read_json_result(state_path, {});
			return {
				egresses: egresses.value.egresses ?? {},
				groups: groups.value.groups ?? {},
				state: state.value,
				read_error: egresses.read_error ?? groups.read_error ?? state.read_error
			};
		}
	},

	list_status: {
		call: function() {
			let lists = {};
			let read_error = null;
			for (let filename in lsdir(list_status_path) ?? []) {
				if (!match(filename, /\.json$/))
					continue;
				let id = substr(filename, 0, length(filename) - 5);
				if (!valid_id(id))
					continue;
				let result = read_json_result(list_status_path + '/' + filename, {});
				lists[id] = result.value;
				if (result.read_error) {
					lists[id].read_error = result.read_error;
					read_error = 'one or more List status files are malformed';
				}
			}
			return { lists, read_error };
		}
	},

	logs: {
		call: function() {
			let process = popen('logread', 'r');
			if (!process)
				return { logs: '', error: 'unable to start logread' };
			let raw = process.read('all') ?? '';
			let rc = process.close();
			if (rc != 0)
				return { logs: '', error: 'logread failed' };
			let matching = filter(split(raw, '\n'), (line) =>
				index(line, 'egress-manager') >= 0 || index(line, 'Egress Manager') >= 0);
			return { logs: join(slice(matching, -100), '\n') };
		}
	},

	get_interfaces: {
		call: function() {
			return { interfaces: sorted_unique(filter(lsdir('/sys/class/net') ?? [],
				(ifname) => ifname != 'lo')) };
		}
	},

	get_network_interfaces: {
		call: function() {
			let interfaces = [];
			let uci = cursor();
			uci.foreach('network', 'interface', (section) => {
				let name = section['.name'];
				if (name != 'loopback' && valid_id(name))
					push(interfaces, name);
			});
			return { interfaces: sorted_unique(interfaces) };
		}
	},

	apply: { call: function() {
		return start_job([ 'apply' ]);
	} },
	cleanup: { call: function() {
		return start_job([ 'stop' ]);
	} },

	update_list: {
		args: { id: '' },
		call: function(request) {
			let id = request.args?.id;
			if (!valid_id(id))
				return { rc: 1, error: 'invalid id' };
			return start_job([ 'update_list', id ]);
		}
	},

	force_egress: {
		args: { group: '', egress: '' },
		call: function(request) {
			let group = request.args?.group;
			let egress = request.args?.egress;
			// An empty Egress releases the pin.
			if (!valid_id(group) || (egress !== '' && !valid_id(egress)))
				return { rc: 1, error: 'invalid id' };
			return start_job([ 'force', group, egress ]);
		}
	},

	job_status: {
		call: function() {
			let id = trim(readfile(job_dir + '/id') ?? '');
			if (!id)
				return { state: 'idle' };
			let rc = readfile(job_dir + '/rc');
			let output = readfile(job_dir + '/output') ?? '';
			if (rc == null) {
				if (run_command([ job_sh, 'running' ]).rc == 0)
					return { id, state: 'running', output };
				rc = readfile(job_dir + '/rc');
				output = readfile(job_dir + '/output') ?? '';
				if (rc == null)
					return { id, state: 'done', rc: 1, output,
						error: 'the operation was interrupted' };
			}
			return { id, state: 'done', rc: int(trim(rc)), output };
		}
	},

	validate: {
		args: { path: '', content_type: 'ip' },
		call: function(request) {
			let path = request.args?.path;
			let content_type = request.args?.content_type ?? 'ip';
			if (!allowed_validate_path(path) ||
			    (content_type != 'ip' && content_type != 'domain'))
				return { valid: false, count: 0, error: 'invalid request' };
			let result = run_command([ '/usr/lib/egress-manager/validate.sh', path, content_type ]);
			let count = int(trim(result.output ?? '0')) || 0;
			return { valid: result.rc == 0 && count > 0, count };
		}
	}
};

return { 'luci.egress-manager': methods };
