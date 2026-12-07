"""End-to-end test of Eli on Windows: drives bin\\eli.cmd in a real console
(ConPTY) and checks the rendered screen. The Windows counterpart of smoke.py
and features.py, which use Unix-only tools.

    pip install pywinpty pyte psutil
    python test\\pty\\windows.py

Set ELI_BIN to test another launcher. Exits non-zero if any check fails.
"""
import shutil

import psutil
import pyte

from harness import *

fails = []


def check(name, cond, extra=""):
    print(("PASS " if cond else "FAIL ") + name + (("  " + extra) if (extra and not cond) else ""), flush=True)
    if not cond:
        fails.append(name)


def line(s):
    """The screen line the cursor is on."""
    return s.screen.display[s.screen.cursor.y].rstrip()


def run(s, code, settle=0.8):
    s.send(code + ENTER, settle)


def wait_text(s, text, timeout=10):
    end = time.time() + timeout
    while time.time() < end:
        s.pump(0.1)
        if text in s.text():
            return True
    return False


def beam_of(pid):
    """The BEAM (erl.exe) started by the launcher `pid`."""
    try:
        for child in psutil.Process(pid).children(recursive=True):
            if child.name().lower() in ("erl.exe", "beam.smp.exe"):
                return child
    except psutil.Error:
        pass
    return None


root = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
home = os.path.join(tempfile.gettempdir(), "eli-pty-home")
shutil.rmtree(home, ignore_errors=True)
work = tempfile.mkdtemp(prefix="eli-features-")
editor = os.path.join(work, "editor.cmd")
with open(editor, "w") as f:
    f.write("@echo ^|^> Enum.sum()>>\"%~1\"\n")
script = os.path.join(work, "script.exs").replace("\\", "/")
with open(script, "w") as f:
    f.write("ran_value = 6 * 7\n")

s = Session(cols=100, rows=40, cwd=root, extra_env={"EDITOR": editor, "VISUAL": ""})
check("starts", s.wait_for("In [1]:", 180), s.text()[-500:])

# 1. Ctrl-C interrupts a busy loop, variables survive
run(s, "x = 41")
s.send("Stream.iterate(0, & &1 + 1) |> Enum.each(fn _ -> :ok end)" + ENTER, 1.0)
s.send(CTRL_C, 1.0)
run(s, "x + 1")
check("Ctrl-C interrupts busy loop, variables kept", "KeyboardInterrupt" in s.text() and "Out[3]: 42" in s.text(), s.text()[-300:])
check("Ctrl-C did not end the VM", s.alive())

# 2. type-ahead during a long evaluation
s.send("Process.sleep(1500)" + ENTER, 0.2)
s.send("100 + 1", 0.2)
time.sleep(2.0); s.pump(0.5)
check("type-ahead appears at next prompt", s.text().rstrip().endswith("In [5]: 100 + 1"), s.text()[-200:])
s.send(ENTER)
check("type-ahead executes", "Out[5]: 101" in s.text())

# 3. shell commands (cmd.exe)
run(s, "!echo from-child", 1.5)
run(s, "2 + 2")
t = s.text()
check("!echo then normal input", "from-child" in t and "In [7]: 2 + 2\nOut[7]: 4" in t, t[-250:])
run(s, "files = !dir /b", 1.5)
run(s, '"mix.exs" in files')
check("x = !cmd captures lines", "Out[9]: true" in s.text(), s.text()[-300:])
run(s, "!exit 3", 1.5)
check("exit status is reported", "[exit status 3]" in s.text(), s.text()[-200:])
run(s, "!echo #{x * 2}", 1.5)
check("#{} interpolation", "\n82\n" in s.text(), s.text()[-200:])

# 4. Ctrl-C stops a running !command and its children
s.send("!ping -n 30 127.0.0.1" + ENTER, 2.5)
t0 = time.time()
s.send(CTRL_C, 1.0)
alive_pings = [p for p in psutil.process_iter(["name"]) if (p.info["name"] or "").lower() == "ping.exe"]
run(s, "1 + 1")
check("Ctrl-C stops !command", "^C" in s.text() and "Out[13]: 2" in s.text() and not alive_pings, s.text()[-300:])
s.send("r = !ping -n 30 127.0.0.1" + ENTER, 1.0)
s.send(CTRL_C, 1.0)
check("Ctrl-C interrupts a capture", "KeyboardInterrupt" in s.text().split("Out[13]")[-1], s.text()[-200:])

# 5. multi-line and history
run(s, "if x == 41 do" + ENTER + ":yes" + ENTER + "end")
check("multi-line", "Out[15]: :yes" in s.text(), s.text()[-200:])
s.send(UP)
check("history up shows multi-line", s.text().rstrip().endswith("...: end"), s.text()[-150:])
s.send(CTRL_C)

