#!/usr/bin/env python3
"""Exercise the real apply script against a stateful ip/nft boundary."""
import json
import os
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(os.environ.get('EGRESS_MANAGER_PROJECT_DIR', Path(__file__).resolve().parents[1])).resolve()
LIB = ROOT / 'openwrt-packages/net/egress-manager/files/usr/lib/egress-manager'
MOCK = r'''#!/usr/bin/env python3
import json, os, re, sys
from pathlib import Path
p = Path(os.environ['TEST_KERNEL'])
k = json.loads(p.read_text())
name = Path(sys.argv[0]).name
a = sys.argv[1:]
k['log'].append([name, a])
def done(out='', rc=0):
    p.write_text(json.dumps(k))
    if out: print(out)
    sys.exit(rc)
if name == 'logger' or name == 'flock': done()
if name == 'conntrack':
    mark = a[a.index('--mark')+1].split('/')[0]
    flows = k.setdefault('flows', [])
    if a[0] == '-L': done('flow mark=' + mark if mark in flows else '')
    if mark in flows: flows.remove(mark)
    done()
if name == 'ubus':
    iface = a[2] if len(a) > 2 else ''
    mapping = {'alt': 'wan1', 'work_vpn': 'wg_work', 'offline_vpn': 'wg_dead'}
    net = iface.split('.')[2] if iface.count('.') >= 2 else ''
    done(json.dumps({'l3_device': mapping.get(net, 'wan0')}))
if name == 'nft':
    if a[0] == 'list': done(k['nft'], 0 if k['nft'] else 1)
    if a[0] == 'delete':
        k['nft'] = ''
        done()
    batch = Path(a[-1]).read_text()
    if a[0] == '--check': done()
    if k.get('fail_nft'): done(rc=1)
    # The classifier may only publish marks with completely staged routes.
    for mark in re.findall(r'meta mark set \(meta mark & \d+\) \| (\d+)', batch):
        rules = [r for r in k['rules'] if r['mark'].split('/')[0] == mark]
        assert rules and k['routes'].get(rules[0]['table']), ('unstaged mark', mark)
    k['nft'] = batch
    done()
if name == 'ip':
    a = [x for x in a if x not in ('-4', '-o')]
    if a[:3] == ['route', 'show', 'default']:
        if 'dev' in a:
            dev = a[a.index('dev')+1]
            gw = k['gateways'].get(dev, '')
            done(('default via '+gw+' dev '+dev) if gw else '')
        done('\n'.join('default via '+gw+' dev '+dev for dev,gw in k['gateways'].items() if gw))
    if a[:3] == ['route', 'show', 'table']:
        done(k['main'] if a[3]=='main' else '\n'.join(k['routes'].get(a[3], [])))
    if a[:2] == ['link', 'show']:
        done('2: '+a[-1]+': <UP,POINTOPOINT,NOARP>' if a[-1]=='tun0' else '2: wan0: <UP,BROADCAST>')
    if a[:2] == ['addr', 'show']: done('2: wan0 inet 192.0.2.10/24 scope global wan0')
    if a[:2] == ['rule', 'show']:
        done('\n'.join(r['priority']+': from all fwmark '+r['mark']+' lookup '+r['table'] for r in k['rules']))
    if a[:2] == ['route', 'replace']:
        if k.get('fail_route'): done(rc=1)
        table = a[a.index('table')+1]
        route = ' '.join(a[2:a.index('table')])
        k['routes'].setdefault(table, []).append(route)
        done()
    if a[:2] == ['route', 'flush']:
        k['routes'].pop(a[-1], None)
        done()
    if a[:2] in (['rule','add'], ['rule','del']):
        r = {key: a[a.index(flag)+1] for key,flag in [('priority','priority'),('mark','fwmark'),('table','table')]}
        if a[1]=='add':
            assert r not in k['rules'], ('duplicate rule',r)
            k['rules'].append(r)
        elif r in k['rules']: k['rules'].remove(r)
        done()
done(rc=1)
'''

