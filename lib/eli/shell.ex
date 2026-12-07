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

  @doc """
  If `cmd` is just `cd` with at most one plain (or quoted) directory, returns
  `{:cd, dir}`: that changes the directory of the whole session. Anything more
  (`cd /tmp && make`) is `:no` and runs in a shell like any other command.
  """
  def plain_cd(cmd) do
    case Regex.run(~r/\Acd(?:[ \t]+(.*?))?[ \t]*\z/s, String.trim(cmd)) do
      [_] -> {:cd, ""}
      [_, arg] -> plain_dir(arg)
      nil -> :no
    end
  end

  defp plain_dir(arg) do
    cond do
      m = Regex.run(~r/\A"([^"$`\\]*)"\z/, arg) -> {:cd, Enum.at(m, 1)}
      m = Regex.run(~r/\A'([^']*)'\z/, arg) -> {:cd, Enum.at(m, 1)}
      Regex.match?(~r/[\s;&|<>()$`\\"'*?\[\]{}#]/, arg) -> :no
      true -> {:cd, arg}
    end
  end

  @doc """
  Changes the working directory of the whole session: `cd`, `cd DIR`,
  `cd ~/x`, `cd -` (back to the previous one). Keeps `PWD` and `OLDPWD` up to
  date for child programs. Returns `{:ok, new_dir}` or `{:error, message}`.
  """
  def change_dir(arg) do
    old = File.cwd!()

    target =
      case String.trim(arg) do
        "" -> {:ok, System.user_home() || "/"}
        "-" -> previous_dir()
        path -> {:ok, Path.expand(path)}
      end

    with {:ok, dir} <- target,
         :ok <- cd(dir) do
      new = File.cwd!()
      System.put_env("OLDPWD", old)
      System.put_env("PWD", new)
      {:ok, new}
    end
  end

  defp previous_dir do
    case System.get_env("OLDPWD") do
      dir when dir not in [nil, ""] -> {:ok, dir}
      _ -> {:error, "cd: OLDPWD not set"}
    end
  end

  defp cd(dir) do
    case File.cd(dir) do
      :ok -> :ok
      {:error, reason} -> {:error, "cd: #{dir}: #{:file.format_error(reason)}"}
    end
  end

  @doc "Quotes `text` for `sh` (single quotes)."
  def shell_quote(text), do: "'" <> String.replace(text, "'", ~S('\'')) <> "'"
end
