#!/usr/bin/env python3
"""Offline, isolated acceptance batch for F114 (`mo completion` shell completion).

Contract (docs/Mole 功能全览.html, row F114 / R429):
  - `mo completion` manages shell completion; auto-install runs in dry-run only.
  - `mo completion bash|zsh|fish` emits a completion script per shell.
  - Output covers command names, a partial set of options, and directories.

Usage:
    python3 -B scripts/verify-batch-completion.py [output-dir] [repo-root]

Guarantees (mirror scripts/verify-batch-menu-history.py):
- Every scenario gets a fresh throwaway HOME under the retained run directory;
  the real daily shell config is never read, written, or sourced.
- PATH is prefixed with a stub dir that fails fast on network tools; no
  install, foreground launch, cleanup, privilege escalation, commit, remote
  change, or hook is performed. The auto-install path is exercised through
  the existing --dry-run mode only; no completion file is ever written.
- bash and zsh binaries are present, so their generated scripts are loaded
  and exercised for real. fish is absent on this machine: its generated
  script is checked statically only, and the runtime item is recorded as a
  retained GAP rather than promoted to PASS.

Each item writes captured stdout/stderr/rc/note under evidence/; the summary
lists PASS / FAIL / GAP. Exit 1 only on a FAIL (GAP does not fail the run).
"""

import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import uuid

SCRIPT_DIR = Path(__file__).resolve().parent
DEFAULT_REPO = SCRIPT_DIR.parent

RESULTS = []
EVIDENCE = None


def record(item, label, status, note, stdout=b"", stderr=b"", rc=None):
    """status in PASS / FAIL / GAP."""
    RESULTS.append((item, label, status, note))
    if EVIDENCE is not None:
        d = EVIDENCE / "evidence"
        d.mkdir(parents=True, exist_ok=True)
        (d / f"{item}.out").write_bytes(stdout or b"")
        (d / f"{item}.err").write_bytes(stderr or b"")
        (d / f"{item}.rc").write_text("" if rc is None else str(rc) + "\n")
        (d / f"{item}.note").write_text(note + "\n")
    print(f"[{status}] {item} {label} -- {note}", flush=True)


def make_env(home, tmpdir):
    stub = EVIDENCE / "stub-bin"
    stub.mkdir(parents=True, exist_ok=True)
    for tool in ("curl", "wget"):
        p = stub / tool
        p.write_text("#!/bin/sh\nexit 7\n")
        p.chmod(0o700)
    return {
        "PATH": f"{stub}:/usr/bin:/bin:/usr/sbin:/sbin",
        "HOME": str(home),
        "TMPDIR": str(tmpdir) + "/",
        "LC_ALL": "C",
        "TERM": "xterm-256color",
        "USER": os.environ.get("USER", ""),
        "LOGNAME": os.environ.get("LOGNAME", ""),
    }


def run(cmd, env=None, cwd=None, timeout=30, stdin_devnull=True, shell=False):
    stdin = subprocess.DEVNULL if stdin_devnull else subprocess.PIPE
    p = subprocess.run(
        cmd, stdin=stdin, capture_output=True, timeout=timeout,
        env=env, cwd=cwd, shell=shell,
    )
    return p.returncode, p.stdout, p.stderr


def canonical_commands(repo):
    """Parse `name:description` entries straight from the production command list."""
    text = (repo / "lib/core/commands.sh").read_text()
    names = re.findall(r'^\s*"([a-z]+):[^"]*"', text, re.M)
    return names


# ---------------------------------------------------------------------------
# Generator: bash / zsh / fish script emission
# ---------------------------------------------------------------------------

