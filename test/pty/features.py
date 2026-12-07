"""End-to-end test of the features added in Eli 0.2: drives Eli in a real
pseudo-terminal and checks the rendered screen.

    pip install pyte
    python3 test/pty/features.py       # uses whatever `elixir` is first in PATH

Set ELI_BIN to test another launcher. Exits non-zero if any check fails.
"""
import shutil
import subprocess
from harness import *

fails = []


def check(name, cond, extra=""):
    print(("PASS " if cond else "FAIL ") + name + (("  " + extra) if (extra and not cond) else ""))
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
    """The BEAM process started (through a shell script) by `pid`."""
    todo = [str(pid)]
    while todo:
        p = todo.pop()
        try:
            if "beam" in open(f"/proc/{p}/comm").read():
                return p
        except OSError:
            continue
        todo += subprocess.run(["pgrep", "-P", p], capture_output=True, text=True).stdout.split()
    return None


def cpu_ticks(pid):
    fields = open(f"/proc/{pid}/stat").read().rsplit(")", 1)[1].split()
    return int(fields[11]) + int(fields[12])


home = os.path.join(tempfile.gettempdir(), "eli-pty-home")
shutil.rmtree(home, ignore_errors=True)
work = tempfile.mkdtemp(prefix="eli-features-")
editor = os.path.join(work, "editor.sh")
with open(editor, "w") as f:
    f.write("#!/bin/sh\n# stands in for $EDITOR: adds a line to the file\nprintf '%s\\n' '|> Enum.sum()' >> \"$1\"\n")
os.chmod(editor, 0o755)
script = os.path.join(work, "script.exs")
with open(script, "w") as f:
    f.write("ran_value = 6 * 7\n")

s = Session(cols=100, rows=40, extra_env={"EDITOR": editor, "VISUAL": ""})
assert s.wait_for("In [1]:")

# 1. one evaluator process for the whole session
run(s, "{:ok, sup} = Supervisor.start_link([], strategy: :one_for_one)")
run(s, "me = self()")
run(s, "[me == self(), Process.alive?(sup)]")
check("same process between inputs, start_link survives", "Out[3]: [true, true]" in s.text(), s.text()[-300:])
run(s, "send(self(), :hello)")
run(s, "flush()")
check("flush() shows messages sent to self()", ":hello\nOut[5]: :ok" in s.text(), s.text()[-200:])
run(s, "Process.put(:k, 1)")
run(s, "Process.get(:k)")
check("process dictionary persists", "Out[7]: 1" in s.text())

# 2. v()
run(s, "v()")
run(s, "v(-2)")
run(s, "v(3)")
t = s.text()
check("v() v(-2) v(3)", "Out[8]: 1" in t and "Out[9]: 1" in t and "Out[10]: [true, true]" in t, t[-200:])

# 3. cd
run(s, "start = File.cwd!();")
run(s, "!cd /tmp && pwd", 1.2)
run(s, "File.cwd!() == start")
check("!cd ... && ... does not move the session", "Out[13]: true" in s.text(), s.text()[-200:])
run(s, "%cd /tmp")
run(s, "%cd -")
run(s, "File.cwd!() == start")
check("%cd - goes back", "Out[16]: true" in s.text(), s.text()[-200:])

# 4. a lone Escape does not eat the next key
s.send("\x1b", 0.3)
s.send("x", 0.4)
check("Esc then x types x", line(s).endswith("In [17]: x"), line(s))
s.send(CTRL_C)

# 5. tab completion
run(s, 'user = %{name: "Ann", age: 3}')
s.send("Enum.ma\t", 0.6)
check("Tab lists Enum functions", "map_reduce/3" in s.text() and "max_by/2" in s.text(), s.text()[-400:])
s.send(CTRL_C)
check("Ctrl-C clears the list", "map_reduce/3" not in s.text(), s.text()[-300:])
s.send("Enu\t", 0.6)
check("Tab completes a module", line(s).endswith("Enum"), line(s))
s.send(CTRL_C)
s.send("user.na\t", 0.6)
check("Tab completes a map key", line(s).endswith("user.name"), line(s))
s.send(CTRL_C)
s.send("%tim\t", 0.6)
check("Tab completes a magic", line(s).endswith("%time"), line(s))
s.send(CTRL_C)
s.send('File.exists?("' + work + "/scr\t", 0.6)
check("Tab completes a file name in a string", line(s).endswith("script.exs"), line(s))
s.send(CTRL_C)
s.send("   \t", 0.4)
check("Tab at line start indents", line(s).endswith(":") and s.screen.cursor.x == len("In [18]: ") + 5, repr(line(s)))
s.send(CTRL_C)

