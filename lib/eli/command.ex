defmodule Eli.Command do
  @moduledoc """
  Classifies and runs one submitted input:

    * `!cmd`        - shell command (terminal attached)
    * `x = !cmd`    - shell command, output lines bound to `x`
    * `%name args`  - magic command (`%help` lists them)
    * anything else - Elixir code

  A trailing `;` runs code without printing the result (like IPython).
  """

  alias Eli.{Evaluator, Results, Runner, Settings, Shell, Style}

  @help """
  Eli - an IPython-style shell for Elixir

    expr;              run without printing the result
    !cmd               run a shell command (attached to the terminal)
    x = !cmd           capture the output lines of a command in x
    !echo \#{x}         Elixir interpolation works inside shell commands
    %cd DIR  %pwd  %time EXPR  %who  %reset  %settings  %help  %exit

    h Enum.map         documentation; every IEx helper works (h i t b exports c r ...)
    ans()  out(3)      last result / result of input 3 (the number in Out[3])
    sh("ls")           run a command and get its output as a list of lines
    Mix.install([...]) use Hex packages (once per session; or start with eli -d NAME)

  Keys
    Enter              run if the code is complete, otherwise start a new line
    Alt-Enter, Ctrl-J  always start a new line
    Up / Down          walk through the lines of multi-line input, then history
                       (text typed before pressing Up filters history by prefix)
    Ctrl-A/E, Home/End line start / end        Ctrl-Left/Right  word left / right
    Ctrl-K / Ctrl-U    delete to end / start of line        Ctrl-W  delete word
    Ctrl-L  clear screen     Ctrl-C  discard input     Ctrl-D  exit (on empty input)

  Settings are plain variables (see %settings): eli_colors, eli_color, eli_prompt,
  eli_out_prompt, eli_history_size, eli_inspect. Put them in ~/.config/eli/init.exs
  to keep them.
  """

  # What IEx helpers such as h/1 return to say "there is nothing to print".
  @dont_display :"do not show this result in output"

  @type parsed ::
          :code
          | {:shell, String.t()}
          | {:capture, String.t(), String.t()}
          | {:magic, String.t(), String.t()}

  @spec parse(String.t()) :: parsed
  def parse(text) do
    t = String.trim(text)

    cond do
      t in ["exit", "quit"] ->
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
    s = %{s | count: n}

    case parse(code) do
      {:magic, name, arg} -> magic(name, arg, n, s, st)
      {:shell, cmd} -> shell(cmd, s, st)
      {:capture, var, cmd} -> capture(var, cmd, n, s, st)
      :code -> run_code(code, n, s, st, false)
    end
  end

  # -- code --------------------------------------------------------------------

  defp run_code(code, n, s, st, time?) do
    {quiet?, code} = strip_semicolon(code)

    {us, outcome} =
      :timer.tc(fn -> Runner.run(fn -> Evaluator.eval(code, s.binding, s.env) end, s.tty) end)

    s =
      case outcome do
        {:ok, {:ok, value, binding, env}} ->
          Results.put(n, value)
          unless quiet? or value == @dont_display, do: print_out(n, value, st)
          %{s | binding: binding, env: env}

        {:ok, {:error, message}} ->
          print_error(message, st)
          s

        :interrupted ->
          print_error("KeyboardInterrupt", st)
          s

        {:crashed, reason} ->
          print_error("** (EXIT) " <> Exception.format_exit(reason), st)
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

  defp print_out(n, value, st) do
    prompt = Settings.expand_prompt(st.out_prompt, n)
    IO.puts([Style.paint(prompt, st.ansi[:prompt_out]), Evaluator.inspect_value(value, st)])
  end

  defp print_error(message, st),
    do: IO.puts(Style.paint(String.trim_trailing(message), st.ansi[:error]))

  defp info(text, st), do: IO.puts(Style.paint(text, st.ansi[:info]))

  defp format_time(us) when us < 1_000, do: "#{us} µs"
  defp format_time(us) when us < 1_000_000, do: "#{Float.round(us / 1_000, 2)} ms"
  defp format_time(us), do: "#{Float.round(us / 1_000_000, 3)} s"

  # -- shell -------------------------------------------------------------------

  defp shell(cmd, s, st) do
    with {:ok, cmd} <- interpolate(cmd, s) do
      case Regex.run(~r/\Acd(?:\s+(.*))?\z/s, cmd) do
        [_ | arg] -> change_dir(List.first(arg) || "", st)
        nil -> run_shell(cmd, st)
      end
    else
      {:error, message} -> print_error(message, st)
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
    with {:ok, cmd} <- interpolate(cmd, s),
         {:ok, {:ok, lines, _status}} <- run_capture(cmd, s) do
      Results.put(n, lines)
      print_out(n, lines, st)
      {:cont, %{s | binding: Keyword.put(s.binding, String.to_atom(var), lines)}}
    else
      :interrupted ->
        print_error("KeyboardInterrupt", st)
        {:cont, s}

      {:error, message} ->
        print_error(message, st)
        {:cont, s}

      {:ok, {:error, message}} ->
        print_error(message, st)
        {:cont, s}
    end
  end

  defp run_capture(cmd, s) do
    case Runner.run(fn -> Shell.capture(cmd) end, s.tty) do
      :interrupted -> :interrupted
      {:crashed, reason} -> {:error, Exception.format_exit(reason)}
      ok -> ok
    end
  end

  # Elixir interpolation inside shell commands: !echo #{name}
  defp interpolate(cmd, s) do
    if String.contains?(cmd, "\#{") do
      body = cmd |> String.replace("\\", "\\\\") |> String.replace("\"\"\"", "\\\"\\\"\\\"")

      case Evaluator.eval("\"\"\"\n" <> body <> "\n\"\"\"", s.binding, s.env) do
        {:ok, value, _, _} -> {:ok, String.replace_suffix(value, "\n", "")}
        {:error, message} -> {:error, message}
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
    change_dir(arg, st)
    {:cont, s}
  end

  defp magic("pwd", _arg, _n, s, _st) do
    IO.puts(File.cwd!())
    {:cont, s}
  end

  defp magic("time", "", _n, s, st) do
    print_error("usage: %time EXPRESSION", st)
    {:cont, s}
  end

  defp magic("time", expr, n, s, st), do: run_code(expr, n, s, st, true)

  defp magic("who", _arg, _n, s, _st) do
    names =
      s.binding
      |> Keyword.keys()
      |> Enum.map(&Atom.to_string/1)
      |> Enum.reject(&String.starts_with?(&1, "eli_"))
      |> Enum.sort()

    IO.puts(if names == [], do: "Interactive namespace is empty.", else: Enum.join(names, "  "))
    {:cont, s}
  end

  defp magic("reset", _arg, _n, s, st) do
    keep = Enum.filter(s.binding, fn {k, _} -> String.starts_with?(Atom.to_string(k), "eli_") end)
    Results.clear()
    info("Variables cleared (settings kept).", st)
    {:cont, %{s | binding: keep, env: Evaluator.new_env()}}
  end

  defp magic("settings", _arg, _n, s, st) do
    for {key, value} <- s.binding, String.starts_with?(Atom.to_string(key), "eli_") do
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
    print_error("unknown magic %#{other} (try %help)", st)
    {:cont, s}
  end
end
