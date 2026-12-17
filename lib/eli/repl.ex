defmodule Eli.Repl do
  @moduledoc false

  alias Eli.{Command, Editor, Evaluator, History, Input, Plain, Runner, Settings, Style, Terminal, TTYIO, Width}

  def run do
    setup_vm()
    Eli.Results.init()
    binding = Settings.initial_binding()
    settings = Settings.read(binding)

    session = %{
      binding: binding,
      env: Evaluator.new_env(),
      count: 0,
      inputs: %{},
      history: History.load(settings.history_size)
    }

    Terminal.start(self())

    case Input.start(Terminal.path(), self()) do
      {:ok, input} ->
        Terminal.set_input(input)
        banner(settings)

        try do
          session |> load_init_files(settings) |> loop()
        after
          Input.stop(input)
          Terminal.stop()
        end

        :ok

      {:error, reason} ->
        Terminal.stop()
        IO.puts(:stderr, "eli: cannot open #{Terminal.path()} (#{inspect(reason)}); a terminal is required")
        System.halt(1)
    end
  end

  defp setup_vm do
    :io.setopts(:standard_io, encoding: :unicode)
    color? = Style.color_default?()
    Application.put_env(:elixir, :ansi_enabled, color?)
    {:ok, _} = Application.ensure_all_started(:iex)
    if color?, do: IEx.configure(colors: [enabled: true])
    # Linked processes (the terminal reader, the IO server) must not take the
    # shell down with them if they crash.
    Process.flag(:trap_exit, true)

    # Windows: everything goes through Eli.ConsoleIO, which turns \n into \r\n.
    if Terminal.windows?() do
      Process.group_leader(self(), Eli.ConsoleIO.start(Process.group_leader()))
    end

    # The evaluator's group leader: IO.gets/1 and friends (see Eli.TTYIO).
    io = TTYIO.start(Process.group_leader())
    Process.put(:eli_ttyio, io)
    redirect_logger(io)
  end

  # Log messages (a crash report from a GenServer started at the prompt, say)
  # normally go straight to the terminal and would land in the middle of the
  # line being typed. Sent through Eli.TTYIO they are printed above it.
  defp redirect_logger(io) do
    with {:ok, %{module: :logger_std_h, config: %{type: :standard_io}} = cfg} <-
           :logger.get_handler_config(:default),
         :ok <- :logger.remove_handler(:default) do
      cfg = Map.drop(cfg, [:id, :module])

      case :logger.add_handler(:default, :logger_std_h, put_in(cfg, [:config, :type], {:device, io})) do
        :ok -> :ok
        _ -> :logger.add_handler(:default, :logger_std_h, cfg)
      end
    else
      # Elixir before 1.15 logs through its own console backend.
      _ -> if Version.match?(System.version(), "< 1.15.0"), do: apply(Logger, :configure_backend, [:console, [device: io]])
    end
  catch
    _, _ -> :ok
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
    pw = Width.of(prompt)
    Terminal.refresh_size()

    ctx = %{
      history: s.history,
      prompt: Style.paint(prompt, st.ansi[:prompt_in]),
      cont: Style.paint(continuation(pw), st.ansi[:prompt_cont]),
      pw: pw,
      theme: st.ansi,
      color?: st.color?,
      incomplete?: &Command.incomplete?/1,
      plain: if(st.plain_symbols?, do: &Plain.code/1, else: & &1),
      binding: s.binding,
      env: s.env,
      io: Process.get(:eli_ttyio),
      on_message: &background_message/1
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
          drain_messages(st)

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

  # Something happened while the prompt was showing: the editor prints the
  # returned text above the input line.
  defp background_message({:DOWN, _, :process, _, _} = msg) do
    case Runner.down(msg) do
      {:worker, pid, reason} -> Command.crash_message(pid, reason)
      :other -> nil
    end
  end

  defp background_message({:EXIT, pid, reason}) when reason not in [:normal, :shutdown],
    do: "** (EXIT from #{inspect(pid)}) #{Exception.format_exit(reason)}"

  defp background_message(_other), do: nil

  # Messages that came in while a command ran (the evaluator's own deaths are
  # reported by the command itself).
  defp drain_messages(st) do
    receive do
      msg when elem(msg, 0) in [:DOWN, :EXIT] ->
        if text = background_message(msg), do: IO.puts(Style.paint(text, st.ansi[:error]))
        drain_messages(st)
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

      case Runner.run(fn -> Evaluator.eval(code, s.binding, s.env, file: path) end) do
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
