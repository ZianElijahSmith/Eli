"""End-to-end test of the language features: symbols from other keyboards, text in
charlists, %chars. Drives Eli in a real pseudo-terminal.

    pip install pyte
    python3 test/pty/languages.py

Set ELI_BIN to test another launcher. Exits non-zero if any check fails.
"""
from harness import *

fails = []


def check(name, cond, extra=""):
    print(("PASS " if cond else "FAIL ") + name + (("  " + extra) if (extra and not cond) else ""))
    if not cond:
        fails.append(name)


def run(s, code, settle=0.8):
    s.send(code + ENTER, settle)


s = Session(cols=100, rows=60)
assert s.wait_for("In [1]:")

# symbols from other keyboards
run(s, "String.length（“日本語”）")
t = s.text()
check("full-width symbols run, and the line shows plain ones", 'In [1]: String.length("日本語")\nOut[1]: 3' in t, t[-200:])
run(s, "x ＝ ١٢ ＋ ٣")
check("Arabic digits", "In [2]: x = 12 + 3\nOut[2]: 15" in s.text(), s.text()[-200:])
run(s, '"（＝，）１"')
check("text in quotes is kept", 'Out[3]: "（＝，）１"' in s.text(), s.text()[-200:])
s.send(UP * 2, 0.4)
check("history holds the plain symbols", s.screen.display[s.screen.cursor.y].rstrip().endswith("In [4]: x = 12 + 3"))
s.send(CTRL_C)
run(s, "f ＝ fn a －＞")
run(s, "a ＊ ２")
run(s, "end")
run(s, "f.（４）")
t = s.text()
check("input over several lines", "a * 2" in t and "Out[5]: 8" in t, t[-300:])
run(s, "eli_plain_symbols = false")
run(s, "[1，2]")
check("eli_plain_symbols = false", "unexpected token" in s.text(), s.text()[-300:])
run(s, "eli_plain_symbols = true")

# charlists
run(s, '~c"日本"')
check("text of a charlist", '[26085, 26412]  (text: "日本")' in s.text(), s.text()[-200:])
run(s, '{:ok, [~c"東京", 1]}')
check("text of a charlist inside a value", '(text inside: "東京")' in s.text(), s.text()[-200:])
run(s, "[200, 201, 404]")
check("numbers get no text", s.text().rstrip().split("\n")[-2].endswith("[200, 201, 404]"), s.text()[-200:])
s.send("\x0c", 0.4)

# %chars
run(s, '%chars "é", "é"')
t = s.text()
check("%chars compares", "U+0065 U+0301" in t and "look the same but are not equal" in t, t[-600:])
s.send("%cha\t", 0.6)
check("Tab completes %chars", s.screen.display[s.screen.cursor.y].rstrip().endswith("%chars"))
s.send(CTRL_C)
run(s, '"日本"')
run(s, "%chars")
check("%chars without a text takes the last result", "2 characters, 2 code points, 6 bytes" in s.text(), s.text()[-400:])
run(s, "%chars nope")
check("%chars reports errors", "undefined variable" in s.text() or "cannot compile" in s.text(), s.text()[-300:])
run(s, "1 + 1")
check("the session goes on", "Out[16]: 2" in s.text(), s.text()[-200:])

s.close() if hasattr(s, "close") else None
print("\n%d failed" % len(fails))
sys.exit(1 if fails else 0)
