defmodule Eli.Terminal do
  @moduledoc """
  Raw terminal handling through `stty` (POSIX, so it works on Linux and OpenBSD)
  and the terminal device.

  Eli keeps the terminal in "raw" mode for the whole session (no echo, no line
  buffering, Ctrl-C arrives as a byte; output processing stays on so `\\n` still
  works) and only switches back to the normal mode while an interactive `!command`
  runs.

  The BEAM starts `System.cmd` children in a new session, where `/dev/tty` does not
  exist. The launcher therefore records the real terminal path (`tty`) in
  `ELI_TTY` and everything here addresses the terminal through it.
  """

  # `min 0 time 0` makes read(2) non-blocking: `:file.read/2` on a raw file keeps
  # reading until it has N bytes or hits EOF, so a blocking read would not return
  # on a single key press. Instead `read/1` polls.
  @raw "-icanon -echo -isig -icrnl -ixon min 0 time 0"
  @poll_ms 8

  @doc "Path of the terminal device (`ELI_TTY`, set by the launcher; `/dev/tty` otherwise)."
  def path, do: System.get_env("ELI_TTY") || "/dev/tty"

  @doc "Opens the terminal for raw reading."
  def open, do: :file.open(String.to_charlist(path()), [:read, :raw, :binary])

  @doc "Reads whatever bytes are pending without waiting: `{:ok, binary}`, `:eof` (nothing) or `{:error, reason}`."
  def poll(tty), do: :file.read(tty, 4096)

  @doc "Waits for input and returns whatever bytes are available: `{:ok, binary}` or `{:error, reason}`."
  def read(tty) do
    case poll(tty) do
      {:ok, data} ->
        {:ok, data}

      :eof ->
        Process.sleep(@poll_ms)
        read(tty)

      {:error, _} = error ->
        error
    end
  end

  @doc "Puts the terminal in raw mode with bracketed paste on and remembers how to undo it."
  def start do
    {out, _} = stty(~S|-g <"$T"; stty | <> @raw <> ~S| <"$T"|)
    saved = out |> String.split("\n", trim: true) |> List.first()

    saved =
      if is_binary(saved) and String.contains?(saved, ":") and not String.contains?(saved, " "),
        do: saved

    Process.put(:eli_tty_saved, saved)
    IO.write("\e[?2004h")
    :ok
  end

  @doc "Restores the terminal settings from before `start/0`."
  def stop do
    IO.write("\e[?2004l")
    restore()
  end

  @doc "Runs `fun` with the terminal in its normal mode (for interactive child programs)."
  def cooked(fun) do
    IO.write("\e[?2004l")
    restore()

    try do
      fun.()
    after
      stty(@raw <> ~S| <"$T"|)
      IO.write("\e[?2004h")
    end
  end

  @doc "Number of columns of the terminal."
  def columns do
    {out, _} = stty(~S|size <"$T"|)

    with [_rows, cols] <- String.split(out),
         {n, ""} when n > 0 <- Integer.parse(cols) do
      n
    else
      _ -> env_columns()
    end
  end

  defp restore do
    case Process.get(:eli_tty_saved) do
      nil -> stty(~S|sane <"$T"|)
      saved -> stty("'" <> saved <> ~S|' <"$T"|)
    end
  end

  defp stty(args) do
    System.cmd("sh", ["-c", ~S|T="${ELI_TTY:-/dev/tty}"; stty | <> args], stderr_to_stdout: true)
  end

  defp env_columns do
    case Integer.parse(System.get_env("COLUMNS") || "") do
      {n, _} when n > 0 -> n
      _ -> 80
    end
  end
end
