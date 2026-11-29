defmodule Eli.Shell do
  @moduledoc """
  Shell escapes. Commands run with `sh -c` (override with `ELI_SHELL`), which
  exists on every Linux and BSD.
  """

  def executable, do: System.get_env("ELI_SHELL") || "sh"

  @doc """
  Runs `cmd` attached to the terminal (so `less`, `vim`, `top`, ... work).
  Returns `{:ok, exit_status}` or `{:error, message}`.
  """
  def run(cmd) do
    script = ~S|T="${ELI_TTY:-/dev/tty}"; exec 0<"$T" 1>"$T" 2>&1; | <> cmd
    {_, status} = Eli.Terminal.cooked(fn -> System.cmd(executable(), ["-c", script]) end)
    {:ok, status}
  rescue
    e -> {:error, Exception.message(e)}
  end

  @doc "Runs `cmd` and captures stdout+stderr as a list of lines."
  def capture(cmd) do
    {out, status} =
      System.cmd(executable(), ["-c", "exec 0</dev/null; " <> cmd], stderr_to_stdout: true)

    lines =
      case String.trim_trailing(out, "\n") do
        "" -> []
        text -> String.split(text, "\n")
      end

    {:ok, lines, status}
  rescue
    e -> {:error, Exception.message(e)}
  end

  @doc "Changes the working directory of the whole session (`cd`, `cd ~/x`, `cd -` is not supported)."
  def change_dir(arg) do
    dir =
      case String.trim(arg) do
        "" -> System.user_home() || "/"
        path -> Path.expand(path)
      end

    case File.cd(dir) do
      :ok -> {:ok, dir}
      {:error, reason} -> {:error, "cd: #{dir}: #{:file.format_error(reason)}"}
    end
  end
end
