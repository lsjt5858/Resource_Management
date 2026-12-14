#!/usr/bin/env python3
"""Verify the production `mole status` router and binary without printing host details.
Usage: python3 scripts/verify-f099.py <fresh-output-directory> <built-status-go>
"""
import datetime
import json
import os
from pathlib import Path
import selectors
import shutil
import signal
import subprocess
import sys
import time


def main():
    root = Path(__file__).resolve().parents[1]
    out = Path(sys.argv[1]).resolve()
    binary = Path(sys.argv[2]).resolve(strict=True)
    out.mkdir(mode=0o700, exist_ok=False)
    for d in ('home', 'tmp', 'bin'):
        (out / d).mkdir(mode=0o700)
    shutil.copy2(root / 'mole', out / 'mole')
    (out / 'lib').symlink_to(root / 'lib', target_is_directory=True)
    (out / 'bin/status-go').symlink_to(binary)
    env = dict(PATH='/usr/bin:/bin:/usr/sbin:/sbin', HOME=str(out/'home'), TMPDIR=str(out/'tmp')+'/',
               MOLE_TEST_NO_AUTH='1', MO_NO_OPLOG='1', LC_ALL='C', TERM='dumb', GODEBUG='asyncpreemptoff=1')
    cmd = [str(out/'mole'), 'status']
    results = {}

    def validate(s):
        assert isinstance(s, dict) and s['collected_at'] and (s['cpu']['logical_cpu'] > 0 or s['memory']['total'] > 0)
        return datetime.datetime.fromisoformat(s['collected_at'].replace('Z', '+00:00'))

    for name, args in [('explicit', ['--json']), ('pipe-auto', [])]:
        p = subprocess.run(cmd+args, stdin=subprocess.DEVNULL, capture_output=True, timeout=45, env=env)
        assert p.returncode == 0 and p.stdout.lstrip().startswith(b'{'), name
        validate(json.loads(p.stdout))  # rejects a second document, trailers and ANSI
        results[name] = 'one object; exit 0'
    for interval in ['0s', '-1s', 'invalid']:
        p = subprocess.run(cmd+['--watch','--interval',interval], stdin=subprocess.DEVNULL, capture_output=True, timeout=4, env=env)
        assert p.returncode != 0 and not p.stdout and b'invalid --interval' in p.stderr
        results['reject:'+interval] = p.returncode
    p = subprocess.run(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, timeout=45, env=env)
    assert p.returncode == 0
    results['character-device-not-tty'] = 'exit 0'
    for interval in (0.25, 1.25):
        p = subprocess.Popen(cmd+['--watch','--interval',f'{interval}s'], stdin=subprocess.DEVNULL,
                             stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, start_new_session=True, env=env)
        try:
            times, buf = [], b''
            cutoff = time.monotonic()+65
            with selectors.DefaultSelector() as sel:
                sel.register(p.stdout, selectors.EVENT_READ)
                while len(times)<4:
                    assert sel.select(max(0,cutoff-time.monotonic())), 'watch timeout'
                    b = os.read(p.stdout.fileno(), 65536)
                    assert b, 'watch EOF before 4 records'
                    buf += b
                    assert len(buf)<8*1024*1024
                    while b'\n' in buf:
                        line, buf = buf.split(b'\n',1)
                        times.append(validate(json.loads(line)))
            gaps = [(b-a).total_seconds() for a,b in zip(times,times[1:])]
            assert all(x >= interval for x in gaps[1:]), (interval, gaps)
            p.stdout.close()  # consumer leaves; producer must stop without assistance
            rc=p.wait(timeout=15)
            assert rc in (0,-signal.SIGPIPE), rc
            results[f'watch:{interval}s'] = dict(records=len(times),intervals=gaps,closed_pipe_exit=rc)
        finally:
            if p.poll() is None:
                os.killpg(p.pid,signal.SIGTERM)
                p.wait(timeout=10)
    evidence=json.dumps(results,indent=2,ensure_ascii=False)
    (out/'result.json').write_text(evidence+'\n'); print(evidence)


if __name__ == '__main__':
    main()
