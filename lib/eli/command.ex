defmodule Eli.Command do
  @moduledoc """
  Classifies and runs one submitted input:

    * `!cmd`        - shell command (terminal attached)
    * `x = !cmd`    - shell command, output lines bound to `x`
    * `%name args`  - magic command (`%help` lists them)
    * anything else - Elixir code

  A trailing `;` runs code without printing the result (like IPython).
  """

  alias Eli.{Chars, Charlist, Evaluator, Highlighter, Results, Runner, Settings, Shell, Style, Terminal, Timeit, Width}

  @magics ~w(cd chars edit exit help history load pwd quit reset run settings time timeit who whos)

  @help """
  Eli - an IPython-style shell for Elixir

    expr;              run without printing the result
    !cmd               run a shell command (attached to the terminal)
    x = !cmd           capture the output lines of a command in x
    !echo \#{x}         Elixir interpolation works inside shell commands
    %cd DIR (- = back) %pwd   %who   %whos   %reset   %settings   %help   %exit
    %time EXPR         run once and show how long it took
    %timeit EXPR       run many times and show the time per run
    %chars TEXT        what a text is made of: each character, its code and script;
                       %chars A, B compares two that look the same
    %history [N]       this session's inputs (%history -g TEXT searches all history)
    %run FILE          run a file in this session (its variables stay)
    %load FILE         put a file's code in the next prompt
    %edit [N | FILE]   edit the last input (or input N) in $EDITOR, then it is in the
                       next prompt; %edit FILE edits a file and runs it

    h Enum.map         documentation; every IEx helper works (h i t b exports c r flush ...)
    dir Enum  dir x    like Python's dir(): a module's functions with summaries, a value's
                       type, keys and functions (dir Enum.map, dir Enum, "sort", dir())
    v()  v(3)  v(-2)   last result / result of input 3 (Out[3]) / the one before the last
    sh("ls")           run a command and get its output as a list of lines
    Mix.install([...]) use Hex packages (once per session; or start with eli -d NAME)

  Keys
    Enter              run if the code is complete, otherwise start a new line
    Alt-Enter, Ctrl-J  always start a new line
    Tab                complete names, Module.functions, map keys and files (indent at line start)
    Up / Down          walk through the lines of multi-line input, then history
                       (text typed before pressing Up filters history by prefix)
    Ctrl-R             search history (Ctrl-R again: older, Ctrl-S: newer, Enter: keep, Esc: cancel)
    Ctrl-A/E, Home/End line start / end       Ctrl-Left/Right, Alt-B/F  word left / right
    Ctrl-K / Ctrl-U    delete to end / start of line
    Ctrl-W / Alt-D     delete word before / after the cursor (also Alt-Backspace / Ctrl-Delete)
    Ctrl-Y             put back what was deleted              Ctrl-_  undo
    Ctrl-L  clear screen     Ctrl-C  discard input     Ctrl-D  exit (on empty input)

  Code runs in one long-lived process, so self(), the process dictionary, flush() and
  processes started with start_link carry over between inputs. Ctrl-C stops running code
  (a new evaluator process takes over; variables are kept).
  Input that starts with one space is not saved in the history.

  Settings are plain variables (see %settings): eli_colors, eli_color, eli_prompt,
  eli_out_prompt, eli_history_size, eli_inspect, eli_plain_symbols. Put them in
  ~/.config/eli/init.exs to keep them.

  Symbols typed with another keyboard, like f（１，２） or x ＝ ٣, become the plain ones
  when you press Enter. Text in quotes is never changed.
  """

  # What IEx helpers such as h/1 return to say "there is nothing to print".
  @dont_display :"do not show this result in output"

  @type parsed ::
          :code
          | {:shell, String.t()}
          | {:capture, String.t(), String.t()}
          | {:magic, String.t(), String.t()}

  @doc "Names of the magic commands."
  def magics, do: @magics

  @spec parse(String.t()) :: parsed
  def parse(text) do
    t = String.trim(text)

    cond do
      t in ["exit", "quit", "exit()", "quit()"] ->
        {:magic, "exit", ""}

      m = Regex.run(~r/\A([a-z_][A-Za-z0-9_]*)[ \t]*=[ \t]*(!.*)\z/s, t) ->
        [_, var, bang] = m

        case shell_cmd(bang) do
          {:ok, cmd} -> {:capture, var, cmd}
          :no -> :code
        end

      String.starts_with?(t, "!") ->
        case shell_cmd(t) do
          {:ok, cmd} -> {:shell, cmd}
          :no -> :code
        end

      m = Regex.run(~r/\A%([a-z][a-z0-9_]*)(?:[ \t]+(.*))?\z/s, t) ->
        [_, name | arg] = m
        {:magic, name, arg |> List.first() |> Kernel.||("") |> String.trim()}

      true ->
        :code
    end
  end

  # `!is_nil(x)`, `!Enum.empty?(l)`, `!(a and b)`, `!!x` are Elixir; everything else
  # after a leading `!` is a shell command.
  defp shell_cmd("!" <> cmd = bang) do
    if Regex.match?(~r/\A!\s*(?:\(|!|=|[A-Z]|@|[a-z_][A-Za-z0-9_]*[?!]?(?:\(|\.[a-z(]))/, bang),
      do: :no,
      else: {:ok, String.trim(cmd)}
  end

  @doc "Should Enter add a new line instead of submitting?"
  def incomplete?(text), do: parse(text) == :code and Evaluator.status(text) == :incomplete

  @doc """
  Runs `code` in session `s` using display settings `st` (`Eli.Settings.read/1`).
  Returns `{:cont, session}` or `{:halt, session}`.
  """
  def execute(code, s, st) do
    n = s.count + 1
    s = %{s | count: n, inputs: Map.put(s.inputs, n, code)}

    case parse(code) do
      {:magic, name, arg} -> magic(name, arg, n, s, st)
      {:shell, cmd} -> shell(cmd, n, s, st)
      {:capture, var, cmd} -> capture(var, cmd, n, s, st)
      :code -> run_code(code, n, s, st, false)
    end
  end

  # -- code --------------------------------------------------------------------

  defp run_code(code, n, s, st, time?) do
    {quiet?, code} = strip_semicolon(code)
    eval = fn -> Evaluator.eval(code, s.binding, s.env, file: "In[#{n}]") end
    {us, outcome} = :timer.tc(fn -> Runner.run(eval) end)

    s =
      case outcome do
        {:ok, {:ok, value, binding, env}} ->
          if value != @dont_display do
            Results.put(n, value)
            unless quiet?, do: print_out(n, value, st)
          end

          %{s | binding: binding, env: env}

        failure ->
          report(failure, st)
          s
      end

    if time?, do: info("Wall time: " <> format_time(us), st)
    {:cont, s}
  end

  defp strip_semicolon(code) do
    trimmed = String.trim_trailing(code)

    if String.ends_with?(trimmed, ";"),
      do: {true, String.trim_trailing(trimmed, ";")},
      else: {false, code}
  end

  # Like IPython: a result that doesn't fit on the rest of the Out[n] line starts
  # on the next line, so all of its lines line up and use the whole width.
  defp print_out(n, value, st) do
    prompt = Settings.expand_prompt(st.out_prompt, n)
    cols = Terminal.columns()
    pw = Width.of(prompt)
    inline = Evaluator.inspect_value(value, st, max(cols - pw, 20))

    text =
      if pw > 0 and String.contains?(inline, "\n"),
        do: ["\n", Evaluator.inspect_value(value, st, cols)],
        else: inline

    IO.puts([Style.paint(prompt, st.ansi[:prompt_out]), text, charlist_text(value, inline, cols - pw, st)])
  end

  # [26085, 26412]  (text: "日本") - on a line of its own if it doesn't fit.
  defp charlist_text(value, shown, room, st) do
    found = if Keyword.get(st.inspect, :charlists, :infer) == :infer, do: Charlist.texts(value)

    case found do
      nil ->
        ""

      {:self, text} ->
        note = "(text: #{short(text)})"
        plain = Regex.replace(~r/\e\[[0-9;]*m/, shown, "")
        fits? = not String.contains?(plain, "\n") and Width.of(plain) + 2 + Width.of(note) <= room
        [if(fits?, do: "  ", else: "\n"), Style.paint(note, st.ansi[:info])]

      {:inside, texts} ->
        ["\n", Style.paint("(text inside: #{Enum.map_join(texts, ", ", &short/1)})", st.ansi[:info])]
    end
  end

  defp short(text) do
    cut = Width.truncate(text, 60)
    if cut == text, do: inspect(text), else: inspect(cut) <> "..."
  end

  # Prints what went wrong in a `Runner.run/1` outcome.
  defp report({:ok, {:error, message}}, st), do: print_error(message, st)
  defp report(:interrupted, st), do: print_error("KeyboardInterrupt", st)
  defp report({:crashed, pid, reason}, st), do: print_error(crash_message(pid, reason), st)
  defp report(other, st), do: print_error(inspect(other), st)

  @doc false
  # The evaluator died (a process linked to it crashed, or it was killed). The
  # variables are kept by the shell; a new evaluator starts with the next input.
  def crash_message(pid, reason),
    do: "** (EXIT from #{inspect(pid)}) evaluator process exited: " <> exit_reason(reason)

  defp exit_reason({exception, stack}) when is_exception(exception) and is_list(stack) do
    "an exception was raised:\n    " <>
      (:error |> Exception.format(exception, stack) |> String.trim_trailing() |> String.replace("\n", "\n    "))
  end

  defp exit_reason(reason), do: Exception.format_exit(reason)

  defp print_error(message, st),
    do: IO.puts(Style.paint(String.trim_trailing(message), st.ansi[:error]))

  defp info(text, st), do: IO.puts(Style.paint(text, st.ansi[:info]))

  defp format_time(us) when us < 1_000, do: "#{us} µs"
  defp format_time(us) when us < 1_000_000, do: "#{Float.round(us / 1_000, 2)} ms"
  defp format_time(us), do: "#{Float.round(us / 1_000_000, 3)} s"

  # -- shell -------------------------------------------------------------------

  defp shell(cmd, n, s, st) do
    case interpolate(cmd, n, s) do
      {:ok, cmd} ->
        case Shell.plain_cd(cmd) do
          {:cd, dir} -> change_dir(dir, st)
          :no -> run_shell(cmd, st)
        end

      {:error, message} ->
        print_error(message, st)
    end

    {:cont, s}
  end

  defp run_shell(cmd, st) do
    case Shell.run(cmd) do
      {:ok, 0} -> :ok
      {:ok, status} -> info("[exit status #{status}]", st)
      {:error, message} -> print_error(message, st)
    end
  end

  defp capture(var, cmd, n, s, st) do
    with {:ok, cmd} <- interpolate(cmd, n, s),
         {:ok, {:ok, lines, _status}} <- Runner.run(fn -> Shell.capture(cmd) end) do
      Results.put(n, lines)
      print_out(n, lines, st)
      {:cont, %{s | binding: Keyword.put(s.binding, String.to_atom(var), lines)}}
    else
      {:error, message} ->
        print_error(message, st)
        {:cont, s}

      {:ok, {:error, message}} ->
        print_error(message, st)
        {:cont, s}

      failure ->
        report(failure, st)
        {:cont, s}
    end
  end

  # Elixir interpolation inside shell commands: !echo #{name}. Evaluated by the
  # evaluator, like any code (so Ctrl-C works).
  defp interpolate(cmd, n, s) do
    if String.contains?(cmd, "\#{") do
      body = cmd |> String.replace("\\", "\\\\") |> String.replace("\"\"\"", "\\\"\\\"\\\"")
      code = "\"\"\"\n" <> body <> "\n\"\"\""

      case Runner.run(fn -> Evaluator.eval(code, s.binding, s.env, file: "In[#{n}]") end) do
        {:ok, {:ok, value, _, _}} -> {:ok, String.replace_suffix(value, "\n", "")}
        {:ok, {:error, message}} -> {:error, message}
        :interrupted -> {:error, "KeyboardInterrupt"}
        {:crashed, pid, reason} -> {:error, crash_message(pid, reason)}
      end
    else
      {:ok, cmd}
    end
  end

  defp change_dir(arg, st) do
    case Shell.change_dir(arg) do
      {:ok, dir} -> IO.puts(dir)
      {:error, message} -> print_error(message, st)
    end
  end

  # -- magics ------------------------------------------------------------------

  defp magic(name, _arg, _n, s, _st) when name in ["exit", "quit"], do: {:halt, s}

  defp magic("cd", arg, _n, s, st) do
    change_dir(unquote_arg(arg), st)
    {:cont, s}
  end

  defp magic("pwd", _arg, _n, s, _st) do
    IO.puts(File.cwd!())
    {:cont, s}
  end

  defp magic(name, "", _n, s, st) when name in ["time", "timeit", "run", "load"] do
    what = if name in ["run", "load"], do: "FILE", else: "EXPRESSION"
    print_error("usage: %#{name} #{what}", st)
    {:cont, s}
  end

  defp magic("time", expr, n, s, st), do: run_code(expr, n, s, st, true)

  defp magic("timeit", expr, n, s, st) do
    {_quiet?, expr} = strip_semicolon(expr)
    code = "fn ->\n" <> expr <> "\nend"

    measure = fn ->
      case Evaluator.eval(code, s.binding, s.env, file: "In[#{n}]") do
        {:ok, fun, _, _} -> Timeit.run(fun)
        {:error, message} -> {:error, message}
      end
    end

    case Runner.run(measure) do
      {:ok, {:ok, result}} -> info(Timeit.report(result), st)
      {:ok, {:error, message}} -> print_error(message, st)
      failure -> report(failure, st)
    end

    {:cont, s}
  end

  # %chars "a", "b" - the arguments are a list; without any, the last result.
  defp magic("chars", arg, n, s, st) do
    code = if arg == "", do: "[v()]", else: "[" <> arg <> "\n]"

    case Runner.run(fn -> Evaluator.eval(code, s.binding, s.env, file: "In[#{n}]") end) do
      {:ok, {:ok, values, _, _}} ->
        case Chars.report(values, st.ansi, Terminal.columns()) do
          {:ok, report} ->
            IO.write(report)

          :error ->
            why = if arg == "", do: "the last result is not text; ", else: ""
            print_error("%chars: #{why}give it one or more strings, charlists, atoms or code points", st)
        end

      failure ->
        report(failure, st)
    end

    {:cont, s}
  end

  defp magic("who", _arg, _n, s, _st) do
    names = for {name, _} <- user_variables(s.binding), do: name
    IO.puts(if names == [], do: "Interactive namespace is empty.", else: Enum.join(names, "  "))
    {:cont, s}
  end

  defp magic("whos", _arg, _n, s, st) do
    case user_variables(s.binding) do
      [] -> IO.puts("Interactive namespace is empty.")
      vars -> print_whos(vars, st)
    end

    {:cont, s}
  end

  defp magic("reset", _arg, _n, s, st) do
    keep = Enum.filter(s.binding, fn {k, _} -> setting?(k) end)
    Results.clear()
    Runner.restart()
    info("Variables cleared and a new evaluator process started (settings kept).", st)
    {:cont, %{s | binding: keep, env: Evaluator.new_env()}}
  end

  defp magic("history", arg, n, s, st) do
    case String.split(arg) do
      [] ->
        print_inputs(Enum.reject(s.inputs, fn {k, _} -> k == n end), st)

      ["-g" | words] when words != [] ->
        text = Enum.join(words, " ")

        s.history
        |> Enum.filter(&String.contains?(&1, text))
        |> Enum.take(50)
        |> Enum.reverse()
        |> Enum.each(&print_entry("", &1, st))

      [count] ->
        case Integer.parse(count) do
          {k, ""} when k > 0 ->
            s.inputs |> Enum.reject(fn {i, _} -> i == n end) |> Enum.sort() |> Enum.take(-k) |> print_inputs(st)

          _ ->
            print_error("usage: %history [N] or %history -g TEXT", st)
        end

      _ ->
        print_error("usage: %history [N] or %history -g TEXT", st)
    end

    {:cont, s}
  end

  defp magic("run", arg, _n, s, st), do: run_file(Path.expand(unquote_arg(arg)), s, st)

  defp magic("load", arg, _n, s, st) do
    path = Path.expand(unquote_arg(arg))

    case File.read(path) do
      {:ok, code} -> Process.put(:eli_prefill, String.trim_trailing(code))
      {:error, reason} -> print_error("%load: #{path}: #{:file.format_error(reason)}", st)
    end

    {:cont, s}
  end

  defp magic("edit", "", n, s, st), do: edit_text(last_code_input(s, n), s, st)

  defp magic("edit", arg, _n, s, st) do
    case Integer.parse(arg) do
      {k, ""} ->
        case Map.fetch(s.inputs, k) do
          {:ok, text} ->
            edit_text(text, s, st)

          :error ->
            print_error("%edit: there is no input #{k} in this session", st)
            {:cont, s}
        end

      _not_a_number ->
        path = Path.expand(unquote_arg(arg))

        case open_editor(path) do
          :ok ->
            if File.exists?(path), do: run_file(path, s, st), else: {:cont, s}

          {:error, message} ->
            print_error(message, st)
            {:cont, s}
        end
    end
  end

  defp magic("settings", _arg, _n, s, st) do
    for {key, value} <- s.binding, setting?(key) do
      IO.puts("#{key} = #{inspect(value, pretty: true, width: 78)}")
    end

    for problem <- Settings.problems(s.binding), do: print_error(problem, st)

    IO.puts("""

    Colour classes: #{Enum.join(Style.classes(), " ")}
    Colour specs:   :red | :light_blue | :bold | 208 (0..255) | {r, g, b} | [:bold, :red]
    Examples:       eli_colors = %{eli_colors | keyword: :red}
                    eli_colors = theme(:light)
                    eli_color = false
    """)

    {:cont, s}
  end

  defp magic("help", _arg, _n, s, _st) do
    IO.puts(@help)
    {:cont, s}
  end

  defp magic(other, _arg, _n, s, st) do
    closest = Enum.max_by(@magics, &String.jaro_distance(&1, other))

    hint =
      if String.jaro_distance(closest, other) > 0.8,
        do: "did you mean %#{closest}?",
        else: "try %help"

    print_error("unknown magic %#{other} (#{hint})", st)
    {:cont, s}
  end

  # -- helpers for the magics ------------------------------------------------------

  defp setting?(name), do: name |> Atom.to_string() |> String.starts_with?("eli_")

  defp user_variables(binding) do
    binding
    |> Enum.reject(fn {k, _} -> setting?(k) end)
    |> Enum.map(fn {k, v} -> {Atom.to_string(k), v} end)
    |> Enum.sort()
  end

  defp unquote_arg(arg) do
    case Regex.run(~r/\A(["'])(.*)\1\z/s, String.trim(arg)) do
      [_, _, inner] -> inner
      nil -> String.trim(arg)
    end
  end

  defp run_file(path, s, st) do
    with {:ok, code} <- File.read(path),
         {:ok, {:ok, _value, binding, env}} <-
           Runner.run(fn -> Evaluator.eval(code, s.binding, s.env, file: path) end) do
      {:cont, %{s | binding: binding, env: env}}
    else
      {:error, reason} when is_atom(reason) ->
        print_error("#{path}: #{:file.format_error(reason)}", st)
        {:cont, s}

      failure ->
        report(failure, st)
        {:cont, s}
    end
  end

  # The newest input of this session that was Elixir code (not a magic or shell command).
  defp last_code_input(s, n) do
    case Enum.filter(s.inputs, fn {k, text} -> k < n and parse(text) == :code end) do
      [] -> ""
      inputs -> inputs |> Enum.max_by(&elem(&1, 0)) |> elem(1)
    end
  end

  # Edits `text` in $EDITOR; the result goes into the next prompt.
  defp edit_text(text, s, st) do
    case private_tmp_dir(5) do
      {:ok, dir} ->
        path = Path.join(dir, "edit.exs")

        try do
          File.write!(path, text <> "\n")

          case open_editor(path) do
            :ok -> Process.put(:eli_prefill, path |> File.read!() |> String.trim_trailing())
            {:error, message} -> print_error(message, st)
          end
        after
          File.rm_rf(dir)
        end

      :error ->
        print_error("%edit: cannot create a temporary directory in #{System.tmp_dir!()}", st)
    end

    {:cont, s}
  end

  # A new directory only we can read. mkdir fails if the name exists (even as a
  # planted symlink), so nobody else can see or redirect what is written there.
  defp private_tmp_dir(0), do: :error

  defp private_tmp_dir(tries) do
    name = "eli-#{System.unique_integer([:positive])}-#{:rand.uniform(1_000_000_000)}"
    dir = Path.join(System.tmp_dir!(), name)

    case File.mkdir(dir) do
      :ok ->
        File.chmod!(dir, 0o700)
        {:ok, dir}

      {:error, _} ->
        private_tmp_dir(tries - 1)
    end
  end

  defp open_editor(path) do
    editor =
      Enum.find([System.get_env("VISUAL"), System.get_env("EDITOR")], &(&1 not in [nil, ""])) ||
        if(Eli.Terminal.windows?(), do: "notepad", else: "vi")

    case Shell.run(editor <> " " <> Shell.shell_quote(path)) do
      {:ok, 0} -> :ok
      {:ok, status} -> {:error, "#{editor} exited with status #{status}; nothing changed"}
      {:error, message} -> {:error, message}
    end
  end

  defp print_inputs(inputs, st) do
    inputs = Enum.sort(inputs)
    width = Enum.reduce(inputs, 1, fn {k, _}, w -> max(w, byte_size(Integer.to_string(k))) end)
    for {k, text} <- inputs, do: print_entry(String.pad_leading(Integer.to_string(k), width) <> ": ", text, st)
    :ok
  end

  # One history entry, highlighted, continuation lines lined up under the first.
  defp print_entry(label, text, st) do
    lines = if st.color?, do: Highlighter.render_lines(text, st.ansi), else: String.split(text, "\n")
    indent = String.duplicate(" ", Width.of(label) + 2)

    lines
    |> Enum.with_index()
    |> Enum.each(fn
      {line, 0} -> IO.puts(["  ", Style.paint(label, st.ansi[:info]), line])
      {line, _} -> IO.puts([indent, line])
    end)
  end

  defp print_whos(vars, st) do
    rows = for {name, value} <- vars, do: {name, type_name(value), value}
    nw = rows |> Enum.map(&Width.of(elem(&1, 0))) |> Enum.max() |> max(8)
    tw = rows |> Enum.map(&Width.of(elem(&1, 1))) |> Enum.max() |> max(4)
    room = max(Terminal.columns() - 1 - nw - tw - 4, 10)
    pad = fn text, w -> text <> String.duplicate(" ", max(w - Width.of(text), 0)) end

    IO.puts(Style.paint(pad.("Variable", nw) <> "  " <> pad.("Type", tw) <> "  Value", st.ansi[:info]))

    for {name, type, value} <- rows do
      text = inspect(value, limit: 10, printable_limit: 200, width: :infinity, pretty: false)
      short = Width.truncate(text, room)
      short = if short == text, do: text, else: Width.truncate(text, room - 3) <> "..."
      IO.puts(pad.(name, nw) <> "  " <> pad.(type, tw) <> "  " <> short)
    end

    :ok
  end

  defp type_name(v) when is_integer(v), do: "integer"
  defp type_name(v) when is_float(v), do: "float"
  defp type_name(v) when is_boolean(v), do: "boolean"
  defp type_name(nil), do: "nil"
  defp type_name(v) when is_atom(v), do: "atom"

  defp type_name(v) when is_binary(v) do
    if String.printable?(v),
      do: "string (#{String.length(v)})",
      else: "binary (#{byte_size(v)} bytes)"
  end

  defp type_name(v) when is_bitstring(v), do: "bitstring"

  defp type_name(v) when is_list(v) do
    case list_length(v, 0) do
      {:ok, n} -> "list (#{n})"
      :improper -> "improper list"
    end
  end

  defp type_name(%{__struct__: mod}) when is_atom(mod), do: "%" <> inspect(mod) <> "{}"
  defp type_name(v) when is_map(v), do: "map (#{map_size(v)})"
  defp type_name(v) when is_tuple(v), do: "tuple (#{tuple_size(v)})"
  defp type_name(v) when is_function(v), do: "function/#{:erlang.fun_info(v)[:arity]}"
  defp type_name(v) when is_pid(v), do: "pid"
  defp type_name(v) when is_port(v), do: "port"
  defp type_name(v) when is_reference(v), do: "reference"

  defp list_length([], n), do: {:ok, n}
  defp list_length([_ | rest], n), do: list_length(rest, n + 1)
  defp list_length(_tail, _n), do: :improper
end
