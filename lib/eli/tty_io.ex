defmodule Eli.TTYIO do
  @moduledoc """
  The group leader of the evaluator (and of every process started from it).

  Eli starts the VM with `-noinput` so the VM's own stdin reader does not swallow
  key presses meant for the editor. That would make `IO.gets/1` (and Mix/Hex
  confirmation prompts) hang, so this process answers input requests itself.

  While code runs, `Eli.Runner` passes the bytes typed on the terminal here
  (`feed/2`). A pending `IO.gets/1` consumes them (with echo and backspace
  handling); bytes no one asked for are kept as type-ahead for the next prompt
  (`drain/1`).

  Output goes to the original group leader. While the prompt is being edited,
  output from background processes is handed to the editor instead
  (`{:eli_output, from, ref, text}`), which prints it above the input line and
  redraws the line, so it doesn't end up in the middle of what you are typing.
  `{:get_geometry, _}` is answered with the real terminal size, so `h/1` and
  friends wrap to fit.
  """

  alias Eli.{Keys, Terminal}

  @doc "Starts the server; make it the group leader with `Process.group_leader/2`."
  def start(original_group_leader),
    do: spawn_link(fn -> loop(%{gl: original_group_leader, buf: "", prompt: nil}) end)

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

  @doc "The prompt is being edited by `pid`: send background output to it."
  def prompt_on(io, pid), do: send(io, {:eli_prompt, pid})

  @doc """
  The prompt is done. Waits until the server knows, printing (with `write`) any
  output it handed over in the meantime.
  """
  def prompt_off(io, write) do
    ref = make_ref()
    send(io, {:eli_prompt_off, self(), ref})
    wait_off(ref, write)
  end

  defp wait_off(ref, write) do
    receive do
      {^ref, :ok} ->
        :ok

      {:eli_output, from, oref, text} ->
        write.(text)
        send(from, {oref, :done})
        wait_off(ref, write)
    after
      2_000 -> :ok
    end
  end

  defp loop(st) do
    receive do
      {:tty_bytes, data} ->
        loop(%{st | buf: st.buf <> data})

      {:drain, from, ref} ->
        send(from, {:drained, ref, st.buf})
        loop(%{st | buf: ""})

      {:eli_prompt, pid} ->
        loop(%{st | prompt: pid})

      {:eli_prompt_off, from, ref} ->
        send(from, {ref, :ok})
        loop(%{st | prompt: nil})

      {:io_request, from, reply_as, request} ->
        mon = Process.monitor(from)
        {reply, st} = request(request, st, mon)
        Process.demonitor(mon, [:flush])
        if reply != :aborted, do: send(from, {:io_reply, reply_as, reply})
        loop(st)

      _other ->
        loop(st)
    end
  end

  defp request({:put_chars, enc, chars}, st, _mon), do: {output(enc, chars, st), st}

  defp request({:put_chars, enc, mod, fun, args}, st, _mon) do
    {output(enc, apply(mod, fun, args), st), st}
  rescue
    _ -> {{:error, :put_chars}, st}
  end

  defp request({:get_line, _enc, prompt}, st, mon) do
    output(:unicode, prompt, st)
    read_line(st, "", true, mon)
  end

  defp request({:get_password, _enc}, st, mon), do: read_line(st, "", false, mon)

  defp request({:get_chars, _enc, prompt, n}, st, mon) do
    output(:unicode, prompt, st)
    read_chars(st, n, mon)
  end

  # :io.read/1, :io.fread/2, ...: feed lines to the callback until it is done.
  defp request({:get_until, enc, prompt, mod, fun, args}, st, mon) do
    output(:unicode, prompt, st)
    get_until(st, [], enc, {mod, fun, args}, mon)
  end

  defp request({:get_geometry, :columns}, st, _mon), do: {Terminal.columns(), st}
  defp request({:get_geometry, :rows}, st, _mon), do: {Terminal.rows(), st}

  defp request({:requests, requests}, st, mon) do
    Enum.reduce_while(requests, {:ok, st}, fn req, {_, st} ->
      case request(req, st, mon) do
        {reply, st} when reply == :aborted or (is_tuple(reply) and elem(reply, 0) == :error) ->
          {:halt, {reply, st}}

        {reply, st} ->
          {:cont, {reply, st}}
      end
    end)
  end

  # getopts, setopts, ... belong to the real device.
  defp request(other, st, _mon), do: {forward(other, st.gl), st}

  # -- output ----------------------------------------------------------------------

  defp output(enc, chars, %{prompt: nil} = st), do: forward({:put_chars, enc, chars}, st.gl)

  defp output(enc, chars, st) do
    text =
      case enc do
        :latin1 -> :unicode.characters_to_binary(chars, :latin1)
        _ -> :unicode.characters_to_binary(chars)
      end

    if is_binary(text) and text != "",
      do: hand_to_prompt(text, st),
      else: forward({:put_chars, enc, chars}, st.gl)
  end

  defp hand_to_prompt(text, st) do
    ref = Process.monitor(st.prompt)
    send(st.prompt, {:eli_output, self(), ref, text})

    receive do
      {^ref, :done} ->
        Process.demonitor(ref, [:flush])
        :ok

      {:DOWN, ^ref, _, _, _} ->
        forward({:put_chars, :unicode, text}, st.gl)
    after
      5_000 ->
        Process.demonitor(ref, [:flush])
        forward({:put_chars, :unicode, text}, st.gl)
    end
  end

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

  defp echo(text, st), do: forward({:put_chars, :unicode, text}, st.gl)

  # -- input -----------------------------------------------------------------------

  # A minimal line editor (the terminal is in raw mode, so echo is ours to do).
  defp read_line(st, line, echo?, mon) do
    case Keys.next(st.buf) do
      {:ok, key, rest} ->
        st = %{st | buf: rest}

        case key do
          k when k in [:enter, :newline] ->
            if echo?, do: echo("\n", st)
            {line <> "\n", st}

          :eof ->
            if line == "", do: {:eof, st}, else: read_line(st, line, echo?, mon)

          :backspace ->
            if line == "" do
              read_line(st, line, echo?, mon)
            else
              {init, last} = String.split_at(line, -1)
              if echo?, do: echo(erase(last), st)
              read_line(st, init, echo?, mon)
            end

          {:char, c} ->
            if echo?, do: echo(c, st)
            read_line(st, line <> c, echo?, mon)

          {:paste, text} ->
            text = String.replace(text, "\n", " ")
            if echo?, do: echo(text, st)
            read_line(st, line <> text, echo?, mon)

          _ ->
            read_line(st, line, echo?, mon)
        end

      _empty_or_incomplete ->
        receive do
          {:tty_bytes, data} -> read_line(%{st | buf: st.buf <> data}, line, echo?, mon)
          {:DOWN, ^mon, _, _, _} -> {:aborted, st}
        end
    end
  end

  # Wide characters take two columns, so they need two backspaces.
  defp erase(grapheme),
    do: String.duplicate("\b \b", max(Eli.Width.grapheme(grapheme), 1))

  defp read_chars(%{buf: buf} = st, n, _mon) when byte_size(buf) >= n do
    {binary_part(buf, 0, n), %{st | buf: binary_part(buf, n, byte_size(buf) - n)}}
  end

  defp read_chars(st, n, mon) do
    receive do
      {:tty_bytes, data} -> read_chars(%{st | buf: st.buf <> data}, n, mon)
      {:DOWN, ^mon, _, _, _} -> {:aborted, st}
    end
  end

  defp get_until(st, cont, enc, {mod, fun, args} = mfa, mon) do
    case read_line(st, "", true, mon) do
      {:aborted, st} ->
        {:aborted, st}

      {line, st} ->
        data = if line == :eof, do: :eof, else: to_chars(line, enc)

        case apply(mod, fun, [cont, data | args]) do
          {:done, result, rest} ->
            {result, %{st | buf: from_chars(rest, enc) <> st.buf}}

          {:more, cont} when data != :eof ->
            get_until(st, cont, enc, mfa, mon)

          {:more, _cont} ->
            {:eof, st}
        end
    end
  rescue
    _ -> {{:error, :get_until}, st}
  end

  defp to_chars(line, :latin1), do: :binary.bin_to_list(line)
  defp to_chars(line, _unicode), do: String.to_charlist(line)

  defp from_chars(:eof, _enc), do: ""
  defp from_chars(rest, :latin1) when is_list(rest), do: :erlang.list_to_binary(rest)
  defp from_chars(rest, _) when is_list(rest), do: List.to_string(rest)
  defp from_chars(rest, _) when is_binary(rest), do: rest
  defp from_chars(_rest, _), do: ""
end
