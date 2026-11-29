"""End-to-end smoke test: drives Eli in a real pseudo-terminal and checks the rendered screen.

    pip install pyte
    python3 test/pty/smoke.py          # uses whatever `elixir` is first in PATH

Set ELI_BIN to test another launcher. Exits non-zero if any check fails.
"""
import shutil
from harness import *
import sys, tempfile
fails = []
def check(name, cond, extra=""):
    print(("PASS " if cond else "FAIL ") + name + (("  " + extra) if (extra and not cond) else ""))
    if not cond: fails.append(name)

shutil.rmtree(os.path.join(tempfile.gettempdir(), "eli-pty-home"), ignore_errors=True)
s = Session()
assert s.wait_for("In [1]:")

# 1. variables survive an interrupt of a busy loop
s.send("x = 41" + ENTER)
s.send("Stream.iterate(0, & &1 + 1) |> Enum.each(fn _ -> :ok end)" + ENTER, 1.0)
s.send(CTRL_C, 1.0)
s.send("x + 1" + ENTER)
check("interrupt busy loop, keep variables", "KeyboardInterrupt" in s.text() and "Out[3]: 42" in s.text(), s.text()[-300:])

# 2. type-ahead during a long evaluation shows up at the next prompt
s.send("Process.sleep(1500)" + ENTER, 0.2)
s.send("100 + 1", 0.2)
time.sleep(2.0); s.pump(0.5)
check("type-ahead appears at next prompt", s.text().rstrip().endswith("In [5]: 100 + 1"), s.text()[-200:])
s.send(ENTER)
check("type-ahead executes", "Out[5]: 101" in s.text())

# 3. raw mode is restored after an interactive child
s.send("!echo from-child" + ENTER, 0.8)
s.send("2 + 2" + ENTER)
t = s.text()
check("shell then normal input (no double echo)", "from-child" in t and "In [7]: 2 + 2\nOut[7]: 4" in t, t[-250:])
s.send("!head -n1" + ENTER, 0.8)
s.send("hello child" + ENTER, 0.8)
check("interactive child reads terminal", t != s.text() and s.text().count("hello child") == 2, s.text()[-200:])
s.send("3 + 3" + ENTER)
check("raw mode back after child", "Out[9]: 6" in s.text(), s.text()[-200:])

# 4. history + multi-line still fine
s.send("if x == 41 do" + ENTER + ":yes" + ENTER + "end" + ENTER)
check("multi-line", "Out[10]: :yes" in s.text())
s.send(UP)
check("history up shows multi-line", s.text().rstrip().endswith("...: end"), s.text()[-150:])
s.send(CTRL_C)

# 5. colours still applied while typing
s.send("def x")
check("colour while typing", s.fg_at("def") == "brightblue", str(s.fg_at("def")))
s.send(CTRL_C)

# 6. runaway shell capture can be interrupted
s.send("r = !sleep 30; echo done" + ENTER, 0.5)
s.send(CTRL_C, 1.0)
check("interrupt capture", "KeyboardInterrupt" in s.text().split("Out[10]")[-1], s.text()[-200:])
s.send("1 + 1" + ENTER)
check("alive after interrupts", "Out[12]: 2" in s.text(), s.text()[-120:])

# 7. clean exit restores the tty
s.send(CTRL_D); time.sleep(1.0); s.pump(0.5)
check("exited", not s.alive())
print("FAILED:", fails if fails else "none")
s.close()

sys.exit(1 if fails else 0)