# 6. colours while typing
s.send("def x")
check("colour while typing", s.fg_at("def") == "brightblue", str(s.fg_at("def")))
s.send(CTRL_C)

# 7. cd
run(s, "start = File.cwd!();")
run(s, r"!cd C:\Windows && cd", 1.5)
run(s, "File.cwd!() == start")
check("!cd ... && ... does not move the session", "Out[18]: true" in s.text(), s.text()[-200:])
run(s, r"!cd /d C:\Windows")
run(s, "String.downcase(File.cwd!())")
check("!cd /d DIR moves the session", 'Out[20]: "c:/windows"' in s.text(), s.text()[-200:])
run(s, "%cd -")
run(s, "File.cwd!() == start")
check("%cd - goes back", "Out[22]: true" in s.text(), s.text()[-200:])

# 8. a lone Escape does not eat the next key
s.send("\x1b", 0.3)
s.send("x", 0.4)
check("Esc then x types x", line(s).endswith("In [23]: x"), line(s))
s.send(CTRL_C)

# 9. tab completion
run(s, 'user = %{name: "Ann", age: 3}')
s.send("Enum.ma\t", 0.8)
check("Tab lists Enum functions", "map_reduce/3" in s.text() and "max_by/2" in s.text(), s.text()[-400:])
s.send(CTRL_C)
check("Ctrl-C clears the list", "map_reduce/3" not in s.text(), s.text()[-300:])
s.send("Enu\t", 0.6)
check("Tab completes a module", line(s).endswith("Enum"), line(s))
s.send(CTRL_C)
s.send("user.na\t", 0.6)
check("Tab completes a map key", line(s).endswith("user.name"), line(s))
s.send(CTRL_C)
s.send('File.exists?("' + work.replace("\\", "/") + "/scr\t", 0.6)
check("Tab completes a file name in a string", line(s).endswith("script.exs"), line(s))
s.send(CTRL_C)
s.send("!notepa\t", 1.5)
check("Tab completes a program after !", line(s).lower().endswith("notepad.exe"), line(s))
s.send(CTRL_C)
s.send("%cd " + os.path.dirname(work) + "\\" + os.path.basename(work)[:-1] + "\t", 0.8)
check("Tab completes a backslash path", os.path.basename(work) + "\\" in line(s), line(s))
s.send(CTRL_C)

# 10. history search
s.send("abc", 0.2)
s.send("\x12", 0.3)
s.send("Ann", 0.5)
check("Ctrl-R finds an earlier input", 'user = %{name: "Ann", age: 3}\nhistory search: Ann' in s.text(), s.text()[-200:])
s.send("\x1b", 0.4)
check("Esc cancels the search", line(s).endswith("In [24]: abc") and "history search" not in s.text(), line(s))
s.send(CTRL_C)

# 11. editing keys and wide characters
s.send("alpha beta gamma", 0.2)
s.send("\x17", 0.2)   # Ctrl-W
s.send("\x01", 0.2)   # Ctrl-A
s.send("\x19", 0.4)   # Ctrl-Y
check("Ctrl-W then Ctrl-Y puts the word back", line(s).endswith("In [24]: gammaalpha beta"), line(s))
s.send("\x1f", 0.4)   # Ctrl-_
check("Ctrl-_ undoes", line(s).endswith("In [24]: alpha beta"), line(s))
s.send(CTRL_C)
s.send('w = "你好世界"', 0.5)
x = s.screen.cursor.x
s.send(LEFT * 2, 0.4)
check("wide characters: cursor columns", x == len("In [24]: ") + 14 and s.screen.cursor.x == x - 3, f"{x} {s.screen.cursor.x}")
s.send(CTRL_C)
s.send("café", 0.4)
check("accented letters", line(s).endswith("In [24]: café"), line(s))
s.send(CTRL_C)

# 12. output from other processes appears above the prompt
run(s, 'spawn(fn -> Process.sleep(700); IO.puts("background hello") end);', 0.3)
s.send("1 + ", 1.5)
t = s.text()
check("background output above the prompt", "background hello\nIn [25]: 1 +" in t and line(s).endswith("In [25]: 1 +"), t[-200:])
run(s, "1")
check("...and the input still runs", "Out[25]: 2" in s.text())
run(s, 'spawn(fn -> Process.sleep(600); require Logger; Logger.error("logged in the background") end);', 0.3)
s.send("2 * ", 1.5)
check("log messages above the prompt", "logged in the background" in s.text() and line(s).endswith("In [27]: 2 *"), s.text()[-300:])
run(s, "3")
check("...and the input still runs", "Out[27]: 6" in s.text())

