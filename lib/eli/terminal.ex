defmodule Eli.Terminal do
  @moduledoc """
  Raw terminal handling through `stty` (POSIX, so it works on Linux and OpenBSD)
  and the terminal device.

  Eli keeps the terminal in "raw" mode for the whole session (no echo, no line
  buffering, Ctrl-C arrives as a byte; output processing stays on so `\\n` still
  works) and only switches back to the normal mode while an interactive `!command`
  runs. `Eli.Input` reads the keys.

  The BEAM starts `System.cmd` children in a new session, where `/dev/tty` does not
  exist. The launcher therefore records the real terminal path (`tty`) in
  `ELI_TTY` and everything here addresses the terminal through it.

  The terminal size is cached and refreshed on SIGWINCH (window resized; OTP 26+)
  and before every prompt. SIGHUP (terminal closed) ends the session.

  On Windows there is no `stty`, `/dev/tty` or SIGWINCH. There the VM's own
  terminal driver does the work: `shell:start_interactive({noshell, raw})`
  (OTP 26+) switches the console to raw input with VT escape sequences, keys are
  read through the group leader (see `Eli.Input`), the size comes from
  `:io.rows/1` and `:io.columns/1`, and a small process polls the size to notice
  resizes. The launcher (`bin/eli_launcher.ps1`) turns off the console's own Ctrl-C
  handling so Ctrl-C arrives as the byte 3, as it does on Unix.
  """

  # `min 0 time 1`: a read returns as soon as there is a byte, or after 0.1 s
  # with nothing (see Eli.Input).
  @raw "-icanon -echo -isig -iexten -icrnl -ixon min 0 time 1"
  @table :eli_terminal

  @doc "True on Windows, where the console is driven through the VM (see the moduledoc)."
  def windows?, do: match?({:win32, _}, :os.type())

  @doc "Path of the terminal device (`ELI_TTY`, set by the launcher; `/dev/tty` otherwise)."
  def path do
    if windows?(), do: "CON", else: System.get_env("ELI_TTY") || "/dev/tty"
  end

  @doc """
  Puts the terminal in raw mode with bracketed paste on and remembers how to undo
  it. Resize and hang-up signals are reported to `owner` (`:eli_winch`) or end the
  VM.
  """
  def start(owner \\ self())

  def start(owner) do
    if windows?(), do: start_windows(owner), else: start_unix(owner)
  end

  defp start_windows(owner) do
    table()
    :ets.insert(@table, {:gl, Process.group_leader()})
    _ = :shell.start_interactive({:noshell, :raw})
    refresh_size()
    __MODULE__.Resize.start(owner)
    IO.write("\e[?2004h")
    :ok
  end

  defp start_unix(owner) do
    table()
    {out, _} = stty(~S|-g <"$T"; stty | <> @raw <> ~S| <"$T"|)
    saved = out |> String.split("\n", trim: true) |> List.first()

    saved =
      if is_binary(saved) and String.contains?(saved, ":") and not String.contains?(saved, " "),
        do: saved

    :ets.insert(@table, {:saved, saved})
    refresh_size()
    __MODULE__.Signals.install(owner)
    IO.write("\e[?2004h")
    :ok
  end

  @doc "Restores the terminal settings from before `start/1`."
  def stop do
    IO.write("\e[?2004l")

    if windows?() do
      try do
        :shell.start_interactive({:noshell, :cooked})
      catch
        _, _ -> :ok
      end
    else
      restore()
    end
  end

  @doc "Tells `cooked/1` which `Eli.Input` reader to pause."
  def set_input(pid) do
    table()
    :ets.insert(@table, {:input, pid})
    :ok
  end

  @doc """
  Runs `fun` with the terminal in its normal mode and the input reader paused,
  so an interactive child program (`!vim`, `!less`, ...) has the terminal to
  itself.
  """
  def cooked(fun) do
    if windows?(), do: fun.(), else: cooked_unix(fun)
  end

  defp cooked_unix(fun) do
    input = lookup(:input)
    Eli.Input.pause(input)
    IO.write("\e[?2004l")
    restore()

    try do
      fun.()
    after
      stty(@raw <> ~S| <"$T"|)
      IO.write("\e[?2004h")
      Eli.Input.resume(input)
    end
  end

  @doc "`{rows, columns}` of the terminal (cached; see `refresh_size/0`)."
  def size do
    case lookup(:size) do
      nil -> refresh_size()
      size -> size
    end
  end

  @doc "Number of columns of the terminal."
  def columns, do: size() |> elem(1)

  @doc "Number of rows of the terminal."
  def rows, do: size() |> elem(0)

  @doc "Asks the terminal for its size again and caches it."
  def refresh_size do
    size =
      case query_size() do
        {:ok, size} -> size
        :error -> {env_int("LINES", 24), env_int("COLUMNS", 80)}
      end

    if :ets.whereis(@table) != :undefined, do: :ets.insert(@table, {:size, size})
    size
  end

  @doc false
  # `{:ok, {rows, cols}}` straight from the terminal, or `:error`.
  def query_size do
    if windows?(), do: query_size_windows(), else: query_size_unix()
  end

  defp query_size_unix do
    {out, _} = stty(~S|size <"$T"|)

    with [r, c] <- String.split(out),
         {rows, ""} when rows > 0 <- Integer.parse(r),
         {cols, ""} when cols > 0 <- Integer.parse(c) do
      {:ok, {rows, cols}}
    else
      _ -> :error
    end
  end

  defp query_size_windows do
    gl = lookup(:gl) || Process.group_leader()

    with {:ok, rows} when rows > 0 <- :io.rows(gl),
         {:ok, cols} when cols > 0 <- :io.columns(gl) do
      {:ok, {rows, cols}}
    else
      _ -> :error
    end
  catch
    _, _ -> :error
  end

  defp restore do
    case lookup(:saved) do
      nil -> stty(~S|sane <"$T"|)
      saved -> stty("'" <> saved <> ~S|' <"$T"|)
    end
  end

  defp table do
    if :ets.whereis(@table) == :undefined,
      do: :ets.new(@table, [:named_table, :public, :set, read_concurrency: true])

    :ok
  end

  defp lookup(key) do
    case :ets.whereis(@table) != :undefined and :ets.lookup(@table, key) do
      [{^key, value}] -> value
      _ -> nil
    end
  end

  defp stty(args) do
    System.cmd("sh", ["-c", ~S|T="${ELI_TTY:-/dev/tty}"; stty | <> args], stderr_to_stdout: true)
  end

  defp env_int(name, default) do
    case Integer.parse(System.get_env(name) || "") do
      {n, _} when n > 0 -> n
      _ -> default
    end
  end

  defmodule Resize do
    @moduledoc false
    # Windows has no SIGWINCH: poll the console size and send `:eli_winch` to the
    # shell when it changes. A size query is a message round trip to the VM's
    # terminal driver, so four a second costs next to nothing.
    @every 250

    def start(owner) do
      gl = Process.group_leader()

      spawn_link(fn ->
        Process.group_leader(self(), gl)
        loop(owner, Eli.Terminal.size())
      end)
    end

    defp loop(owner, last) do
      Process.sleep(@every)

      case Eli.Terminal.query_size() do
        {:ok, ^last} ->
          loop(owner, last)

        {:ok, size} ->
          send(owner, :eli_winch)
          loop(owner, size)

        :error ->
          loop(owner, last)
      end
    end
  end

  defmodule Signals do
    @moduledoc false
    # A handler on the VM's signal server: SIGWINCH -> `:eli_winch` to the shell,
    # SIGHUP (the terminal went away) -> end the VM.
    @behaviour :gen_event

    def install(owner) do
      handled = for sig <- [:sigwinch, :sighup], set_signal(sig), do: sig
      if handled != [], do: :gen_event.add_handler(:erl_signal_server, __MODULE__, owner)
      :ok
    catch
      _, _ -> :ok
    end

    # Older VMs do not know every signal name.
    defp set_signal(sig) do
      :os.set_signal(sig, :handle) == :ok
    catch
      _, _ -> false
    end

    @impl true
    def init(owner), do: {:ok, owner}

    @impl true
    def handle_event(:sigwinch, owner) do
      send(owner, :eli_winch)
      {:ok, owner}
    end

    def handle_event(:sighup, _owner), do: System.halt(129)
    def handle_event(_signal, owner), do: {:ok, owner}

    @impl true
    def handle_call(_request, owner), do: {:ok, :ok, owner}

    @impl true
    def handle_info(_msg, owner), do: {:ok, owner}
  end
end
