# Eli

An IPython-style interactive shell for Elixir, written in Elixir. No dependencies.

https://github.com/user-attachments/assets/598b3984-3570-408f-81cd-4517b9ee87c7

## What you get

| IPython | Eli |
|---|---|
| syntax colours while you type | yes, configurable with ordinary variables (below) |
| arrow-key history, multi-line aware | Up/Down walk the lines of a multi-line input first, then history; typing `Enum.` then Up searches history by prefix; history is saved |
| multi-line cells | Enter runs complete code and otherwise starts an auto-indented line; typing `end` dedents; bracketed paste works |
| `!ls`, `x = !ls` | same, plus `#{elixir}` interpolation: `!echo #{name}` |
| Tab completion | modules, `Module.function`, Erlang `:modules`, variables, map keys (`user.na`), magics, file names (in strings, `!commands` and `%cd`/`%run`/...), programs after `!` |
| Ctrl-R history search | same: Ctrl-R again for older matches, Ctrl-S for newer |
| `%time`, `%timeit`, `%cd`, `%who`, `%whos`, `%reset`, `%history`, `%run`, `%load`, `%edit` | same (`%help` lists them); `%cd -` goes back |
| `Out[n]`, `_` | `Out[n]` prompts, `v()`, `v(n)`, `v(-2)`, `ans()` and `out(n)` (`_` can't be assigned in Elixir) |
| a long result starts on its own line | same, so its lines line up |
| trailing `;` hides the result | same |
| ` code` (leading space) | not saved in the history, like bash's `ignorespace` |
| `obj?` | `h Enum.map`: all of the IEx helpers (`h i t b exports c r flush ...`) are imported |
| `dir(obj)`, `dir()` | `dir Enum`, `dir Enum.map`, `dir x`, `dir()`: see [Looking around with dir](#looking-around-with-dir) |
| (not in IPython) | `String.length（“日本語”）` runs, `~c"日本"` shows its text, `%chars` explains a text: see [Other languages](#other-languages) |
| KeyboardInterrupt | Ctrl-C stops a running evaluation and keeps your variables |
| `input()` | `IO.gets/1`, `IO.read/1`, `:io.read/1` work; `:io.columns/0` knows the terminal width |

Like IEx, all input runs in one long-lived process: `self()`, the process dictionary,
messages (`flush()`) and processes started with `start_link` carry over between
inputs. Output from other processes, and log messages, are printed above the line
you are typing instead of in the middle of it.

## Install

Needs Elixir 1.14+ (so OTP 25+) and a POSIX `sh` with `stty` and `tty`. Nothing else.
The /bin should be executable, but if it isn't, just use `chmod +x`.

<img width="1152" height="259" alt="image" src="https://github.com/user-attachments/assets/3a10bcea-14c6-4239-913c-c69a9b7be993" />


```sh
# Debian (the extra erlang-* packages are what Mix.install/Hex need)
sudo apt install elixir erlang-inets erlang-ssl erlang-public-key erlang-xmerl
# OpenBSD
doas pkg_add elixir

tar xzf eli.tar.gz -C ~/src                          # creates ~/src/eli
ln -s ~/src/eli/bin/eli ~/.local/bin/eli             # any directory on your PATH
eli
```

### Android (Termux)

One script installs Elixir, Erlang and git with `pkg`, gets Eli and builds it.
Running it again updates Eli.

```sh
curl -fsSL https://raw.githubusercontent.com/ZianElijahSmith/Eli/main/install/termux.sh -o eli-termux.sh
bash eli-termux.sh
eli
```

It also handles two Android quirks:

* Some Termux builds (the Google Play one, for example) cannot run scripts whose
  first line is `#!/system/bin/sh`, and Erlang's launcher scripts have that line,
  so `erl` and `elixir` fail with `unable to open file "/system/bin/sh"`. If that
  happens, the script points them at Termux's own `sh` and adds a `pkg` hook that
  fixes them again after every Erlang upgrade.
* Android does not let apps make hard links, which Mix uses to lock a build. The
  `eli` launcher sets `MIX_OS_CONCURRENCY_LOCK=0` on Android by itself; to use
  `mix` directly, add `export MIX_OS_CONCURRENCY_LOCK=0` to `~/.bashrc`.

### Windows

Needs Elixir 1.15+ with Erlang/OTP 26+ (the official Windows installers are fine)
and Windows 10 or 11. Nothing else: the launcher uses the PowerShell that comes
with Windows.

```bat
:: from a Command Prompt, PowerShell or Windows Terminal window
cd C:\path\to\eli
bin\eli
```

To type just `eli` anywhere, add the `bin` folder to your PATH (Settings → System →
About → Advanced system settings → Environment Variables). `bin\eli.cmd` works
whatever the PowerShell execution policy is. Windows Terminal (the default on
Windows 11) gives the best result.

Differences on Windows:

* `!cmd` runs in `cmd.exe` (set `ELI_SHELL` to `powershell`, `pwsh`, or a shell
  that takes `-c`, such as Git Bash's `bash`). The output is shown as it arrives
  and **Ctrl-C stops the command** and everything it started, but commands get no
  keyboard input, so interactive programs (`!python`, `!vim`, `!more`) don't work.
* `!cd DIR`, `!cd /d D:\DIR` and `!chdir DIR` change the session's directory;
  Tab completion understands `\` as well as `/` and offers programs from `PATH`
  with a `PATHEXT` extension.
* `%edit` opens Notepad unless `VISUAL` or `EDITOR` is set. If Notepad is
  already open it may hand the file to the open window and return at once; set
  `EDITOR` to an editor that waits, e.g. `code --wait`.

Run the end-to-end test with `pip install pywinpty pyte psutil` and
`python test\pty\windows.py`.

The launcher compiles Eli on first use and again <strong>whenever the sources change.</strong>
<br><br>
This makes it VERY convenient and easy to update whenever sources change.
<br><br>
Run the tests with `mix test` (and optionally `python3 test/pty/smoke.py`,
`python3 test/pty/features.py` and `python3 test/pty/languages.py`, which drive a real pseudo-terminal and need
`pip install pyte`).

## Using libraries

* **In a session:** `Mix.install([{:jason, "~> 1.4"}, :req])`. Mix allows this once per
  VM, so install everything in one call.
* **At startup:** `eli -d jason -d 'req@~> 0.5'` (Hex, with Hex/rebar installed
  non-interactively if missing).
* **Always:** put the `Mix.install(...)` call in `~/.config/eli/init.exs`.
* **Your project:** `eli -S mix` loads the current Mix project and its deps first,
  like `iex -S mix` (extra arguments go to `mix run`, e.g. `eli -S mix --no-start`).

## Settings are variables

Everything is configured by assigning variables at the prompt. They take effect at
the next prompt. To keep them, put the same lines in `~/.config/eli/init.exs`
(or `./.eli.exs` for one project); init files run in the session.

| variable | meaning | default |
|---|---|---|
| `eli_colors` | map of token class => colour | the dark theme |
| `eli_color` | `false` switches all colour off (`NO_COLOR` is honoured too) | `true` |
| `eli_prompt` | input prompt; `{n}` is the input number | `"In [{n}]: "` |
| `eli_out_prompt` | result prompt | `"Out[{n}]: "` |
| `eli_history_size` | entries kept in memory and on disk | `5000` |
| `eli_inspect` | options for `inspect/2` when printing results | `[pretty: true, limit: 50]` |
| `eli_plain_symbols` | `false` leaves symbols such as `（` and `＝` as you typed them | `true` |

```elixir
eli_colors = %{eli_colors | keyword: :red, string: 208}      # change two classes
eli_colors = theme(:light)                                   # built-in light theme
eli_colors = %{eli_colors | comment: [:italic, :light_black]}
eli_prompt = "eli {n}> "
```

Colour classes: `atom attribute comment constant error function identifier info
interpolation key keyword macro magic module number operator prompt_cont prompt_in
prompt_out shell sigil string` (`macro` is `def`, `if`, `case`, `import`, ...;
`keyword` is `do end fn when and or not in else ...`; `key` is `foo:`).
A colour is a name (`:red`, `:light_blue`, `:bold`, `:italic`, `:underline`, see
`Eli.Style.names/0`), a number `0..255` (256-colour palette), `{r, g, b}`
(24-bit) or a list of those. Output of results uses the same colours. `%settings`
shows the current values and reports invalid entries.

## Keys

| key | action |
|---|---|
| Enter | run if complete, else new line |
| Alt-Enter, Ctrl-J | always new line |
| Tab | complete (a second Tab lists the choices); at the start of a line it indents |
| Up / Down | move through lines of the input, then through history (text before the cursor filters by prefix) |
| PgUp / PgDn | previous / next history entry (skipping the lines of an entry) |
| Ctrl-R | search history; Ctrl-R again: older match, Ctrl-S: newer, Enter: keep for editing, Esc or Ctrl-G: cancel |
| Ctrl-A / Ctrl-E, Home / End | start / end of line |
| Ctrl-Left / Ctrl-Right, Alt-B / Alt-F | word left / right |
| Ctrl-K, Ctrl-U | delete to end of line / to start of line |
| Ctrl-W, Alt-Backspace | delete the word before the cursor |
| Alt-D, Ctrl-Delete | delete the word after the cursor |
| Ctrl-Y | put back the last deleted text (consecutive deletes are joined) |
| Ctrl-_ | undo |
| Ctrl-L | clear screen |
| Ctrl-C | discard the input (or interrupt a running evaluation) |
| Ctrl-D | exit (on empty input); `exit`, `exit()`, `quit` and `%exit` work too |

## Magic commands

| command | what it does |
|---|---|
| `%cd DIR`, `%cd -`, `%pwd` | change the session's directory (`-`: the previous one) / show it |
| `%time EXPR` | run once, then show the wall time |
| `%timeit EXPR` | run many times: `932 ns ± 92.2 ns per loop (mean ± std. dev. of 6 runs, 500,000 loops each)` |
| `%chars TEXT`, `%chars A, B` | what a text is made of / why two texts that look the same are not equal; alone: the last result |
| `%who`, `%whos` | your variables / a table with their types and values |
| `%reset` | forget variables and results, start a new evaluator process (settings are kept) |
| `%history`, `%history N`, `%history -g TEXT` | this session's inputs / the last N / search the whole saved history |
| `%run FILE` | run a file in the session; its variables stay |
| `%load FILE` | put a file's code in the next prompt, to edit before running |
| `%edit`, `%edit N`, `%edit FILE` | edit the last input (or input N) in `$VISUAL`/`$EDITOR` and put it in the next prompt; with a file name, edit the file and run it |
| `%settings`, `%help`, `%exit` | |

Errors name the input they came from (`In[3]:1: (file)`), like IPython's cells.

## Looking around with dir

`dir` is Python's `dir()` for Elixir. Elixir values have no methods to list, so it
answers the question behind `dir()`: what is this, and what can I do with it?

| you type | you get |
|---|---|
| `dir Enum` | the module's functions, macros, callbacks and types, one line each: arguments and the first sentence of the docs; also struct fields, behaviours, and what a protocol is implemented for |
| `dir Enum, "sort"` | only the names containing `sort` (case ignored); `dir Enum, ~r/^map/` takes a regex |
| `dir Enum.map` | every arity of the function: arguments, `@spec`, summary (`dir Enum.map/2` for one arity) |
| `dir is_atom`, `dir case` | the same for an imported function or macro (Kernel, IEx helpers, special forms) |
| `dir x` | a value: its type, its keys / fields / elements, the protocols it implements and the functions of its module (`Map` for a map, `String` for a string, `URI` for a `%URI{}` ...) |
| `dir &String.upcase/1` | a function value: the function it points to |
| `dir()` | your variables (with type and value), the settings, and the helpers you can call |
| `dir :lists` | Erlang modules work too |

```
In [1]: dir Enum, "sort"
Enum  module
  Functions for working with collections (known as enumerables).

Functions (3 of 89 match "sort")
  sort(enumerable)                     Sorts the enumerable according to Erlang's te...
  sort(enumerable, sorter)             Sorts the enumerable by the given function.
  sort_by(enumerable, mapper, sorter \\ :asc)  Sorts the mapped results of the enume...

h Enum: full docs. dir Enum.name: one function. dir Enum, "text": only matching names.
Not listed: 14 hidden (@doc false).

In [2]: dir Enum.map
Enum.map/2  function
  map(enumerable, fun)
  @spec map(t(), (element() -> any())) :: list()
  Returns a list where each element is the result of invoking fun on each corresponding
  element of enumerable.

h Enum.map shows the full documentation and examples.

In [3]: user = %{name: "Ada", langs: ["en"]}; dir user
map, 2 keys
  %{name: "Ada", langs: ["en"]}

Keys (2)
  langs:  ["en"]
  name:   "Ada"

Protocols  Collectable, Enumerable, Inspect, JSON.Encoder

Functions in Map  dir Map.name for one
  delete/2           drop/2             equal?/2           fetch!/2
  fetch/2            filter/2           from_keys/2        from_struct/1
  get/2,3            get_and_update!/3  get_and_update/3   get_lazy/3
  ...

Enumerable  Enum and Stream functions work on it (as {key, value} pairs): dir Enum
```

`dir` prints in the session's colours and fits the terminal width. `h` then
gives the full documentation and examples for anything it lists.

## Other languages

Elixir itself handles text and names in any language (`名前 = "太郎"` works). Eli
helps with typing and reading them.

**Symbols from other keyboards.** Chinese, Japanese and Arabic keyboards and input
methods type their own brackets, commas, quotes and digits, which Elixir rejects. When
you press Enter, Eli replaces them with the plain ones. The line on the screen and in
the history is then ordinary Elixir:

| you type | Eli runs |
|---|---|
| `String.length（“日本語”）` | `String.length("日本語")` |
| `［1、2，3］ ｜＞ hd` | `[1,2,3] \|> hd` |
| `x ＝ ١٢ ＋ ٣` | `x = 12 + 3` |

It also removes the invisible characters that come along when code is copied from a web
page. Text inside quotes, sigils and comments is never changed, nor is code that is
valid already, nor files (`%run`, `%load`). `eli_plain_symbols = false` turns it off.

**Text in charlists.** Elixir prints a charlist with characters beyond ASCII as numbers;
Eli adds the text, also for charlists inside a result:

```
In [1]: ~c"日本"
Out[1]: [26085, 26412]  (text: "日本")
```

A list of numbers can't say whether it is text, so this is a guess: it appears when the
numbers read as writing in one script. `eli_inspect = [charlists: :as_lists]` turns it off.

**`%chars`** shows what can't be seen in a text: letters of another alphabet that look
alike, accents stored separately, invisible characters.

```
In [2]: %chars "pаy", "pay"
"pаy"  3 characters, 3 code points, 4 bytes
  #  char  code point  bytes  what it is
  1  p     U+0070      70     Latin letter
  2  а     U+0430      D0 B0  Cyrillic letter
  3  y     U+0079      79     Latin letter
  ! а (U+0430) is a Cyrillic letter. It looks like the Latin a but is not equal to it.
...
Compared
  They look the same but are not equal (==). First difference, character 2: а U+0430
  (Cyrillic letter) and a U+0061 (Latin letter).
```

Right-to-left text (Arabic, Hebrew) is drawn by the terminal. On lines that mix it with
code, some terminals show the parts in a different order; what runs is not affected.

## Shell commands

* `!cmd` runs `cmd` with `sh -c` attached to your terminal, so `less`, `vim`, `top`,
  `ssh` work. A plain `!cd DIR` (or `!cd -`) changes the directory of the session;
  anything more, like `!cd /tmp && make`, runs in a shell of its own and leaves the
  session where it was.
* `x = !cmd` captures stdout+stderr as a list of lines in `x`.
* `!echo #{x}` interpolates Elixir values.
* `sh("cmd")` does the same capture from inside Elixir code.
* Set `ELI_SHELL` to use another shell than `sh`.
* A leading `!` is a shell escape unless it looks like negation: `!is_nil(x)`,
  `!Enum.empty?(l)`, `!(a and b)` and `!!x` are Elixir.

## Known limitations

* **Ctrl-C during an interactive `!command` does nothing** (the VM ignores the signal
  and the child is not in the terminal's foreground group). Programs that handle
  Ctrl-C themselves work normally. A captured command (`x = !cmd`) can be interrupted.
* Character widths come from a built-in table (East Asian wide characters and
  emoji are two columns), so rare symbols can be off by a column on some terminals.
* The highlighter is a forgiving lexer, not the real parser: odd constructs may be
  coloured imperfectly. It never changes what runs.
* `Mix.install/2` can run only once per VM (a Mix restriction).
* Version 0.1 was tested on Elixir 1.14.0 and 1.18.4 with Erlang/OTP 25 under
  Linux; version 0.2 on Elixir 1.20.0-rc.5 with Erlang/OTP 29 under Linux. Elixir
  1.14+ and OpenBSD should work (only POSIX tools and `/dev/tty*` are used) but
  are untested with 0.2.

## How it works

`bin/eli` records the terminal device (`tty`) and starts the VM with `-noinput`
(otherwise the VM's own stdin reader steals key presses), `+Bi` (no Erlang BREAK
menu on Ctrl-C) and `+sbwtdio none` (the I/O threads sleep instead of spinning
after each read).

* The terminal is put in raw mode with `stty` for the whole session (`min 0 time 1`)
  and switched back to normal mode only while an interactive `!command` runs.
* `Eli.Input`, a process of its own, reads it one byte at a time (larger chunks
  inside a bracketed paste) and sends the bytes to the shell. A read waits in the
  kernel, so an idle Eli uses no CPU (0.1.0 polled 125 times a second, about 6% of
  a core).
* `Eli.Editor` draws the input (highlighting via `Eli.Highlighter`, widths via
  `Eli.Width`, completion via `Eli.Complete`). Input taller than the terminal is
  edited through a window of lines that follows the cursor, and printed whole
  once it runs, so the scrollback gets it exactly once.
* `Eli.Evaluator` evaluates the code (`Code.eval_quoted_with_env/3`) in one
  long-lived evaluator process run by `Eli.Runner`. Ctrl-C kills that process and
  a new one starts with the next input; variables are kept by the shell.
* `Eli.TTYIO` is the evaluator's group leader: it serves `IO.gets/1` while code
  runs, and while the prompt is showing it hands output from other processes to
  the editor, which prints it above the input. The default Logger handler writes
  through it too.
* SIGWINCH (terminal resized) redraws the input; SIGHUP (terminal closed) ends the VM.

On Windows there is no `stty`, `/dev/tty` or SIGWINCH. `bin\eli.cmd` runs
`bin\eli_launcher.ps1`, which builds Eli, turns off the console's own Ctrl-C handling
(so Ctrl-C arrives as a key) and starts the VM. Eli then switches the console to
raw input with `shell:start_interactive({noshell, raw})` (OTP 26+), reads keys
through the group leader, sends output through `Eli.ConsoleIO` (which turns
`\n` into `\r\n`, the job `stty`'s output processing does on Unix), and polls
the console size four times a second to notice resizes.


## Feedback
I welcome feedback from Elixir Developers, am grateful to Claude with Anthropic for helping me with this project, and welcome contributions made by hand.
