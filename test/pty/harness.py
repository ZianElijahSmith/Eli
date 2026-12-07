#
# okay okay okay, so I snuck some python in, sue me.
#
# Unix: a real pseudo-terminal (pty). Windows: a ConPTY console through
# pywinpty (`pip install pywinpty pyte`); there the launcher is bin\eli.cmd.

import os
import shutil
import sys
import tempfile
import time

import pyte

WINDOWS = sys.platform == "win32"

if WINDOWS:
    import queue
    import threading

    from winpty import PtyProcess
else:
    import fcntl
    import pty
    import select
    import signal
    import struct
    import termios

_here = os.path.dirname(os.path.abspath(__file__))
ELI = os.environ.get("ELI_BIN") or os.path.join(_here, "..", "..", "bin", "eli.cmd" if WINDOWS else "eli")


class Session:
    def __init__(self, args=(), rows=24, cols=80, elixir_path=None, extra_env=None, cwd=None, argv=None):
        self.rows, self.cols = rows, cols
        self.screen = pyte.Screen(cols, rows)
        self.stream = pyte.ByteStream(self.screen)
        self.raw = b""
        home = os.path.join(tempfile.gettempdir(), "eli-pty-home")
        os.makedirs(home, exist_ok=True)
        env = dict(os.environ)
        env.update(
            TERM="xterm-256color",
            HOME=home,
            LANG="C.UTF-8",
            ELI_HISTORY=os.path.join(home, "hist"),
            XDG_CONFIG_HOME=os.path.join(home, "config"),
        )
        env.pop("NO_COLOR", None)
        if elixir_path:
            env["PATH"] = elixir_path + os.pathsep + env["PATH"]
        if extra_env:
            env.update(extra_env)
        cmd = argv or [ELI, *args]
        if WINDOWS:
            self._spawn_windows(cmd, env, cwd)
        else:
            pid, fd = pty.fork()
            if pid == 0:
                if cwd:
                    os.chdir(cwd)
                os.execvpe(cmd[0], cmd, env)
            self.pid, self.fd = pid, fd
            fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))

    # -- Windows backend ----------------------------------------------------------

    def _spawn_windows(self, cmd, env, cwd):
        line = " ".join(f'"{c}"' if " " in c else c for c in cmd)
        self.proc = PtyProcess.spawn(line, cwd=cwd, env=env, dimensions=(self.rows, self.cols))
        self.pid = self.proc.pid
        self._q = queue.Queue()

        def reader():
            while True:
                try:
                    data = self.proc.read(65536)
                except Exception:
                    self._q.put(None)
                    return
                if data:
                    self._q.put(data.encode("utf-8", "replace"))

        threading.Thread(target=reader, daemon=True).start()

    def _read(self, timeout):
        """Some output within `timeout` seconds: bytes, b"" if none, None at EOF."""
        if WINDOWS:
            try:
                data = self._q.get(timeout=timeout)
            except queue.Empty:
                return b""
            return data
        r, _, _ = select.select([self.fd], [], [], timeout)
        if not r:
            return b""
        try:
            return os.read(self.fd, 65536) or None
        except OSError:
            return None

    def write(self, data):
        if isinstance(data, bytes):
            data = data.decode("utf-8")
        if WINDOWS:
            self.proc.write(data)
        else:
            os.write(self.fd, data.encode())

    def resize(self, rows, cols):
        if WINDOWS:
            self.proc.setwinsize(rows, cols)
        else:
            fcntl.ioctl(self.fd, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))
        self.screen.resize(rows, cols)

    # -- common ---------------------------------------------------------------------

    def pump(self, timeout=0.3):
        """Read everything available until output is quiet for `timeout`."""
        end = time.time() + timeout
        while True:
            left = end - time.time()
            if left <= 0:
                break
            data = self._read(left)
            if not data:
                break
            self.raw += data
            self.stream.feed(data)
            end = time.time() + timeout

    def wait_for(self, text, timeout=60 if WINDOWS else 25):
        t0 = time.time()
        while time.time() - t0 < timeout:
            self.pump(0.15)
            if text in self.text():
                return True
        return False

    def send(self, data, settle=0.35):
        self.write(data)
        self.pump(settle)

    def text(self):
        return "\n".join(line.rstrip() for line in self.screen.display).rstrip()

    def show(self, title=""):
        print(f"--- {title} " + "-" * max(0, 60 - len(title)))
        print(self.text())

    def fg_at(self, needle):
        """Foreground colour of the first occurrence of `needle` on screen."""
        for y in range(len(self.screen.display) - 1, -1, -1):
            line = self.screen.display[y]
            x = line.rfind(needle)
            if x >= 0:
                return self.screen.buffer[y][x].fg
        return None

    def alive(self):
        if WINDOWS:
            return self.proc.isalive()
        try:
            pid, _ = os.waitpid(self.pid, os.WNOHANG)
            return pid == 0
        except ChildProcessError:
            return False

    def close(self):
        if WINDOWS:
            try:
                self.proc.terminate(force=True)
            except Exception:
                pass
            return
        try:
            os.kill(self.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        try:
            os.waitpid(self.pid, 0)
        except ChildProcessError:
            pass


UP, DOWN, RIGHT, LEFT = "\x1b[A", "\x1b[B", "\x1b[C", "\x1b[D"
ENTER = "\r"
CTRL_D = "\x04"
CTRL_C = "\x03"
ALT_ENTER = "\x1b\r"
