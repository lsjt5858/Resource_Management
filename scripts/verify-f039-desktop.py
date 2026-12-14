#!/usr/bin/env python3
"""Run the mounted Dashboard offscreen against current Go on retained APFS fixtures.

Usage: python3 -B scripts/verify-f039-desktop.py /existing/output/parent /verify-f039/run-dir
The APFS run must come from scripts/verify-f039.sh at the same HEAD. This does not
launch the application entry point or interact with a visible window.
"""
import json
import os
from pathlib import Path
import platform
import plistlib
import shlex
import shutil
import subprocess
import sys
import uuid


def main():
    if len(sys.argv) != 3 or sys.platform != 'darwin' or os.geteuid() == 0:
        raise SystemExit(__doc__)
    repo = Path(__file__).resolve().parents[1]
    parent, apfs = (Path(s).resolve(strict=True) for s in sys.argv[1:])
    evidence = json.loads((apfs / 'evidence/evidence.json').read_text())
    def git(*args):
        return subprocess.check_output(['git', '-C', repo, *args], text=True).strip()
    shared = (apfs / 'fixture/outside').resolve(strict=True)
    if (not parent.is_dir() or parent.is_relative_to(repo) or apfs.is_relative_to(repo)
            or git('branch', '--show-current') != 'lxx' or git('rev-parse', 'HEAD') != evidence.get('head')
            or evidence.get('fixture_fstype') != 'apfs' or shared != apfs / 'fixture/outside'
            or len(evidence.get('phases', [])) != 10
            or shared.stat().st_dev != parent.stat().st_dev):
        raise SystemExit('Expected lxx, same-HEAD APFS evidence and an existing APFS output directory outside the repo.')
    out = parent / ('desktop-' + uuid.uuid4().hex[:12]); out.mkdir(mode=0o700)
    print('Retained output:', out, flush=True)
    for name in ('bin', 'go-tmp', 'tmp', 'home', 'desktop', 'gate', 'fixtures'):
        (out / name).mkdir()
    for name in ('partial-positive', 'partial-zero', 'true-zero', 'unavailable', 'recovery'):
        fixture = out / 'fixtures' / name
        fixture.mkdir(mode=0o700)
        if name.startswith('partial-'):
            (fixture / 'locked').mkdir(mode=0)
        if name == 'partial-positive':
            (fixture / 'visible.bin').write_bytes(os.urandom(32768))
            (fixture / '.hidden.bin').write_bytes(os.urandom(16384))
        if name == 'recovery':
            (fixture / 'initial.bin').write_bytes(os.urandom(8192))
        if name == 'unavailable':
            fixture.chmod(0)

    def run(*args, **kwargs):
        subprocess.run(args, cwd=kwargs.pop('cwd', out), check=True, **kwargs)
    env = dict(os.environ, GOPROXY='off', GOTMPDIR=str(out / 'go-tmp'))
    run('go', 'build', '-work', '-mod=readonly', '-o', out / 'bin/real-analyze', './cmd/analyze', env=env, cwd=repo)
    # Satisfy normal CLI discovery locally; the only executed route is analyze.
    (out / 'desktop/Package.swift').touch(exist_ok=False)
    (out / 'mole').write_text('#!/bin/bash\nexit 96\n'); (out / 'mole').chmod(0o700)
    q = shlex.quote
    launcher = out / 'bin/analyze-go'
    launcher.write_text(f'''#!/bin/bash
set -euo pipefail
real={q(str(out / 'bin/real-analyze'))}
gate={q(str(out / 'gate'))}
if [[ "${{3:-}}" == {q(str(out / 'fixtures/recovery'))} ]]; then
    for phase in first cancel; do
        if [[ -f "$gate/hold-$phase" && ! -f "$gate/release-$phase" ]]; then
            # Run actual Go, then hold its actual stdout to make the transition observable.
            "$real" "$@" > "$gate/output-$phase.json"
            printf '%s\\n' "$$" > "$gate/ready-$phase"
            while [[ ! -f "$gate/release-$phase" ]]; do /bin/sleep 0.02; done
            exec /bin/cat "$gate/output-$phase.json"
        fi
    done
fi
exec "$real" "$@"
'''); launcher.chmod(0o700)

    dev = Path(os.environ.get('DEVELOPER_DIR', '/Applications/Xcode.app/Contents/Developer'))
    sdk = dev / 'Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk'
    tc = dev / 'Toolchains/XcodeDefault.xctoolchain/usr'
    fe = tc / 'bin/swift-frontend'
    target = platform.machine() + '-apple-macosx14.0'
    args = ['-target', target, '-swift-version', '6', '-package-name', 'ResourceManagement', '-sdk', sdk, '-parse-as-library', '-I', out,
            '-module-cache-path', out / 'ModuleCache', '-Xcc', '-fmodules-prune-interval=0', '-enable-testing']
    def compile_module(name, sources, extra=(), entry=()):
        print('Compile', name, flush=True)
        mod = [*args, '-module-name', name, *extra, *sources]
        run(fe, '-emit-module', *mod, '-o', out / (name + '.swiftmodule'))
        run(fe, '-c', *mod, *entry, '-o', out / (name + '.o'))
    source = repo / 'desktop/Sources'
    compile_module('ResourceCore', sorted((source / 'ResourceCore').glob('*.swift')))
    bundle = out / 'ResourceManagement_ResourceManagement.bundle'; bundle.mkdir()
    with (bundle / 'Info.plist').open('xb') as f:
        plistlib.dump({'CFBundleIdentifier': 'local.f039.bundle', 'CFBundlePackageType': 'BNDL'}, f)
    shutil.copyfile(source / 'ResourceManagement/Resources/ProjectLogo.png', bundle / 'ProjectLogo.png')
    accessor = out / 'resource_bundle_accessor.swift'
    accessor.write_text('import Foundation\nextension Bundle { static let module = Bundle(url: Bundle.main.bundleURL.appendingPathComponent("ResourceManagement_ResourceManagement.bundle"))! }\n')
    compile_module('ResourceManagement', [*sorted((source / 'ResourceManagement').glob('*.swift')), accessor],
                   ('-D', 'F039_DESKTOP_VERIFY'), ('-entry-point-function-name', 'mole_uninvoked_app_main'))
    run(fe, '-c', *args, '-module-name', 'F039DashboardVerify', repo / 'scripts/f039_dashboard_verify.swift', '-o', out / 'Harness.o')
    exe = out / 'verify-f039-desktop'
    run(tc / 'bin/clang', '-target', target, '-isysroot', sdk, out / 'ResourceCore.o', out / 'ResourceManagement.o', out / 'Harness.o',
        '-L' + str(tc / 'lib/swift/macosx'), '-L/usr/lib/swift', '-Wl,-rpath,/usr/lib/swift', '-o', exe)
    env = dict(os.environ, RESOURCE_MANAGEMENT_ROOT=str(out), HOME=str(out / 'home'), TMPDIR=str(out / 'tmp') + '/')
    with (out / 'execution.log').open('xb') as log:
        result = subprocess.run([exe, out, shared], cwd=out, env=env, stdout=log, stderr=subprocess.STDOUT, timeout=150)
    print((out / 'execution.log').read_text(), end='')
    result.check_returncode()
    for phase, expected in [('first', 8192), ('cancel', 16384)]:
        payload = json.loads((out / 'gate' / f'output-{phase}.json').read_text())
        assert payload['scan_status'] == 'complete' and payload['total_size'] == expected
    assert len(list(out.glob('[0-9][0-9]-*.png'))) == 11


if __name__ == '__main__':
    main()
