#
# okay okay okay, so I snuck some python in, sue me.

import fcntl
import os
import pty
import select
import shutil
import signal
import struct
import sys
import tempfile
import termios
import time

import pyte

ELI = os.environ.get("ELI_BIN") or os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "bin", "eli")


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
            env["PATH"] = elixir_path + ":" + env["PATH"]
        if extra_env:
            env.update(extra_env)
        cmd = argv or [ELI, *args]
        pid, fd = pty.fork()
        if pid == 0:
            if cwd:
                os.chdir(cwd)
            os.execvpe(cmd[0], cmd, env)
        self.pid, self.fd = pid, fd
        fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))

    def pump(self, timeout=0.3):
        """Read everything available until output is quiet for `timeout`."""
        end = time.time() + timeout
        while True:
            left = end - time.time()
            if left <= 0:
                break
            r, _, _ = select.select([self.fd], [], [], left)
            if not r:
                break
            try:
                data = os.read(self.fd, 65536)
            except OSError:
                break
            if not data:
                break
            self.raw += data
            self.stream.feed(data)
            end = time.time() + timeout

    def wait_for(self, text, timeout=25):
        t0 = time.time()
        while time.time() - t0 < timeout:
            self.pump(0.15)
            if text in self.text():
                return True
        return False

    def send(self, data, settle=0.35):
        if isinstance(data, str):
            data = data.encode()
        os.write(self.fd, data)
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
        try:
            pid, _ = os.waitpid(self.pid, os.WNOHANG)
            return pid == 0
        except ChildProcessError:
            return False

    def close(self):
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