def check_generators(repo, base_env, commands):
    out_dir = EVIDENCE / "generated"
    out_dir.mkdir(parents=True, exist_ok=True)
    generated = {}

    for shell in ("bash", "zsh", "fish"):
        rc, out, err = run([str(repo / "mole"), "completion", shell], env=base_env)
        (out_dir / f"completion.{shell}").write_bytes(out)
        generated[shell] = out.decode(errors="replace")
        record(f"G-{shell}-emit", f"`mole completion {shell}` emits script",
               "PASS" if rc == 0 and out.strip() else "FAIL",
               f"rc={rc}; bytes={len(out)}", out, err, rc)

        # Both entrypoints must produce the same generator stream.
        rc2, out2, err2 = run([str(repo / "mo"), "completion", shell], env=base_env)
        same = out2 == out
        record(f"G-{shell}-alias", f"`mo completion {shell}` matches mole output",
               "PASS" if rc2 == 0 and same else "FAIL",
               f"rc={rc2}; identical={same}", out2, err2, rc2)

    bash_txt = generated["bash"]
    zsh_txt = generated["zsh"]
    fish_txt = generated["fish"]

    # Command-name coverage: every canonical subcommand appears in each shell.
    for shell, txt in (("bash", bash_txt), ("zsh", zsh_txt), ("fish", fish_txt)):
        missing = [c for c in commands if c not in txt]
        record(f"G-{shell}-commands", f"{shell}: all {len(commands)} command names present",
               "PASS" if not missing else "FAIL",
               f"missing={missing or 'none'}")

    # --- bash static + runtime ---
    rc, out, err = run(["/bin/bash", "-n", str(out_dir / "completion.bash")])
    record("G-bash-syntax", "bash generated script parses (bash -n)",
           "PASS" if rc == 0 else "FAIL", f"rc={rc}", out, err, rc)

    rc, out, err = run(
        ["/bin/bash", "-c",
         f'eval "$("{repo}/bin/completion.sh" bash)"; complete -p mole; complete -p mo'],
        env=base_env,
    )
    registered = b"_mole_completions" in out
    record("G-bash-register", "bash registers _mole_completions for mole and mo",
           "PASS" if rc == 0 and registered else "FAIL",
           f"rc={rc}; complete -p output present={registered}", out, err, rc)

    # Runtime function probes against a fixture cwd with a known dir and file.
    fixture = Path(tempfile.mkdtemp(dir=EVIDENCE, prefix="probe-cwd-"))
    (fixture / "vol-data").mkdir()
    (fixture / "note.txt").touch()
    probe = fixture / "probe.sh"
    probe.write_text(
        '#!/bin/bash\n'
        'source "$1"\n'
        'probe() {\n'
        '  COMP_WORDS=("$@"); COMP_CWORD=$((${#COMP_WORDS[@]}-1)); COMPREPLY=()\n'
        '  _mole_completions; printf "%s\\n" "${COMPREPLY[@]}"\n'
        '}\n'
        'echo "## subcommand-prefix"; probe mo sta\n'
        'echo "## clean-dryrun"; probe mo clean --dr\n'
        'echo "## clean-external-dir"; probe mo clean --external vol\n'
        'echo "## analyze-json"; probe mo analyze --j\n'
        'echo "## analyze-file"; probe mo analyze no\n'
        'echo "## history-limit"; probe mo history --li\n'
        'echo "## purge-yes"; probe mo purge --ye\n'
        'echo "## completion-shell"; probe mo completion fi\n'
        'echo "## all-commands"; probe mo ""\n'
    )
    rc, out, err = run(["/bin/bash", str(probe), str(out_dir / "completion.bash")],
                        env=base_env, cwd=fixture)
    text = out.decode(errors="replace")
    expectations = {
        "subcommand-prefix": ["status"],
        "clean-dryrun": ["--dry-run"],
        "clean-external-dir": ["vol-data"],
        "analyze-json": ["--json"],
        "analyze-file": ["note.txt"],
        "history-limit": ["--limit"],
        "purge-yes": ["--yes"],
        "completion-shell": ["fish"],
    }
    sections = {}
    current = None
    for line in text.splitlines():
        if line.startswith("## "):
            current = line[3:].strip()
            sections[current] = []
        elif current is not None and line:
            sections[current].append(line)
    ok = rc == 0
    detail = []
    for key, want in expectations.items():
        got = sections.get(key, [])
        match = got == want
        detail.append(f"{key}={got}")
        ok = ok and match
    all_cmds = sections.get("all-commands", [])
    ok = ok and all_cmds == commands
    record("G-bash-runtime", "bash function completes commands/options/dirs at runtime",
           "PASS" if ok else "FAIL", "; ".join(detail), out, err, rc)

    # --- zsh static + registration ---
    rc, out, err = run(["/bin/zsh", "-n", str(out_dir / "completion.zsh")])
    record("G-zsh-syntax", "zsh generated script parses (zsh -n)",
           "PASS" if rc == 0 else "FAIL", f"rc={rc}", out, err, rc)

    zsh_check = (
        'autoload -Uz compinit && compinit -C -d /dev/null 2>/dev/null\n'
        f'source "{out_dir / "completion.zsh"}"\n'
        'print -r -- "whence=$(whence -w _mole)"\n'
        'print -r -- "comps_mole=${_comps[mole]:-<unset>}"\n'
        'print -r -- "comps_mo=${_comps[mo]:-<unset>}"\n'
    )
    rc, out, err = run(["/bin/zsh", "-f", "-c", zsh_check], env=base_env)
    reg = b"_mole: function" in out and b"comps_mole=_mole" in out and b"comps_mo=_mole" in out
    record("G-zsh-register", "zsh compdef registers _mole for mole and mo",
           "PASS" if rc == 0 and reg else "FAIL",
           f"rc={rc}", out, err, rc)

    zsh_markers = {
        "subcommand descriptions": any(f"'{c}:" in zsh_txt for c in commands),
        "clean _files dirs": "_files" in zsh_txt,
        "completion shell choice": "(bash zsh fish)" in zsh_txt,
    }
    record("G-zsh-markers", "zsh: descriptions, directory completion, shell choice",
           "PASS" if all(zsh_markers.values()) else "FAIL", str(zsh_markers))

    # --- fish static (runtime retained: fish binary absent) ---
    fish_markers = {
        "mole block": "# Completions for mole" in fish_txt,
        "mo alias block": "# Completions for mo (alias)" in fish_txt,
        "directories": "__fish_complete_directories" in fish_txt,
        "shell choices": all(f"-a {s} " in fish_txt for s in ("bash", "zsh", "fish")),
        "no-subcommand predicate": "__fish_mole_no_subcommand" in fish_txt,
    }
    record("G-fish-static", "fish: both aliases, dirs, shell choices, predicate",
           "PASS" if all(fish_markers.values()) else "FAIL", str(fish_markers))

    fish_path = subprocess.run(["/bin/sh", "-c", "command -v fish"],
                               capture_output=True).stdout.strip()
    if fish_path:
        rc, out, err = run(["fish", "-n", str(out_dir / "completion.fish")], env=base_env)
        record("G-fish-runtime", "fish script loads under fish",
               "PASS" if rc == 0 else "FAIL", f"fish={fish_path.decode()}", out, err, rc)
    else:
        record("G-fish-runtime", "fish runtime load",
               "GAP", "fish binary not installed; generated script verified statically only")


