# Changelog

## Unreleased

New
* Android (Termux): `install/termux.sh` installs Elixir and Eli in one step and
  updates Eli when run again. Where Termux cannot start Erlang's `#!/system/bin/sh`
  scripts (e.g. the Google Play build), it points them at Termux's `sh` and keeps
  them fixed after upgrades. The launcher sets `MIX_OS_CONCURRENCY_LOCK=0` on
  Android, where apps cannot make the hard links Mix uses for its build lock.
* Windows support: `bin\eli.cmd` launcher; raw console input through the VM's own
  terminal driver (OTP 26+); `!commands` run in `cmd.exe` (or `ELI_SHELL`) with
  live output and Ctrl-C; resizes noticed by polling; Tab completion of
  `PATHEXT` programs and `\` paths; `%edit` defaults to Notepad.
* `test/pty/windows.py`: end-to-end test on a Windows console (ConPTY);
  `test/pty/harness.py` runs on both Unix and Windows.
* `dir`, like Python's `dir()`: `dir Enum` lists a module's functions, macros,
  callbacks and types with their arguments and a one-line summary each;
  `dir Enum.map` shows a function's arities, `@spec` and summary; `dir x` shows
  what a value is (type, keys or fields, protocols) and the functions that work
  on it; `dir()` lists variables, settings and helpers. `dir Enum, "sort"` (or a
  regex) keeps only matching names.
* Symbols typed with another keyboard or input method (`（ ） ＝ ， 、 “ ” ، ١٢`, no-break
  and zero-width spaces) become the plain ones Elixir reads when Enter is pressed. Text
  in quotes and code that is valid already are never changed. `eli_plain_symbols = false`
  turns it off.
* The text of charlists beyond ASCII is shown: `[26085, 26412]  (text: "日本")`.
* `%chars` explains a text character by character (code points, bytes, script) and points
  out lookalike letters, separately stored accents and invisible characters;
  `%chars A, B` compares two texts.

Fixed
* Warnings about the syntax of an input were printed twice.

## 0.2.0

New
* Tab completion: modules, functions (Elixir and Erlang), variables, map keys,
  magics, file names, programs after `!`.
* Ctrl-R / Ctrl-S history search; Ctrl-Y (put back deleted text); Ctrl-_ (undo);
  Alt-D / Ctrl-Delete (delete next word).
* Magics: `%timeit`, `%whos`, `%history`, `%run`, `%load`, `%edit`, `%cd -`;
  `exit()` / `quit()` leave; an unknown magic suggests the closest one.
* `v()`, `v(n)`, `v(-n)` for earlier results.
* Input that starts with a space is not saved in the history.
* Output from other processes and log messages are printed above the line being
  typed; `:io.columns/0` and `:io.read/1` work; terminal resizes are noticed
  at once; closing the terminal ends the VM.
* Errors name the input (`In[3]:1`) and leave out Eli's own stack frames.
* A long result starts on the line after `Out[n]:` (like IPython).

Fixed
* All inputs run in one evaluator process (like IEx): `self()`, the process
  dictionary, `flush()` and `start_link`ed processes carry over between inputs.
* `v()` crashed.
* `!cd /tmp && make` changed the session's directory; only a plain `cd` does now.
* Escape followed by a key swallowed the key.
* Idle CPU: about 6% of a core → 0.2% (the terminal is read by a blocking reader
  process instead of polling).
* Wide characters (CJK, emoji) no longer misplace the cursor.
* A closing bracket on its own line dedents, like `end`.
* Input taller than the terminal (a long paste) filled the scrollback with a new
  copy of its first lines at every key press. It is now edited through a window
  that follows the cursor and printed whole, once, when it runs.
