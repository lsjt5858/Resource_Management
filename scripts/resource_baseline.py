#!/usr/bin/env python3
"""Local read-only smoke check for the inherited Mole CLI. No installation or GUI."""
import argparse
import json
import os
import re
import signal
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def invoke(args, env, limit=45):
    # Separate group so a timed-out read doesn't leave inherited scan workers.
    with subprocess.Popen([str(ROOT / 'mole'), *args], cwd=ROOT, env=env,
                          stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, start_new_session=True) as proc:
        try:
            out, err = proc.communicate(timeout=limit)
        except subprocess.TimeoutExpired:
            try:
                os.killpg(proc.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            proc.communicate()
            raise RuntimeError(f'{" ".join(args[:2])}: timeout ({limit}s)') from None
        if proc.returncode:
            raise RuntimeError(f'{" ".join(args[:2])}: exit {proc.returncode}; stderr_bytes={len(err)}')
        return out.decode('utf-8')


def require(test, label):
    if not test:
        raise RuntimeError(label)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--host-app-list', action='store_true', help='also run the real read-only application inventory')
    parser.add_argument('--app-timeout', type=int, default=120)
    args = parser.parse_args()
    checks = {}

    def record(name, fn):
        try:
            checks[name] = {'status': 'pass', 'detail': fn()}
        except (OSError, ValueError, RuntimeError, TypeError, KeyError, AttributeError) as exc:
            checks[name] = {'status': 'fail', 'detail': str(exc)}

    with tempfile.TemporaryDirectory(prefix='resource-baseline-') as temp:
        work = Path(temp).resolve()
        home = work / 'home'
        fixture = work / 'sample'
        tmp = work / 'tmp'
        for p in (home, fixture, tmp):
            p.mkdir()
        sample = fixture / 'baseline.txt'
        content = b'isolated fixture\n'
        sample.write_bytes(content)
        env = {'HOME': str(home), 'TMPDIR': str(tmp), 'PATH': os.environ.get('PATH', os.defpath),
               'TERM': 'dumb', 'LC_ALL': 'C', 'MOLE_TEST_NO_AUTH': '1', 'MO_NO_OPLOG': '1'}

        def version():
            match = re.search(r'Mole version ([^\s]+)', invoke(['--version'], env))
            require(match is not None, 'CLI version missing')
            help_text = invoke(['--help'], env)
            require(all(word in help_text for word in ('COMMANDS', 'mo analyze', 'mo status', 'mo uninstall')),
                    'root help missing expected commands')
            return match.group(1)

        def analyze():
            data = json.loads(invoke(['analyze', '--json', str(fixture)], env))
            require(data.get('scan_status') == 'complete', 'fixture scan not complete')
            require(data.get('total_files') == 1, 'fixture file count mismatch')
            row = next((e for e in data.get('entries', []) if e.get('name') == sample.name), None)
            require(row is not None and row.get('size', 0) >= len(content), 'fixture entry missing or undersized')
            require(sample.read_bytes() == content, 'fixture contents changed')
            return 'complete; 1 fixture file; contents unchanged'

        def status():
            data = json.loads(invoke(['status', '--json'], env))
            require(isinstance(data.get('cpu'), dict) and isinstance(data.get('memory'), dict), 'CPU/memory objects missing')
            require(isinstance(data.get('disks'), list), 'disk list missing')
            require(type(data.get('health_score')) in (int, float), 'health score missing')
            return 'CPU, memory, disks and health_score present; no host data retained'

        def app_list():
            data = json.loads(invoke(['uninstall', '--list'], env, args.app_timeout))
            required = {'name', 'bundle_id', 'path', 'source', 'size', 'uninstall_name'}
            require(isinstance(data, list), 'application list is not an array')
            require(bool(data) and all(isinstance(x, dict) and required <= x.keys() for x in data), 'non-empty application JSON with expected fields required')
            return f'{len(data)} rows with expected fields; no app names or paths retained'

        record('version_help', version)
        record('analyze_json', analyze)
        record('status_json', status)
        if args.host_app_list:
            record('uninstall_list_json', app_list)
        else:
            checks['uninstall_list_json'] = {'status': 'skip', 'detail': 'opt-in host inventory; use --host-app-list'}

    print(json.dumps(checks, indent=2, ensure_ascii=False))
    return int(any(x['status'] == 'fail' for x in checks.values()))


if __name__ == '__main__':
    raise SystemExit(main())
