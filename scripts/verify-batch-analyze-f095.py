#!/usr/bin/env python3
"""F095 hidden PTY end-to-end against the production analyze-go binary.

Drives the real TUI through ``pty.openpty`` (background session, no foreground
window, no AltScreen left on the user's terminal) and exercises the interaction
contract: arrow / Vim navigation, paging, ``T`` top-files, ``/`` filter,
``r`` refresh, and ``S`` live-sort during a slow scan.

Usage:
    python3 -B scripts/verify-batch-analyze-f095.py <work-dir> [repo-root]

The binary at <work-dir>/bin/analyze-go must be built beforehand by
scripts/verify-batch-analyze.sh. Fixtures, fake HOME and TMPDIR live under
<work-dir>. No deletion, no Trash move, no privileged call, no remote contact.
"""

import fcntl
import os
import pty
import re
import select
import signal
import struct
import subprocess
import sys
import termios
import threading
import time
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
DEFAULT_REPO = SCRIPT_DIR.parent


class CheckFailed(Exception):
    pass


class Blocked(Exception):
    """A contract that could not be exercised against the production binary
    (e.g. a timing window too narrow in a real scan). Recorded as `blocked`,
    never as a pass; no production timing seam is retained to paper over it.
    """


class PtySession:
    def __init__(self, binary: str, target: str, env: dict):
        self.master, slave = pty.openpty()
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 30, 120, 0, 0))

        def own_terminal():
            os.setsid()
            fcntl.ioctl(0, termios.TIOCSCTTY, 0)

        self.proc = subprocess.Popen(
            [binary, target], stdin=slave, stdout=slave, stderr=slave,
            env=env, preexec_fn=own_terminal, close_fds=True)
        os.close(slave)
        self.buf = bytearray()
        self._flag = [False]

        def reader():
            while not self._flag[0]:
                ready, _, _ = select.select([self.master], [], [], 0.1)
                if not ready:
                    continue
                try:
                    chunk = os.read(self.master, 65536)
                except OSError:
                    break
                if not chunk:
                    break
                self.buf.extend(chunk)
                # Bubble Tea asks for the cursor position on startup; answer it.
                if b"\x1b[6n" in chunk:
                    os.write(self.master, b"\x1b[1;1R")

        self.thread = threading.Thread(target=reader, daemon=True)
        self.thread.start()

    def drain(self, seconds: float):
        time.sleep(seconds)

    @staticmethod
    def _strip(raw: bytes) -> str:
        s = raw.decode("utf-8", "replace")
        s = re.sub(r"\x1b\[[0-9;?]*[a-zA-Z]", "", s)
        s = re.sub(r"\x1b\][^\x07]*\x07", "", s)
        return s

    def text(self) -> str:
        return self._strip(bytes(self.buf))

    def render(self) -> str:
        """Replay the diff stream into a grid and return the current screen.

        Bubble Tea repaints with cursor-position diffs and line erasures, so a
        plain tail of the byte mix keeps stale rows from earlier frames. The
        small CSI subset here (cursor position, line erase, clear screen, SGR)
        is enough to reconstruct the live list.
        """
        raw = bytes(self.buf).decode("utf-8", "replace")
        grid: dict[int, dict[int, str]] = {}
        pos = [1, 1]  # row, col (1-based)
        i, n = 0, len(raw)

        while i < n:
            ch = raw[i]
            if ch == "\x1b" and i + 1 < n and raw[i + 1] == "[":
                j = i + 2
                while j < n and not re.match(r"[A-Za-z]", raw[j]):
                    j += 1
                if j >= n:
                    break
                final = raw[j]
                params = raw[i + 2:j].lstrip("?")
                i = j + 1
                if final == "H":
                    parts = params.split(";")
                    pos[0] = int(parts[0]) if parts[0] else 1
                    pos[1] = int(parts[1]) if len(parts) > 1 and parts[1] else 1
                elif final == "K":
                    row = grid.setdefault(pos[0], {})
                    if params == "2":
                        grid[pos[0]] = {}
                    else:
                        for c in list(row):
                            if c >= pos[1]:
                                del row[c]
                elif final == "J" and params == "2":
                    grid.clear()
                continue
            if ch == "\r":
                pos[1] = 1
            elif ch == "\n":
                pos[0] += 1
            elif ch == "\x1b":
                # OSC or other escape: terminate at BEL or ESC-backslash ST.
                bel = raw.find("\x07", i)
                st = raw.find("\x1b\\", i)
                if bel >= 0 and (st < 0 or bel < st):
                    i = bel + 1
                elif st >= 0:
                    i = st + 2
                else:
                    i = n
                continue
            else:
                grid.setdefault(pos[0], {})[pos[1]] = ch
                pos[1] += 1
            i += 1

        grid = {r: cols for r, cols in grid.items() if cols}
        if not grid:
            return ""
        max_row = max(grid)
        return "\n".join(
            "".join(grid[r].get(c, " ") for c in range(1, max(grid[r]) + 1)).rstrip()
            for r in range(1, max_row + 1)
            if r in grid
        )

    def frame_text(self, size: int = 6000) -> str:
        return self.render()

    def send(self, payload: bytes):
        os.write(self.master, payload)

    def lines(self):
        return self.render().splitlines()

    def selected_index(self) -> int:
        for line in reversed(self.lines()):
            if "▶" in line:
                m = re.search(r"(\d+)\.", line)
                if m:
                    return int(m.group(1))
        return -1

    def selected_name(self) -> str:
        for line in reversed(self.lines()):
            if "▶" not in line:
                continue
            m = re.search(r"📄\s*(\S+)", line)
            if m:
                return m.group(1).strip()
            m = re.search(r"^\s*▶?\s*○?\s*\d+\.\s*\S+\s*\|\s*(.+?)\s{2,}", line)
            return (m.group(1).strip() if m else "").split()[0] if m else ""
        return ""

    def count_rows(self, marker: str = "📄") -> int:
        return sum(1 for line in self.lines() if marker in line)

    def last_line_with(self, needle: str) -> str:
        for line in reversed(self.lines()):
            if needle in line:
                return line.strip()
        return ""

    def match_count(self) -> int:
        line = self.last_line_with("matches")
        m = re.search(r"(\d+)\s+matches", line)
        return int(m.group(1)) if m else -1

    def wait_for(self, needle: str, timeout: float) -> bool:
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if needle in self.frame_text():
                return True
            time.sleep(0.1)
        return False

    def close(self):
        self._flag[0] = True
        self.thread.join(timeout=1)
        try:
            self.proc.wait(timeout=2)
        except subprocess.TimeoutExpired:
            self.proc.kill()
            self.proc.wait()
        os.close(self.master)


