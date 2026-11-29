defmodule Eli.TTYIO do
  @moduledoc """
  The group leader of the session.

  Eli starts the VM with `-noinput` so the VM's own stdin reader does not swallow
  key presses meant for the editor. That would make `IO.gets/1` (and Mix/Hex
  confirmation prompts) hang, so this process answers input requests itself.

  While code runs, `Eli.Runner` reads the terminal and `feed/2`s the bytes here.
  A pending `IO.gets/1` consumes them (with echo and backspace handling); bytes no
  one asked for are kept as type-ahead for the next prompt (`drain/1`).
  All other requests, including all output, go unchanged to the original group
  leader.
  """

  alias Eli.Keys

  @doc "Starts the server; make it the group leader with `Process.group_leader/2`."
  def start(original_group_leader), do: spawn_link(fn -> loop(original_group_leader, "") end)

  @doc "Hands bytes typed on the terminal to the server."
  def feed(io, bytes), do: send(io, {:tty_bytes, bytes})

  @doc "Returns (and forgets) the bytes nobody consumed."
  def drain(io) do
    ref = make_ref()
    send(io, {:drain, self(), ref})

    receive do
      {:drained, ^ref, bytes} -> bytes
    after
      1_000 -> ""
    end
  end

  defp loop(gl, buf) do
    receive do
      {:tty_bytes, data} ->
        loop(gl, buf <> data)

      {:drain, from, ref} ->
        send(from, {:drained, ref, buf})
        loop(gl, "")

      {:io_request, from, reply_as, request} ->
        mon = Process.monitor(from)
        {reply, buf} = request(request, buf, mon, gl)
        Process.demonitor(mon, [:flush])
        if reply != :aborted, do: send(from, {:io_reply, reply_as, reply})
        loop(gl, buf)

      _other ->
        loop(gl, buf)
    end
  end

  defp request({:get_line, _enc, prompt}, buf, mon, gl) do
    forward({:put_chars, :unicode, prompt}, gl)
    read_line(buf, "", true, mon, gl)
  end

  defp request({:get_password, _enc}, buf, mon, gl), do: read_line(buf, "", false, mon, gl)

  defp request({:get_chars, _enc, prompt, n}, buf, mon, gl) do
    forward({:put_chars, :unicode, prompt}, gl)
    read_chars(buf, n, mon)
  end

  defp request({:get_until, _, _, _, _, _}, buf, _mon, _gl), do: {{:error, :request}, buf}

  defp request({:requests, requests}, buf, mon, gl) do
    Enum.reduce_while(requests, {:ok, buf}, fn req, {_, buf} ->
      case request(req, buf, mon, gl) do
        {reply, buf} when reply == :aborted or (is_tuple(reply) and elem(reply, 0) == :error) ->
          {:halt, {reply, buf}}

        {reply, buf} ->
          {:cont, {reply, buf}}
      end
    end)
  end

  # put_chars, getopts, setopts, get_geometry, ... belong to the real device.
  defp request(other, buf, _mon, gl), do: {forward(other, gl), buf}

  defp forward(request, gl) do
    ref = Process.monitor(gl)
    send(gl, {:io_request, self(), ref, request})

    receive do
      {:io_reply, ^ref, reply} ->
        Process.demonitor(ref, [:flush])
        reply

      {:DOWN, ^ref, _, _, reason} ->
        {:error, reason}
    end
  end

  defp echo(text, gl), do: forward({:put_chars, :unicode, text}, gl)

  # A minimal line editor (the terminal is in raw mode, so echo is ours to do).
  defp read_line(buf, line, echo?, mon, gl) do
    case Keys.next(buf) do
      {:ok, key, rest} ->
        case key do
          k when k in [:enter, :newline] ->
            if echo?, do: echo("\n", gl)
            {line <> "\n", rest}

          :eof ->
            if line == "", do: {:eof, rest}, else: read_line(rest, line, echo?, mon, gl)

          :backspace ->
            if line == "" do
              read_line(rest, line, echo?, mon, gl)
            else
              {init, _} = String.split_at(line, -1)
              if echo?, do: echo("\b \b", gl)
              read_line(rest, init, echo?, mon, gl)
            end

          {:char, c} ->
            if echo?, do: echo(c, gl)
            read_line(rest, line <> c, echo?, mon, gl)

          {:paste, text} ->
            text = String.replace(text, "\n", " ")
            if echo?, do: echo(text, gl)
            read_line(rest, line <> text, echo?, mon, gl)

          _ ->
            read_line(rest, line, echo?, mon, gl)
        end

      _empty_or_incomplete ->
        receive do
          {:tty_bytes, data} -> read_line(buf <> data, line, echo?, mon, gl)
          {:DOWN, ^mon, _, _, _} -> {:aborted, buf}
        end
    end
  end

  defp read_chars(buf, n, _mon) when byte_size(buf) >= n do
    {binary_part(buf, 0, n), binary_part(buf, n, byte_size(buf) - n)}
  end

  defp read_chars(buf, n, mon) do
    receive do
      {:tty_bytes, data} -> read_chars(buf <> data, n, mon)
      {:DOWN, ^mon, _, _, _} -> {:aborted, buf}
    end
  end
end