# ---------------------------------------------------------------------------
# Install management: dry-run only, isolated HOME, no config written
# ---------------------------------------------------------------------------

def check_install_dryrun(repo, base_env, commands):
    def fresh_home(prefix):
        h = Path(tempfile.mkdtemp(dir=EVIDENCE, prefix=f"home-{prefix}-"))
        env = dict(base_env, HOME=str(h))
        return h, env

    # I1 bash dry-run previews, writes nothing.
    h, env = fresh_home("bash")
    env["SHELL"] = "/bin/bash"
    rc, out, err = run([str(repo / "mole"), "completion", "--dry-run"], env=env)
    written = list(h.glob(".bash*")) + list(h.glob(".profile*"))
    ok = rc == 0 and b"DRY RUN MODE" in out and b".bashrc" in out and not written
    record("I-bash-dryrun", "bash dry-run previews .bashrc; no file written",
           "PASS" if ok else "FAIL", f"rc={rc}; written={[p.name for p in written]}",
           out, err, rc)

    # I2 zsh dry-run previews, writes nothing.
    h, env = fresh_home("zsh")
    env["SHELL"] = "/bin/zsh"
    rc, out, err = run([str(repo / "mole"), "completion", "--dry-run"], env=env)
    written = list(h.glob(".zshrc"))
    ok = rc == 0 and b".zshrc" in out and not written
    record("I-zsh-dryrun", "zsh dry-run previews .zshrc; no file written",
           "PASS" if ok else "FAIL", f"rc={rc}; written={[p.name for p in written]}",
           out, err, rc)

    # I3 fish dry-run previews completion dirs, writes nothing.
    h, env = fresh_home("fish")
    env["SHELL"] = "/bin/fish"
    rc, out, err = run([str(repo / "mole"), "completion", "--dry-run"], env=env)
    written = list((h / ".config").rglob("*")) if (h / ".config").exists() else []
    ok = rc == 0 and b"mole.fish" in out and b"mo.fish" in out and not written
    record("I-fish-dryrun", "fish dry-run previews completions; no file written",
           "PASS" if ok else "FAIL", f"rc={rc}; written={[str(p.relative_to(h)) for p in written]}",
           out, err, rc)

    # I4 mole/mo absent from PATH: reported, exit 1, no config touched.
    h, env = fresh_home("nopath")
    env["SHELL"] = "/bin/zsh"
    env["PATH"] = "/usr/bin:/bin"
    rc, out, err = run([str(repo / "mole"), "completion", "--dry-run"], env=env)
    written = list(h.glob(".zshrc"))
    ok = rc == 1 and b"not found in PATH" in err and not written
    record("I-nopath", "missing PATH reports error; no config written",
           "PASS" if ok else "FAIL", f"rc={rc}", out, err, rc)

    # I5 normalize dry-run: seeded Mole line is previewed, file byte-identical.
    h, env = fresh_home("norm")
    env["SHELL"] = "/bin/zsh"
    zshrc = h / ".zshrc"
    zshrc.write_text('if output="$(mole completion zsh 2>/dev/null)"; then eval "$output"; fi\n')
    before = zshrc.read_bytes()
    rc, out, err = run([str(repo / "mole"), "completion", "--dry-run"], env=env)
    after = zshrc.read_bytes()
    ok = rc == 0 and b"Would normalize" in out and before == after
    record("I-normalize-dryrun", "normalize dry-run previews; rc file unchanged",
           "PASS" if ok else "FAIL", f"rc={rc}; identical={before == after}", out, err, rc)

    # I6 another tool's completion line is not mistaken for Mole.
    h, env = fresh_home("foreign")
    env["SHELL"] = "/bin/zsh"
    zshrc = h / ".zshrc"
    zshrc.write_text("gizmo completion zsh\n")
    before = zshrc.read_bytes()
    rc, out, err = run([str(repo / "mole"), "completion", "--dry-run"], env=env)
    after = zshrc.read_bytes()
    ok = rc == 0 and b"Would normalize" not in out and before == after
    record("I-foreign-line", "foreign completion line left untouched",
           "PASS" if ok else "FAIL", f"rc={rc}", out, err, rc)

    # I7 unsupported shell: exit 1, no config.
    h, env = fresh_home("tcsh")
    env["SHELL"] = "/bin/tcsh"
    rc, out, err = run([str(repo / "mole"), "completion", "--dry-run"], env=env)
    written = list(h.glob(".*"))
    ok = rc == 1 and b"Unsupported shell" in err
    record("I-unsupported-shell", "unsupported shell rejected",
           "PASS" if ok else "FAIL", f"rc={rc}", out, err, rc)

    # I8 help / unknown argument exit codes.
    rc, out, err = run([str(repo / "mole"), "completion", "--help"], env=base_env)
    record("I-help", "--help prints usage, exit 0",
           "PASS" if rc == 0 and b"Usage: mole completion" in out else "FAIL",
           f"rc={rc}", out, err, rc)
    rc, out, err = run([str(repo / "mole"), "completion", "tcsh"], env=base_env)
    record("I-bad-arg", "unknown shell argument exits 1 with usage",
           "PASS" if rc == 1 and b"Usage: mole completion" in out else "FAIL",
           f"rc={rc}", out, err, rc)