# 6. history search
s.send("abc", 0.2)
s.send("\x12", 0.3)
s.send("Ann", 0.5)
check("Ctrl-R finds an earlier input", 'In [18]: user = %{name: "Ann", age: 3}\nhistory search: Ann' in s.text(), s.text()[-200:])
s.send("\x1b", 0.4)
check("Esc cancels the search", line(s).endswith("In [18]: abc") and "history search" not in s.text(), line(s))
s.send(CTRL_C)
s.send("\x12", 0.3)
s.send("Ann", 0.4)
s.send(ENTER, 0.5)
check("Enter keeps the found input for editing", line(s).endswith('In [18]: user = %{name: "Ann", age: 3}'), line(s))
s.send(ENTER)
check("...and Enter again runs it", 'Out[18]: %{name: "Ann", age: 3}' in s.text(), s.text()[-200:])

# 7. editing keys
s.send("alpha beta gamma", 0.2)
s.send("\x17", 0.2)   # Ctrl-W
s.send("\x01", 0.2)   # Ctrl-A
s.send("\x19", 0.4)   # Ctrl-Y
check("Ctrl-W then Ctrl-Y puts the word back", line(s).endswith("In [19]: gammaalpha beta"), line(s))
s.send("\x1f", 0.4)   # Ctrl-_
check("Ctrl-_ undoes", line(s).endswith("In [19]: alpha beta"), line(s))
s.send(CTRL_C)
s.send("one two three", 0.2)
s.send("\x01", 0.2)
s.send("\x1bd", 0.4)  # Alt-D
check("Alt-D deletes the next word", line(s).endswith("In [19]:  two three"), line(s))
s.send(CTRL_C)
s.send('w = "你好世界"', 0.5)
x = s.screen.cursor.x
s.send(LEFT * 2, 0.4)
check("wide characters: cursor columns", x == len("In [19]: ") + 14 and s.screen.cursor.x == x - 3, f"{x} {s.screen.cursor.x}")
s.send(CTRL_C)

# 8. output from other processes appears above the prompt, the typed text stays
run(s, 'spawn(fn -> Process.sleep(700); IO.puts("background hello") end);', 0.3)
s.send("1 + ", 1.5)
t = s.text()
check("background output above the prompt", "background hello\nIn [20]: 1 +" in t and line(s).endswith("In [20]: 1 +"), t[-200:])
run(s, "1")
check("...and the input still runs", "Out[20]: 2" in s.text())
run(s, 'spawn(fn -> Process.sleep(600); require Logger; Logger.error("logged in the background") end);', 0.3)
s.send("2 * ", 1.5)
check("log messages above the prompt", "logged in the background" in s.text() and line(s).endswith("In [22]: 2 *"), s.text()[-300:])
run(s, "3")
check("...and the input still runs", "Out[22]: 6" in s.text())

# 9. a crash in a linked process is reported, variables survive
run(s, "keep = :me")
run(s, 'spawn_link(fn -> Process.sleep(400); raise "boom" end);', 1.5)
check("linked crash is reported", "evaluator process exited" in s.text() and "(RuntimeError) boom" in s.text(), s.text()[-400:])
run(s, "keep")
check("...variables are kept", "Out[25]: :me" in s.text(), s.text()[-200:])

# 10. stack traces show the input number, not Eli's internals
run(s, 'Enum.map([1], fn x -> raise "in fn #{x}" end)')
t = s.text()
check("error names In[26], no internals", "In[26]:1: (file)" in t and "erl_eval" not in t and "Eli." not in t, t[-300:])

# 11. magics
run(s, "%timeit Enum.sum(1..100)", 0.3)
check("%timeit", wait_text(s, "per loop (mean ± std. dev. of"), s.text()[-200:])
s.pump(0.5)
run(s, "%whos")
check("%whos", "Variable" in s.text() and "keep" in s.text() and "map (2)" in s.text(), s.text()[-400:])
run(s, "%history 2")
check("%history 2", "27: %timeit Enum.sum(1..100)\n  28: %whos" in s.text(), s.text()[-200:])
run(s, "%run " + script)
run(s, "ran_value")
check("%run keeps the file's variables", "Out[31]: 42" in s.text(), s.text()[-200:])
run(s, "Enum.to_list(1..3)")
run(s, "%edit", 1.5)
check("%edit puts the edited input in the prompt", "In [34]: Enum.to_list(1..3)\n    ...: |> Enum.sum()" in s.text(), s.text()[-200:])
run(s, "")
check("...and it runs", "Out[34]: 6" in s.text(), s.text()[-200:])
run(s, "%load " + script)
check("%load puts a file in the prompt", line(s).endswith("In [36]: ran_value = 6 * 7"), line(s))
s.send(CTRL_C)
run(s, "%tiemit 1")
check("unknown magic suggests the right one", "did you mean %timeit?" in s.text(), s.text()[-200:])

