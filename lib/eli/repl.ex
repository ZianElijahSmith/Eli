defmodule Eli.Repl do
  @moduledoc false

  alias Eli.{Command, Editor, Evaluator, History, Runner, Settings, Style, Terminal}

  def run do
    case Terminal.open() do
      {:ok, tty} ->
        start(tty)

      {:error, reason} ->
        IO.puts(:stderr, "eli: cannot open /dev/tty (#{inspect(reason)}); a terminal is required")
        System.halt(1)
    end
  end

  defp start(tty) do
    setup_vm()
    Eli.Results.init()
    binding = Settings.initial_binding()
    settings = Settings.read(binding)

    session = %{
      tty: tty,
      binding: binding,
      env: Evaluator.new_env(),
      count: 0,
      history: History.load(settings.history_size)
    }

    banner(settings)
    Terminal.start()

    try do
      session |> load_init_files(settings) |> loop()
    after
      Terminal.stop()
      :file.close(tty)
    end

    :ok
  end

  defp setup_vm do
    :io.setopts(:standard_io, encoding: :unicode)
    color? = Style.color_default?()
    Application.put_env(:elixir, :ansi_enabled, color?)
    {:ok, _} = Application.ensure_all_started(:iex)
    if color?, do: IEx.configure(colors: [enabled: true])
    # Linked processes that crash must not take the shell down with them.
    Process.flag(:trap_exit, true)
    # IO.gets/1 and friends: see Eli.TTYIO.
    Process.group_leader(self(), Eli.TTYIO.start(Process.group_leader()))
  end

  defp banner(st) do
    IO.puts(
      Style.paint(
        "Eli #{Eli.version()} - Elixir #{System.version()} (OTP #{:erlang.system_info(:otp_release)}). " <>
          "%help for help, Ctrl-D to exit.",
        st.ansi[:info]
      )
    )
  end

  # -- the loop ---------------------------------------------------------------

  defp loop(s) do
    st = Settings.read(s.binding)
    n = s.count + 1
    prompt = Settings.expand_prompt(st.prompt, n)
    pw = String.length(prompt)

    cols = Terminal.columns()
    Process.put(:eli_cols, cols)

    ctx = %{
      tty: s.tty,
      cols: cols,
      history: s.history,
      prompt: Style.paint(prompt, st.ansi[:prompt_in]),
      cont: Style.paint(continuation(pw), st.ansi[:prompt_cont]),
      pw: pw,
      theme: st.ansi,
      color?: st.color?,
      incomplete?: &Command.incomplete?/1
    }

    case Editor.read(ctx) do
      :eof ->
        :ok

      :interrupt ->
        loop(s)

      {:ok, text} ->
        if String.trim(text) == "" do
          loop(s)
        else
          s = %{s | history: History.add(s.history, text, st.history_size)}
          result = Command.execute(text, s, st)
          drain_exits(st)

          case result do
            {:halt, _} -> :ok
            {:cont, s} -> loop(s)
          end
        end
    end
  end

  # "   ...: " - same width as the prompt
  defp continuation(width) when width >= 5, do: String.duplicate(" ", width - 5) <> "...: "
  defp continuation(width), do: String.slice("...: ", 5 - width, width)

  defp drain_exits(st) do
    receive do
      {:EXIT, pid, reason} when is_pid(pid) and reason != :normal ->
        IO.puts(
          Style.paint(
            "** (EXIT from #{inspect(pid)}) #{Exception.format_exit(reason)}",
            st.ansi[:error]
          )
        )

        drain_exits(st)

      {:EXIT, _, _} ->
        drain_exits(st)
    after
      0 -> :ok
    end
  end

  # -- init files ---------------------------------------------------------------

  # ~/.config/eli/init.exs and ./.eli.exs run in the session, so variables they set
  # (eli_colors, ...) and Mix.install calls are in effect from the first prompt.
  defp load_init_files(s, st) do
    [Path.join(config_home(), "eli/init.exs"), Path.expand(".eli.exs")]
    |> Enum.uniq()
    |> Enum.filter(&File.regular?/1)
    |> Enum.reduce(s, fn path, s ->
      code = File.read!(path)

      case Runner.run(fn -> Evaluator.eval(code, s.binding, s.env) end, s.tty) do
        {:ok, {:ok, _value, binding, env}} ->
          %{s | binding: binding, env: env}

        {:ok, {:error, message}} ->
          IO.puts(Style.paint("#{path}: #{String.trim_trailing(message)}", st.ansi[:error]))
          s

        other ->
          IO.puts(Style.paint("#{path}: #{inspect(other)}", st.ansi[:error]))
          s
      end
    end)
  end

  defp config_home do
    case System.get_env("XDG_CONFIG_HOME") do
      dir when dir not in [nil, ""] -> dir
      _ -> Path.join(System.user_home() || System.tmp_dir!(), ".config")
    end
  end
end