def main():
    global EVIDENCE
    repo = Path(sys.argv[2]).resolve() if len(sys.argv) > 2 else DEFAULT_REPO
    out_root = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else (
        repo / "scripts/.verify-batch-completion")
    out_root.mkdir(parents=True, exist_ok=True)
    EVIDENCE = out_root / ("run-" + uuid.uuid4().hex)
    EVIDENCE.mkdir(mode=0o700)

    home = Path(tempfile.mkdtemp(dir=EVIDENCE, prefix="home-"))
    tmpdir = Path(tempfile.mkdtemp(dir=EVIDENCE, prefix="tmp-"))
    base_env = make_env(home, tmpdir)
    # repo dir must be on PATH so `mole`/`mo` resolve in completion_name detection.
    base_env["PATH"] = f"{repo}:{base_env['PATH']}"

    commands = canonical_commands(repo)
    print(f"Repo: {repo}", flush=True)
    print(f"Retained evidence: {EVIDENCE}", flush=True)
    print(f"Canonical commands ({len(commands)}): {' '.join(commands)}", flush=True)

    check_generators(repo, base_env, commands)
    check_install_dryrun(repo, base_env, commands)

    failed = [r for r in RESULTS if r[2] == "FAIL"]
    gaps = [r for r in RESULTS if r[2] == "GAP"]
    print("\n=== Summary ===")
    for item, label, status, note in RESULTS:
        print(f"{status}  {item}  {label}")
    print(f"\n{len(RESULTS) - len(failed) - len(gaps)} passed, "
          f"{len(gaps)} gap, {len(failed)} failed")
    if gaps:
        print("gaps:", ", ".join(r[0] for r in gaps))
    if failed:
        print("failed:", ", ".join(r[0] for r in failed))
        sys.exit(1)


if __name__ == "__main__":
    main()