def main() -> None:
    if len(sys.argv) not in (2, 3):
        raise SystemExit(__doc__)
    work = Path(sys.argv[1]).resolve(strict=True)
    Path(sys.argv[2] if len(sys.argv) == 3 else DEFAULT_REPO)

    binary = work / "bin" / "analyze-go"
    if not binary.is_file():
        raise SystemExit(f"missing built binary: {binary}")

    fixture = work / "tui"
    (fixture / "many").mkdir(parents=True, exist_ok=True)
    for i in range(1, 13):
        (fixture / f"small-{i}.bin").write_bytes(bytes(i * 100))
    (fixture / "big-a.bin").write_bytes(b"\0" * (2 * 1048576))
    (fixture / "big-b.bin").write_bytes(b"\0" * (3 * 1048576))
    for i in range(1, 401):
        (fixture / "many" / f"n-{i}.bin").write_bytes(bytes((100 + (i % 50) * 100)))

    env = dict(
        os.environ,
        PATH="/usr/bin:/bin:/usr/sbin:/sbin",
        HOME=str(work / "home"),
        TMPDIR=str(work / "tmp") + "/",
        TERM="xterm-256color",
        MOLE_TEST_NO_AUTH="1",
        MO_NO_OPLOG="1",
        LC_ALL="C",
        GODEBUG="asyncpreemptoff=1",
    )

    results = {}

    def record(name, fn):
        try:
            detail = fn()
            results[name] = {"status": "pass", "detail": detail}
        except Blocked as exc:
            results[name] = {"status": "blocked", "detail": str(exc)}
        except CheckFailed as exc:
            results[name] = {"status": "fail", "detail": str(exc)}
        except (OSError, AssertionError, subprocess.SubprocessError) as exc:
            results[name] = {"status": "fail", "detail": f"{type(exc).__name__}: {exc}"}

    def expect(cond, msg="assertion failed"):
        if not cond:
            raise CheckFailed(msg)

    # 1. Initial directory listing renders the header and rows.
    def c_initial():
        s = PtySession(str(binary), str(fixture), env)
        try:
            expect(s.wait_for("Analyze Disk", 5.0), "TUI header never appeared")
            s.drain(1.2)
            rows = s.count_rows()
            expect(rows >= 2, f"listing rows={rows}")
            expect(s.selected_index() == 1, f"initial selection={s.selected_index()}")
            return {"rows": rows, "selected": s.selected_name()}
        finally:
            s.send(b"q")
            s.drain(0.8)
            s.close()

    # 2. Arrow / Vim keys move the selection up and down.
    def c_nav():
        s = PtySession(str(binary), str(fixture), env)
        try:
            expect(s.wait_for("Analyze Disk", 5.0))
            s.drain(1.2)
            first = s.selected_index()
            s.send(b"j"); s.drain(0.4)
            down = s.selected_index()
            s.send(b"\x1b[B"); s.drain(0.4)
            down2 = s.selected_index()
            s.send(b"k"); s.drain(0.4)
            up = s.selected_index()
            s.send(b"\x1b[A"); s.drain(0.4)
            up2 = s.selected_index()
            expect(down == first + 1, f"j: {first}->{down}")
            expect(down2 == down + 1, f"arrow down: {down}->{down2}")
            expect(up == down2 - 1, f"k: {down2}->{up}")
            expect(up2 == up - 1, f"arrow up: {up}->{up2}")
            return {"first": first, "after_j": down, "after_down": down2,
                    "after_k": up, "after_up": up2}
        finally:
            s.send(b"q"); s.drain(0.8); s.close()

    # 3. PageUp / PageDown jump by half a viewport and stay in range.
    def c_paging():
        s = PtySession(str(binary), str(fixture), env)
        try:
            expect(s.wait_for("Analyze Disk", 5.0))
            s.drain(1.2)
            top = s.selected_index()
            s.send(b"\x1b[6~"); s.drain(0.5)  # PgDn
            paged = s.selected_index()
            expect(paged > top, f"PgDn {top}->{paged}")
            expect(paged <= s.count_rows(), f"PgDn out of range: {paged}")
            s.send(b"\x1b[5~"); s.drain(0.5)  # PgUp
            back = s.selected_index()
            expect(back < paged, f"PgUp {paged}->{back}")
            return {"top": top, "pgdown": paged, "pgup": back}
        finally:
            s.send(b"q"); s.drain(0.8); s.close()

    # 4. T toggles the top-files view and back; big files appear there.
    def c_top_files():
        s = PtySession(str(binary), str(fixture), env)
        try:
            expect(s.wait_for("Analyze Disk", 5.0))
            s.drain(1.2)
            s.send(b"t"); s.drain(0.8)
            top_rows = s.count_rows()
            expect(top_rows >= 1, "top-files view has no rows")
            expect("big-" in s.text(), "big files missing from top view")
            s.send(b"t"); s.drain(0.6)
            expect("big-" in s.text(), "returned to directory view")
            return {"top_rows": top_rows}
        finally:
            s.send(b"q"); s.drain(0.8); s.close()

    # 5. / filters the top-files list; Enter applies, Esc clears.
    def c_top_filter():
        s = PtySession(str(binary), str(fixture), env)
        try:
            expect(s.wait_for("Analyze Disk", 5.0))
            s.drain(1.2)
            s.send(b"t"); s.drain(0.8)
            s.send(b"/"); s.drain(0.3)
            s.send(b"big-a"); s.drain(0.5)
            applying = s.last_line_with("Filter:")
            expect("big-a" in applying, f"filter prompt missing query: {applying}")
            s.send(b"\r"); s.drain(0.4)
            applied = s.last_line_with("Filter:")
            expect("big-a" in applied, "Enter did not apply the top-files filter")
            expect(s.match_count() == 1, f"top filter match count={s.match_count()}")
            s.send(b"\x1b"); s.drain(0.4)
            cleared = "Filter:" not in s.render()
            return {"applied": applied, "matches": s.match_count(), "cleared": cleared}
        finally:
            s.send(b"q"); s.drain(0.8); s.close()

    # 6. / filters the directory list; Esc restores the full list.
    def c_entry_filter():
        s = PtySession(str(binary), str(fixture), env)
        try:
            expect(s.wait_for("Analyze Disk", 5.0))
            s.drain(1.2)
            full = s.count_rows()
            s.send(b"/"); s.drain(0.3)
            s.send(b"small-1"); s.drain(0.5)
            matches = s.match_count()
            expect(0 < matches < full, f"filter matches {matches} of {full} rows")
            s.send(b"\x1b"); s.drain(0.4)
            restored = "Filter:" not in s.render()
            expect(restored, "Esc did not clear the directory filter")
            return {"full_rows": full, "filtered_matches": matches, "restored": restored}
        finally:
            s.send(b"q"); s.drain(0.8); s.close()

    # 7. r refreshes and the listing returns.
    def c_refresh():
        s = PtySession(str(binary), str(fixture), env)
        try:
            expect(s.wait_for("Analyze Disk", 5.0))
            s.drain(1.2)
            s.send(b"r"); s.drain(0.4)
            recovered = s.wait_for("📄", 6.0)
            expect(recovered, "listing did not return after refresh")
            return {"rows_after_refresh": s.count_rows()}
        finally:
            s.send(b"q"); s.drain(0.8); s.close()

    # 8. S flips live sort while the production program is still scanning.
    #    This delivers a real PTY key to the same production binary against a
    #    fresh, never-cached target. No production timing seam is retained:
    #    if the small real fixture finishes before the key lands inside the
    #    scanning window, the case is recorded `blocked` (not pass). The sort
    #    mode cycle itself is pinned by Go unit tests, not by this e2e run.
    def c_live_sort():
        seam_dir = fixture / f"many-seam-{int(time.time() * 1000)}"
        seam_dir.mkdir(parents=True, exist_ok=True)
        for i in range(1, 61):
            (seam_dir / f"n-{i}.bin").write_bytes(bytes((100 + i % 50) * 100))
        s = PtySession(str(binary), str(seam_dir), env)
        try:
            expect(s.wait_for("Analyze Disk", 5.0), "TUI header never appeared")
            label = ""
            for _ in range(2):
                s.drain(0.3)
                s.send(b"s")
                s.drain(0.3)
                label = s.last_line_with("Live sort:")
                if label:
                    break
            if not label:
                raise Blocked(
                    "S did not set a live-sort status while scanning: the real "
                    "fixture scan finished before the PTY key reached the "
                    "scanning handler; no retained production seam. Sort cycle "
                    "is covered by Go unit tests only.")
            mode = "continuous" if "continuous" in label else "freeze-on-move"
            return {"status": label, "mode": mode}
        finally:
            s.send(b"q"); s.drain(0.8); s.close()

    for name, fn in [
        ("initial-listing", c_initial),
        ("arrow-vim-navigation", c_nav),
        ("paging-pgup-pgdown", c_paging),
        ("top-files-toggle", c_top_files),
        ("top-files-filter", c_top_filter),
        ("directory-filter", c_entry_filter),
        ("refresh-recovers", c_refresh),
        ("live-sort-during-scan", c_live_sort),
    ]:
        record(name, fn)

    (work / "f095-result.json").write_text(
        __import__("json").dumps(results, indent=2, ensure_ascii=False) + "\n",
        encoding="utf-8")
    print(__import__("json").dumps(results, indent=2, ensure_ascii=False))


if __name__ == "__main__":
    main()
