defmodule Eli.ConsoleIO do
  @moduledoc """
  Windows only: an IO server in front of the real group leader that turns every
  `\\n` written into `\\r\\n`.

  On Unix the terminal's output processing (`onlcr`) does this, and all of Eli's
  drawing relies on it. The Windows console in raw mode passes output through
  untouched, and whether a bare line feed also returns the cursor to the left
  edge depends on the terminal, so Eli always sends both.

  Requests are forwarded with the caller's own reply address, so the real group
  leader answers the caller directly and nothing waits here.
  """

  @doc "Starts the server in front of `gl`; make it the group leader with `Process.group_leader/2`."
  def start(gl), do: spawn_link(fn -> loop(gl) end)

  defp loop(gl) do
    receive do
      {:io_request, from, reply_as, request} ->
        send(gl, {:io_request, from, reply_as, translate(request)})
        loop(gl)

      _other ->
        loop(gl)
    end
  end

  @doc false
  def translate({:put_chars, enc, chars}), do: put_chars(enc, chars)

  def translate({:put_chars, enc, mod, fun, args} = request) do
    put_chars(enc, apply(mod, fun, args))
  rescue
    _ -> request
  end

  def translate({:requests, requests}), do: {:requests, Enum.map(requests, &translate/1)}
  def translate(request), do: request

  defp put_chars(enc, chars) do
    case to_binary(enc, chars) do
      {:ok, text} -> {:put_chars, :unicode, crlf(text)}
      :error -> {:put_chars, enc, chars}
    end
  end

  defp to_binary(:latin1, chars) do
    case :unicode.characters_to_binary(chars, :latin1) do
      bin when is_binary(bin) -> {:ok, bin}
      _ -> :error
    end
  catch
    _, _ -> :error
  end

  defp to_binary(_unicode, chars) do
    case :unicode.characters_to_binary(chars) do
      bin when is_binary(bin) -> {:ok, bin}
      _ -> :error
    end
  catch
    _, _ -> :error
  end

  @doc false
  def crlf(text) do
    if String.contains?(text, "\n") do
      text |> :binary.replace("\r\n", "\n", [:global]) |> :binary.replace("\n", "\r\n", [:global])
    else
      text
    end
  end
end
