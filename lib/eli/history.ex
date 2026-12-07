defmodule Eli.History do
  @moduledoc """
  Persistent command history, newest entry first.

  Stored one entry per line in `$ELI_HISTORY`, or
  `${XDG_DATA_HOME:-~/.local/share}/eli/history`. Newlines and backslashes inside
  an entry are escaped, so multi-line programs round-trip.
  """

  def path do
    System.get_env("ELI_HISTORY") ||
      Path.join([data_home(), "eli", "history"])
  end

  defp data_home do
    case System.get_env("XDG_DATA_HOME") do
      dir when dir not in [nil, ""] -> dir
      _ -> Path.join(System.user_home() || System.tmp_dir!(), ".local/share")
    end
  end

  @doc "Loads at most `max` entries, newest first."
  def load(max) do
    case File.read(path()) do
      {:ok, data} ->
        lines = String.split(data, "\n", trim: true)
        entries = lines |> Enum.map(&decode/1) |> Enum.reverse()
        if length(lines) > max * 2, do: rewrite(Enum.take(entries, max))
        Enum.take(entries, max)

      {:error, _} ->
        []
    end
  end

  @doc """
  Adds `text` to the front of `entries` and appends it to the history file.

  Input that starts with a single space is private and not kept anywhere (like
  `HISTCONTROL=ignorespace` in bash): type ` token = "..."` to keep a secret
  out of the history file.
  """
  def add(entries, text, max) do
    cond do
      private?(text) ->
        entries

      List.first(entries) == text ->
        entries

      true ->
        persist(text)
        Enum.take([text | entries], max)
    end
  end

  @doc "Does `text` start with exactly one space (so it stays out of the history)?"
  def private?(text), do: Regex.match?(~r/\A [^\s]/, text)

  def encode(text) do
    text |> String.replace("\\", "\\\\") |> String.replace("\n", "\\n")
  end

  def decode(line), do: decode(line, "")

  defp decode("", acc), do: acc
  defp decode(<<"\\n", rest::binary>>, acc), do: decode(rest, acc <> "\n")
  defp decode(<<"\\\\", rest::binary>>, acc), do: decode(rest, acc <> "\\")
  defp decode(<<c, rest::binary>>, acc), do: decode(rest, acc <> <<c>>)

  defp persist(text) do
    p = path()
    new? = not File.exists?(p)
    File.mkdir_p(Path.dirname(p))
    File.write(p, encode(text) <> "\n", [:append])
    if new?, do: File.chmod(p, 0o600)
    :ok
  end

  defp rewrite(entries) do
    data = entries |> Enum.reverse() |> Enum.map_join(&(encode(&1) <> "\n"))
    File.write(path(), data)
  end
end