def run():
    with tempfile.TemporaryDirectory(prefix='egress-profiles-') as temp:
        t = Path(temp)
        for d in ('bin', 'config', 'run', 'state', 'materialized'):
            (t / d).mkdir()
        for name in ('ip', 'nft', 'flock', 'logger', 'ubus', 'conntrack'):
            f = t / 'bin' / name
            f.write_text(MOCK)
            f.chmod(0o755)
        config = """config global 'global'
    option enabled '1'
    option default_group 'default'
    option mark_base '0x10000000'
    option rt_table_base '40000'
    option mark_rule_priority_base '20000'
    list ingress_interface 'br-lan'
config egress 'wan'
    option network 'wan'
config egress 'alt'
    option network 'alt'
config egress 'work_vpn'
    option network 'work_vpn'
config egress 'offline_vpn'
    option network 'offline_vpn'
config group 'default'
    option routing_id '1'
config group_member 'member'
    option group 'default'
    option egress 'wan'
"""
        (t/'config/egress-manager').write_text(config)
        (t/'config/firewall').write_text("config zone\n    option name 'wan'\n    list network 'wan'\n")
        (t/'run/egresses.json').write_text(json.dumps({'egresses': {
            'wan': {'status': 'online', 'network': 'wan', 'device': 'wan0'},
            'alt': {'status': 'online', 'network': 'alt', 'device': 'wan1'},
            'work_vpn': {'status': 'online', 'network': 'work_vpn', 'device': 'wg_work'},
            'offline_vpn': {'status': 'offline', 'network': 'offline_vpn', 'device': 'wg_dead'},
        }}))
        def select(device):
            (t/'run/groups.json').write_text(json.dumps({'groups': {'default': {
                'status': 'online', 'network': 'wan', 'device': device}}}))
        select('wan0')
        kernel = t/'kernel.json'
        kernel.write_text(json.dumps({'nft':'', 'routes':{}, 'rules':[], 'log':[],
            'gateways': {'wan0':'192.0.2.1', 'wan1':'198.51.100.1'},
            'main': '192.168.1.0/24 dev br-lan scope link\n192.0.2.0/24 dev wan0 scope link\n198.51.100.0/24 dev wan1 scope link\n8.8.8.8 via 198.51.100.1 dev wan1\n10.8.0.0/24 dev wg_work scope link\n10.9.0.0/24 dev wg_dead scope link\n1.1.1.1 via 198.51.100.1 dev wg_dead\n10.99.0.0/24 dev br-lan linkdown\n10.98.0.0/24 via 192.168.1.2 dev br-lan dead\n0.0.0.0/2 dev tun0\n0.0.0.0/1 dev tun0\n128.0.0.0/1 dev tun0\ndefault via 192.0.2.1 dev wan0'}))
        env = dict(os.environ, PATH=f'{t}/bin:{ROOT}/tests/mocks:'+os.environ['PATH'],
            UCI_CONFIG_DIR=str(t/'config'), TEST_KERNEL=str(kernel),
            EGRESS_MANAGER_COMMON_SH=str(LIB/'common.sh'), EGRESS_MANAGER_MODEL_SH=str(LIB/'model.sh'),
            EGRESS_MANAGER_STATE_FILE=str(t/'state/state.json'),
            EGRESS_MANAGER_EGRESS_STATE_FILE=str(t/'run/egresses.json'),
            EGRESS_MANAGER_GROUP_STATE_FILE=str(t/'run/groups.json'),
            EGRESS_MANAGER_MATERIALIZED_DIR=str(t/'materialized'),
            EGRESS_MANAGER_APPLY_LOCK_FILE=str(t/'run/apply.lock'), EGRESS_MANAGER_DEBUG='1')
        def read(): return json.loads(kernel.read_text())
        def alter(**fields):
            k=read(); k.update(fields); kernel.write_text(json.dumps(k))
        def apply(ok=True):
            p=subprocess.run(['sh',str(LIB/'apply.sh')], env=env, text=True, capture_output=True)
            assert (p.returncode==0)==ok, p.stdout+p.stderr
        def state(): return json.loads((t/'state/state.json').read_text())
        apply()
        baseline=read(); s=state()
        first=s['groups'][0]; mask=s['mark_mask']
        assert '192.168.1.0/24 dev br-lan scope link' in baseline['routes'][str(first['table'])]
        assert '8.8.8.8 via 198.51.100.1 dev wan1' in baseline['routes'][str(first['table'])]
        assert '10.8.0.0/24 dev wg_work scope link' in baseline['routes'][str(first['table'])]
        assert all('198.51.100.0/24 dev wan1' not in r for r in baseline['routes'][str(first['table'])])
        assert all('10.9.0.0/24 dev wg_dead' not in r for r in baseline['routes'][str(first['table'])])
        assert all('1.1.1.1 via 198.51.100.1 dev wg_dead' not in r for r in baseline['routes'][str(first['table'])])
        assert all('10.99.0.0/24' not in r for routes in baseline['routes'].values() for r in routes)
        assert all('10.98.0.0/24' not in r for routes in baseline['routes'].values() for r in routes)
        assert all('0.0.0.0/2' not in r for routes in baseline['routes'].values() for r in routes)
        assert all('/1 dev tun0' not in r for routes in baseline['routes'].values() for r in routes)
        assert 'egm_classify fib daddr type local return' in baseline['nft']
        assert 'add chain inet egress_manager mangle_forward' in baseline['nft']
        assert f'mangle_forward meta nfproto ipv4 tcp flags syn / syn,rst ct mark & {mask} != 0 tcp option maxseg size set rt mtu' in baseline['nft']
        assert any('ct mark set (ct mark &' in line for line in baseline['nft'].splitlines())
        foreign=0xa0000042
        assert (((foreign & (0xffffffff ^ mask)) | first['mark']) & (0xffffffff ^ mask)) == foreign
        assert all('/'+str(mask) in r['mark'] for r in baseline['rules'])
        apply()
        assert read()['routes']==baseline['routes'] and read()['rules']==baseline['rules']
        # CRIT-05: wiped kernel profile table is repaired idempotently without allocating a new slot.
        wiped=read()
        wiped['routes'].pop(str(first['table']), None)
        kernel.write_text(json.dumps(wiped))
        apply()
        assert state()['groups'][0]['table'] == first['table'] and state()['groups'][0]['mark'] == first['mark']
        assert read()['routes'][str(first['table'])] == baseline['routes'][str(first['table'])]
        assert read()['rules'] == baseline['rules']
        alter(flows=[str(first['mark'])])
        select('wan1'); apply()
        second=state()['groups'][0]
        assert second['mark'] != first['mark'] and second['table'] != first['table']
        # A profile with live connections survives the switch...
        assert read()['routes'][str(first['table'])] == baseline['routes'][str(first['table'])]
        assert f'{first["mark"]} : goto egm_p{first["table"]}' in read()['nft']
        # ...but connections pinned to the abandoned Egress are dropped.
        assert str(first['mark']) not in read()['flows']
        stable=read(); stable_state=state()
        select('tun0'); alter(fail_nft=True); apply(False)
        assert read()['routes']==stable['routes'] and read()['rules']==stable['rules'] and state()==stable_state
        alter(fail_nft=False,fail_route=True); apply(False)
        assert read()['routes']==stable['routes'] and state()==stable_state
        alter(fail_route=False); apply()
        assert any('default dev tun0' in routes for routes in read()['routes'].values())
        # Unselected profiles without connections are reclaimed.
        assert str(first['table']) not in read()['routes']
        assert all(r['table'] != str(first['table']) for r in read()['rules'])
        # Reclaimed slots are reused, so route churn cannot exhaust the range.
        select('wan0'); apply()
        assert state()['groups'][0]['table'] == first['table']
        stable=read(); select('ethernet_without_gateway'); apply(False)
        assert read()['routes']==stable['routes'] and read()['rules']==stable['rules']
        assert not (t/'state/state.json.pending').exists()
        p=subprocess.run(['sh',str(LIB/'cleanup.sh')],env=env,capture_output=True,text=True)
        assert p.returncode==0, p.stderr
        assert not read()['routes'] and not read()['rules']
        print('PASS: specific routes, split-default exclusion, masked marks, stable profiles, failover pinning, flow flush, profile reclaim, slot reuse, staging rollback, gateway rejection, tunnel routing, cleanup')

if __name__ == '__main__': run()