# 13. linked crash, error locations
run(s, "keep = :me")
run(s, 'spawn_link(fn -> Process.sleep(400); raise "boom" end);', 1.5)
check("linked crash is reported", "evaluator process exited" in s.text() and "(RuntimeError) boom" in s.text(), s.text()[-400:])
run(s, "keep")
check("...variables are kept", "Out[30]: :me" in s.text(), s.text()[-200:])
run(s, 'Enum.map([1], fn x -> raise "in fn #{x}" end)')
t = s.text()
check("error names In[31], no internals", "In[31]:1: (file)" in t and "erl_eval" not in t and "Eli." not in t, t[-300:])

# 14. magics
run(s, "%timeit Enum.sum(1..100)", 0.3)
check("%timeit", wait_text(s, "per loop (mean ± std. dev. of"), s.text()[-200:])
s.pump(0.5)
run(s, "%whos")
check("%whos", "Variable" in s.text() and "keep" in s.text(), s.text()[-400:])
run(s, "%run " + script)
run(s, "ran_value")
check("%run keeps the file's variables", "Out[35]: 42" in s.text(), s.text()[-200:])
run(s, "Enum.to_list(1..3)")
run(s, "%edit", 2.5)
check("%edit puts the edited input in the prompt", "In [38]: Enum.to_list(1..3)\n    ...: |> Enum.sum()" in s.text(), s.text()[-200:])
run(s, "")
check("...and it runs", "Out[38]: 6" in s.text(), s.text()[-200:])
run(s, "%load " + script)
check("%load puts a file in the prompt", line(s).endswith("In [40]: ran_value = 6 * 7"), line(s))
s.send(CTRL_C)

# 15. terminal IO from evaluated code
run(s, ":io.columns()")
check(":io.columns() is the terminal width", "{:ok, 100}" in s.text(), s.text()[-100:])
s.send('IO.gets("name? ")' + ENTER, 0.6)
s.send("Bob" + ENTER, 0.6)
check("IO.gets reads from the terminal", 'Out[41]: "Bob\\n"' in s.text(), s.text()[-200:])

# 16. resize
s.resize(40, 60)
time.sleep(0.8)
s.pump(0.3)
run(s, ":io.columns()")
check("resize is noticed", "{:ok, 60}" in s.text(), s.text()[-100:])

# 17. bracketed paste runs as one input
code = "\n".join(f"p{i} = {i}" for i in range(1, 31)) + "\np1 + p30"
t0 = time.time()
s.write("\x1b[200~" + code + "\x1b[201~")
ok = False
while time.time() - t0 < 8:
    s.pump(0.05)
    if line(s).endswith("p1 + p30"):
        ok = True
        break
took = time.time() - t0
check("paste of 30 lines arrives", ok, f"{took:.2f}s")
run(s, "", 1.0)
check("...and runs as one input", "Out[43]: 31" in s.text(), s.text()[-200:])

# 18. idle CPU
beam = beam_of(s.pid)
if beam:
    beam.cpu_percent(None)
    time.sleep(5)
    idle = beam.cpu_percent(None)
    check("idle CPU under 1.5% of a core", idle < 1.5, f"{idle:.2f}%")
else:
    check("found the VM process", False)

# 19. exit()
run(s, "exit()", 3)
check("exit() leaves", not s.alive())
check("VM is gone after exit()", beam is None or not beam.is_running())
s.close()

# 20. input taller than the terminal: edited through a window, printed once
s = Session(cols=60, rows=12, cwd=root)
s.screen = pyte.HistoryScreen(60, 12, history=2000)
s.stream = pyte.ByteStream(s.screen)
assert s.wait_for("In [1]:")
scrollback = lambda: "\n".join("".join(c.data for c in row.values()).rstrip() for row in s.screen.history.top)
s.write("\x1b[200~" + "\n".join(f"q{i} = {i}" for i in range(1, 21)) + "\nq1 + q20\x1b[201~")
s.pump(1.5)
s.send("0", 0.4)
s.send("\x7f", 0.4)
s.send(UP * 15, 0.8)
check("tall input: cursor line stays on screen", line(s).endswith("...: q6 = 6"), line(s))
s.send(ENTER, 1.5)
check("tall input: runs", "Out[1]: 21" in s.text(), s.text()[-200:])
s.close()

# 21. closing the console ends the VM
s = Session(cwd=root)
assert s.wait_for("In [1]:")
beam = beam_of(s.pid)
s.close()
gone = False
for _ in range(80):
    time.sleep(0.1)
    if beam is None or not beam.is_running():
        gone = True
        break
check("closing the console ends the VM", gone)
if beam and beam.is_running():
    beam.kill()

shutil.rmtree(work, ignore_errors=True)
print("FAILED:", fails if fails else "none")
sys.exit(1 if fails else 0)