# 12. terminal IO from evaluated code
run(s, ":io.columns()")
check(":io.columns() is the terminal width", "{:ok, 100}" in s.text(), s.text()[-100:])
s.send('IO.gets("name? ")' + ENTER, 0.6)
s.send("Bob" + ENTER, 0.6)
check("IO.gets reads from the terminal", 'Out[38]: "Bob\\n"' in s.text(), s.text()[-200:])

# 13. input starting with a space is not saved in the history
run(s, ' secret = "hunter2"')
run(s, "public = 1")
hist = open(os.path.join(home, "hist")).read()
check("leading space keeps input out of the history", "hunter2" not in hist and "public = 1" in hist)

# 14. resize
fcntl.ioctl(s.fd, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 60, 0, 0))
s.screen.resize(40, 60)
time.sleep(0.4)
run(s, ":io.columns()")
check("resize is noticed", "{:ok, 60}" in s.text(), s.text()[-100:])

# 15. a long bracketed paste arrives at once and runs as one input
code = "\n".join(f"p{i} = {i}" for i in range(1, 31)) + "\np1 + p30"
t0 = time.time()
os.write(s.fd, ("\x1b[200~" + code + "\x1b[201~").encode())
ok = False
while time.time() - t0 < 5:
    s.pump(0.05)
    if line(s).endswith("p1 + p30"):
        ok = True
        break
took = time.time() - t0
check("paste of 30 lines is quick", ok and took < 1.5, f"{took:.2f}s")
run(s, "")
check("...and runs as one input", "Out[42]: 31" in s.text(), s.text()[-200:])

# 16. idle CPU
beam = beam_of(s.pid)
c0 = cpu_ticks(beam)
time.sleep(5)
idle = (cpu_ticks(beam) - c0) / os.sysconf("SC_CLK_TCK") / 5 * 100
check("idle CPU under 1.5% of a core", idle < 1.5, f"{idle:.2f}%")

# 17. exit()
run(s, "exit()", 1.5)
check("exit() leaves", not s.alive())
s.close()

# 18. input taller than the terminal: edited through a window, printed once
import pyte
s = Session(cols=60, rows=12)
s.screen = pyte.HistoryScreen(60, 12, history=2000)
s.stream = pyte.ByteStream(s.screen)
assert s.wait_for("In [1]:")
scrollback = lambda: "\n".join("".join(c.data for c in row.values()).rstrip() for row in s.screen.history.top)
os.write(s.fd, ("\x1b[200~" + "\n".join(f"q{i} = {i}" for i in range(1, 21)) + "\nq1 + q20\x1b[201~").encode())
s.pump(1.0)
s.send("0", 0.4)
s.send("\x7f", 0.4)
s.send(UP * 15, 0.6)
check("tall input: cursor line stays on screen", line(s).endswith("...: q6 = 6"), line(s))
check("tall input: no copies in the scrollback while editing", "q1 = 1" not in scrollback(), scrollback()[-300:])
s.send(ENTER, 1.0)
everything = scrollback() + "\n" + s.text()
once = all(everything.count(f"q{i} = {i}\n") == 1 for i in range(1, 21))
check("tall input: printed once when run", once and "Out[1]: 21" in everything, everything[-300:])
s.close()

# 19. closing the terminal ends Eli (no orphaned BEAM)
s = Session()
assert s.wait_for("In [1]:")
beam = beam_of(s.pid)
os.close(s.fd)
gone = False
for _ in range(30):
    time.sleep(0.1)
    if not os.path.exists(f"/proc/{beam}") or open(f"/proc/{beam}/stat").read().split()[2] == "Z":
        gone = True
        break
check("hang-up ends the VM", gone)
s.close()

shutil.rmtree(work, ignore_errors=True)
print("FAILED:", fails if fails else "none")
sys.exit(1 if fails else 0)
