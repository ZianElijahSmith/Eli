defmodule Eli.Input do
  @moduledoc """
  Reads the terminal in a process of its own and sends what is typed to the
  shell process as `{:eli_input, bytes}` messages (`{:eli_input_closed, reason}`
  if the terminal goes away).

  The terminal is in raw mode with `min 0 time 1` (see `Eli.Terminal`): a read
  returns as soon as a byte is there, or after 0.1 s with nothing. Reads are one
  byte long, because `:file.read/2` on a raw file keeps reading until it has as
  many bytes as it asked for; a one-byte read returns the moment a key is
  pressed. Inside a bracketed paste, where many bytes arrive at once, it reads
  in chunks.

  Waiting in `read(2)` costs no CPU (the old design polled 125 times a second),
  and the 0.1 s limit lets `pause/1` take the reader off the terminal quickly
  when an interactive `!command` needs it.
  """

  @chunk 4096
  @paste_start "\e[200~"
  @paste_end "\e[201~"

  @doc "Opens the terminal at `path` and sends input to `owner`. Returns `{:ok, pid}` or `{:error, reason}`."
  def start(path, owner) do
    if Eli.Terminal.windows?() do
      start_console(owner)
    else
      parent = self()
      pid = spawn_link(fn -> init(path, owner, parent) end)

      receive do
        {^pid, :ok} -> {:ok, pid}
        {^pid, {:error, _} = error} -> error
      end
    end
  end

  @doc "Stops reading (waits for the read in progress: at most 0.1 s)."
  def pause(pid), do: if(Eli.Terminal.windows?(), do: :ok, else: call(pid, :pause))

  @doc "Starts reading again after `pause/1`."
  def resume(pid), do: if(Eli.Terminal.windows?(), do: :ok, else: call(pid, :resume))

  @doc "Closes the terminal and ends the reader."
  def stop(pid) do
    if Eli.Terminal.windows?() and is_pid(pid) do
      Process.unlink(pid)
      Process.exit(pid, :kill)
      :ok
    else
      call(pid, :stop)
    end
  end

  # -- Windows ---------------------------------------------------------------------
  #
  # The console is in raw mode through the VM's own terminal driver (see
  # Eli.Terminal), so keys are read from the group leader. A one-character
  # read returns as soon as a key is pressed and waits without using CPU.
  # Windows never needs the reader paused: `!commands` there get no keyboard.

  defp start_console(owner) do
    gl = Process.group_leader()

    pid =
      spawn_link(fn ->
        Process.group_leader(self(), gl)
        console_loop(gl, owner)
      end)

    {:ok, pid}
  end

  defp console_loop(gl, owner) do
    case IO.getn(gl, "", 1) do
      data when is_binary(data) and data != "" ->
        send(owner, {:eli_input, data})
        console_loop(gl, owner)

      "" ->
        console_loop(gl, owner)

      :eof ->
        send(owner, {:eli_input_closed, :eof})

      {:error, reason} ->
        send(owner, {:eli_input_closed, reason})
    end
  end

  defp call(nil, _request), do: :ok

  defp call(pid, request) do
    ref = Process.monitor(pid)
    send(pid, {request, self(), ref})

    # Selective receive: input that arrives meanwhile stays queued, in order.
    receive do
      {^ref, :ok} ->
        Process.demonitor(ref, [:flush])
        :ok

      {:DOWN, ^ref, _, _, _} ->
        :ok
    after
      2_000 ->
        Process.demonitor(ref, [:flush])
        :timeout
    end
  end

  defp init(path, owner, parent) do
    case :file.open(String.to_charlist(path), [:read, :raw, :binary]) do
      {:ok, tty} ->
        send(parent, {self(), :ok})

        # If anything goes wrong the editor must hear about it, or it would wait
        # for keys forever.
        try do
          loop(%{tty: tty, owner: owner, paste?: false, tail: "", quick: 0})
        catch
          kind, reason -> send(owner, {:eli_input_closed, {kind, reason}})
        end

      {:error, reason} ->
        send(parent, {self(), {:error, reason}})
    end
  end

  defp loop(st) do
    receive do
      {:pause, from, ref} ->
        send(from, {ref, :ok})
        paused(st)

      {:resume, from, ref} ->
        send(from, {ref, :ok})
        loop(st)

      {:stop, from, ref} ->
        :file.close(st.tty)
        send(from, {ref, :ok})
    after
      0 -> read(st)
    end
  end

  defp paused(st) do
    receive do
      {:resume, from, ref} ->
        send(from, {ref, :ok})
        loop(st)

      {:pause, from, ref} ->
        send(from, {ref, :ok})
        paused(st)

      {:stop, from, ref} ->
        :file.close(st.tty)
        send(from, {ref, :ok})
    end
  end

  defp read(st) do
    started = System.monotonic_time(:millisecond)

    case :file.read(st.tty, if(st.paste?, do: @chunk, else: 1)) do
      {:ok, data} ->
        send(st.owner, {:eli_input, data})
        loop(track_paste(%{st | quick: 0}, data))

      :eof ->
        loop(idle(st, System.monotonic_time(:millisecond) - started))

      {:error, reason} ->
        send(st.owner, {:eli_input_closed, reason})
    end
  end

  # An empty read normally takes the 0.1 s timeout. Empty reads that return at
  # once mean the timeout is gone (a program changed the terminal settings) or
  # the terminal hung up: back off instead of spinning.
  defp idle(st, elapsed) when elapsed >= 50, do: %{st | quick: 0}

  defp idle(st, _elapsed) do
    if st.quick >= 20, do: Process.sleep(50)
    %{st | quick: st.quick + 1}
  end

  defp track_paste(st, data) do
    window = st.tail <> data
    start = last_match(window, @paste_start)
    stop = last_match(window, @paste_end)

    paste? =
      cond do
        start == nil and stop == nil -> st.paste?
        stop == nil -> true
        start == nil -> false
        true -> start > stop
      end

    keep = min(byte_size(window), byte_size(@paste_start) - 1)
    %{st | paste?: paste?, tail: binary_part(window, byte_size(window) - keep, keep)}
  end

  defp last_match(bin, pattern) do
    case :binary.matches(bin, pattern) do
      [] -> nil
      matches -> matches |> List.last() |> elem(0)
    end
  end
end
