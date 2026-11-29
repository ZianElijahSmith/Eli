# Eli

An IPython-style interactive shell for Elixir, written in Elixir. No dependencies.
<img width="1190" height="405" alt="image" src="https://github.com/user-attachments/assets/d45e7db2-f192-40fa-9e23-69406d327f25" />


## What you get

| IPython | Eli |
|---|---|
| syntax colours while you type | yes, configurable with ordinary variables (below) |
| arrow-key history, multi-line aware | Up/Down walk the lines of a multi-line input first, then history; typing `Enum.` then Up searches history by prefix; history is saved |
| multi-line cells | Enter runs complete code and otherwise starts an auto-indented line; typing `end` dedents; bracketed paste works |
| `!ls`, `x = !ls` | same, plus `#{elixir}` interpolation: `!echo #{name}` |
| `%time`, `%cd`, `%who`, `%reset` | same (`%help` lists them) |
| `Out[n]`, `_` | `Out[n]` prompts, `ans()` and `out(n)` (`_` can't be assigned in Elixir) |
| trailing `;` hides the result | same |
| `obj?` | `h Enum.map`: all of the IEx helpers (`h i t b exports c r ...`) are imported |
| KeyboardInterrupt | Ctrl-C stops a running evaluation and keeps your variables |
| `input()` | `IO.gets/1`, `IO.read/1` work |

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

The launcher compiles Eli on first use and again <strong>whenever the sources change.</strong>
<br><br>
This makes it VERY convenient and easy to update whenever sources change.
<br><br>
Run the tests with `mix test` (and optionally `python3 test/pty/smoke.py`, which
drives a real pseudo-terminal and needs `pip install pyte`).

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
| Up / Down | move through lines of the input, then through history |
| PgUp / PgDn | previous / next history entry (skipping the lines of an entry) |
| Ctrl-A / Ctrl-E, Home / End | start / end of line |
| Ctrl-Left / Ctrl-Right, Alt-B / Alt-F | word left / right |
| Ctrl-K, Ctrl-U, Ctrl-W | delete to end of line / to start of line / word |
| Ctrl-L | clear screen |
| Ctrl-C | discard the input (or interrupt a running evaluation) |
| Ctrl-D | exit (on empty input) |

## Shell commands

* `!cmd` runs `cmd` with `sh -c` attached to your terminal, so `less`, `vim`, `top`,
  `ssh` work. `cd` is special-cased so it changes the directory of the session.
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
* Each input is evaluated in a fresh process, so the process dictionary does not
  carry over between inputs (variables, imports and aliases do).
* No tab completion yet.
* Wide characters (CJK, emoji) can misplace the cursor.
* The highlighter is a forgiving lexer, not the real parser: odd constructs may be
  coloured imperfectly. It never changes what runs.
* `Mix.install/2` can run only once per VM (a Mix restriction).
* Tested on Elixir 1.14.0 and 1.18.4 with Erlang/OTP 25 under Linux. OTP 26+ and
  OpenBSD should work (only POSIX tools and `/dev/tty*` are used) but are untested.

## How it works

`bin/eli` records the terminal device (`tty`) and starts the VM with `-noinput`
(otherwise the VM's own stdin reader steals key presses) and `+Bi` (no Erlang BREAK
menu on Ctrl-C). The terminal is put in raw mode with `stty` for the whole session
and read with non-blocking polls; it is switched back to normal mode only while an
interactive `!command` runs. Input is drawn by `Eli.Editor` (highlighting via
`Eli.Highlighter`), evaluated by `Eli.Evaluator` (`Code.eval_quoted_with_env/3`)
in a worker process that `Eli.Runner` can kill on Ctrl-C, and `Eli.TTYIO` serves
`IO.gets/1` as the session's group leader.


## Feedback
I welcome feedback from Elixir Developers, am grateful to Claude with Anthropic for helping me with this project, and welcome contributions made by hand.
