defmodule Eli.Shell do
  @moduledoc """
  Shell escapes. Commands run with `sh -c` (override with `ELI_SHELL`), which
  exists on every Linux and BSD.

  On Windows they run with `cmd.exe` (or `ELI_SHELL`: `powershell`, `pwsh`, or
  any shell that takes `-c COMMAND`, such as Git Bash's `bash`). The output is
  shown as it arrives, Ctrl-C stops the command (and everything it started),
  and commands get no keyboard input: interactive programs (`!python`,
  `!vim`, ...) are not supported there.
  """

  alias Eli.Terminal

  def executable do
    System.get_env("ELI_SHELL") || if(Terminal.windows?(), do: "cmd.exe", else: "sh")
  end

  @doc """
  Runs `cmd` attached to the terminal (so `less`, `vim`, `top`, ... work).
  Returns `{:ok, exit_status}` or `{:error, message}`.
  """
  def run(cmd) do
    if Terminal.windows?() do
      run_windows(cmd)
    else
      script = ~S|T="${ELI_TTY:-/dev/tty}"; exec 0<"$T" 1>"$T" 2>&1; | <> cmd
      {_, status} = Terminal.cooked(fn -> System.cmd(executable(), ["-c", script]) end)
      {:ok, status}
    end
  rescue
    e -> {:error, Exception.message(e)}
  end

  @doc "Runs `cmd` and captures stdout+stderr as a list of lines."
  def capture(cmd) do
    {out, status} =
      if Terminal.windows?() do
        capture_windows(cmd)
      else
        System.cmd(executable(), ["-c", "exec 0</dev/null; " <> cmd], stderr_to_stdout: true)
      end

    lines =
      case String.trim_trailing(out, "\n") do
        "" -> []
        text -> String.split(text, "\n")
      end

    {:ok, lines, status}
  rescue
    e -> {:error, Exception.message(e)}
  end

  # -- Windows -------------------------------------------------------------------

  defp run_windows(cmd) do
    port = open_windows(cmd)
    stream(port, "")
  end

  # Prints output as it comes. Ctrl-C (the byte 3 from Eli.Input, which sends
  # keys to this process) stops the command; other keys typed meanwhile are kept
  # for the next prompt.
  defp stream(port, pending) do
    receive do
      {^port, {:data, data}} ->
        {text, pending} = decode(pending <> data)
        IO.write(text)
        stream(port, pending)

      {^port, {:exit_status, status}} ->
        IO.write(flush(pending))
        {:ok, status}

      {:eli_input, data} ->
        case :binary.split(data, <<3>>) do
          [_no_ctrl_c] ->
            typeahead(data)
            stream(port, pending)

          [before, _after] ->
            typeahead(before)
            kill_tree(port)
            IO.write(flush(pending) <> "^C\n")
            wait_exit(port)
            {:ok, 130}
        end
    end
  end

  defp typeahead(""), do: :ok
  defp typeahead(bytes), do: Process.put(:eli_typeahead, (Process.get(:eli_typeahead) || "") <> bytes)

  defp wait_exit(port) do
    receive do
      {^port, {:exit_status, _}} -> :ok
      {^port, {:data, _}} -> wait_exit(port)
    after
      3_000 ->
        try do
          Port.close(port)
        catch
          _, _ -> :ok
        end
    end
  end

  # Closing a port does not end the program on Windows, and cmd.exe's children
  # would outlive it anyway: end the whole process tree.
  defp kill_tree(port) do
    case Port.info(port, :os_pid) do
      {:os_pid, pid} ->
        System.cmd("taskkill", ["/PID", Integer.to_string(pid), "/T", "/F"], stderr_to_stdout: true)

      _ ->
        :ok
    end
  rescue
    _ -> :ok
  end

  defp capture_windows(cmd) do
    port = open_windows(cmd)
    collect(port, [])
  end

  defp collect(port, acc) do
    receive do
      {^port, {:data, data}} ->
        collect(port, [acc | data])

      {^port, {:exit_status, status}} ->
        out = acc |> IO.iodata_to_binary() |> to_utf8() |> String.replace("\r\n", "\n")
        {out, status}
    end
  end

  defp open_windows(cmd) do
    shell = executable()
    opts = [:binary, :exit_status, :stderr_to_stdout, :hide, :use_stdio]

    case shell |> Path.basename() |> String.downcase() |> Path.rootname() do
      "cmd" ->
        # /s: everything between the outer quotes is the command, verbatim.
        line = ~s|"#{find!(shell)}" /d /s /c "#{cmd}"|
        Port.open({:spawn, line}, opts)

      name when name in ["powershell", "pwsh"] ->
        # -EncodedCommand (UTF-16LE, base64) sidesteps all quoting.
        encoded = cmd |> :unicode.characters_to_binary(:utf8, {:utf16, :little}) |> Base.encode64()
        args = ["-NoProfile", "-NonInteractive", "-EncodedCommand", encoded]
        Port.open({:spawn_executable, find!(shell)}, [{:args, args} | opts])

      _ ->
        Port.open({:spawn_executable, find!(shell)}, [{:args, ["-c", cmd]} | opts])
    end
  end

  defp find!(shell) do
    System.find_executable(shell) || raise "#{shell}: not found (check ELI_SHELL and PATH)"
  end

  # Programs write UTF-8 or the console's legacy code page. Valid UTF-8 is kept;
  # anything else is read as Latin-1 so it is never lost or crashes the shell.
  # A UTF-8 character split across two chunks is held back for the next one.
  defp decode(bin) do
    {complete, rest} = split_incomplete(bin)
    {to_utf8(complete), rest}
  end

  defp flush(""), do: ""
  defp flush(pending), do: to_utf8(pending)

  defp to_utf8(bin) do
    if String.valid?(bin), do: bin, else: :unicode.characters_to_binary(bin, :latin1)
  end

  defp split_incomplete(bin) do
    size = byte_size(bin)

    cut =
      Enum.find(1..min(3, size)//1, fn k ->
        <<b>> = binary_part(bin, size - k, 1)
        needed = cond do
          b >= 0xF0 and b <= 0xF4 -> 4
          b >= 0xE0 and b <= 0xEF -> 3
          b >= 0xC2 and b <= 0xDF -> 2
          true -> nil
        end

        needed != nil and needed > k
      end)

    case cut do
      nil -> {bin, ""}
      k -> {binary_part(bin, 0, size - k), binary_part(bin, size - k, k)}
    end
  end

  # -- cd --------------------------------------------------------------------------

  @doc """
  If `cmd` is just `cd` with at most one plain (or quoted) directory, returns
  `{:cd, dir}`: that changes the directory of the whole session. Anything more
  (`cd /tmp && make`) is `:no` and runs in a shell like any other command.
  On Windows `cd /d DIR`, `chdir DIR` and backslashes in DIR are accepted too.
  """
  def plain_cd(cmd) do
    if Terminal.windows?(), do: plain_cd_windows(cmd), else: plain_cd_unix(cmd)
  end

  defp plain_cd_unix(cmd) do
    case Regex.run(~r/\Acd(?:[ \t]+(.*?))?[ \t]*\z/s, String.trim(cmd)) do
      [_] -> {:cd, ""}
      [_, arg] -> plain_dir(arg)
      nil -> :no
    end
  end

  defp plain_cd_windows(cmd) do
    case Regex.run(~r/\A(?:cd|chdir)(?:[ \t]+(?:\/d[ \t]+)?(.*?))?[ \t]*\z/is, String.trim(cmd)) do
      [_] -> {:cd, ""}
      [_, ""] -> {:cd, ""}
      [_, arg] -> plain_dir_windows(arg)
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

  defp plain_dir_windows(arg) do
    cond do
      m = Regex.run(~r/\A"([^"%^&|<>$`]*)"\z/, arg) -> {:cd, Enum.at(m, 1)}
      Regex.match?(~r/[\s;&|<>()"'*?%^!$`]/, arg) -> :no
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

  @doc "Quotes `text` for the shell (`sh`: single quotes; Windows: double quotes)."
  def shell_quote(text) do
    if Terminal.windows?(),
      do: ~s|"| <> String.replace(text, ~s|"|, "") <> ~s|"|,
      else: "'" <> String.replace(text, "'", ~S('\'')) <> "'"
  end
end
