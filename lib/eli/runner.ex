defmodule Eli.Runner do
  @moduledoc """
  Runs a function in its own process while watching the terminal for Ctrl-C.

  The terminal is in raw mode, so Ctrl-C is just the byte 3: when it arrives the
  worker is killed (a "KeyboardInterrupt") and the shell carries on. Other bytes
  typed meanwhile go to `Eli.TTYIO` (for `IO.gets/1`) or become type-ahead.
  """

  alias Eli.{Terminal, TTYIO}

  @poll_ms 8

  @doc """
  Returns `{:ok, result}`, `:interrupted`, or `{:crashed, reason}` (the worker
  was taken down, e.g. by a linked process that crashed).
  """
  def run(fun, tty) do
    parent = self()
    ref = make_ref()
    io = Process.group_leader()
    {pid, mon} = spawn_monitor(fn -> send(parent, {ref, fun.()}) end)

    outcome = wait(pid, mon, ref, tty, io)

    leftover = TTYIO.drain(io)

    if leftover != "" do
      Process.put(:eli_typeahead, (Process.get(:eli_typeahead) || "") <> leftover)
    end

    outcome
  end

  defp wait(pid, mon, ref, tty, io) do
    case Terminal.poll(tty) do
      {:ok, data} ->
        if :binary.match(data, <<3>>) != :nomatch do
          kill(pid, mon, ref)
          :interrupted
        else
          TTYIO.feed(io, data)
          wait_for_worker(pid, mon, ref, tty, io)
        end

      _nothing ->
        wait_for_worker(pid, mon, ref, tty, io)
    end
  end

  defp wait_for_worker(pid, mon, ref, tty, io) do
    receive do
      {^ref, result} ->
        Process.demonitor(mon, [:flush])
        {:ok, result}

      {:DOWN, ^mon, _, _, reason} ->
        {:crashed, reason}
    after
      @poll_ms -> wait(pid, mon, ref, tty, io)
    end
  end

  defp kill(pid, mon, ref) do
    Process.exit(pid, :kill)

    receive do
      {:DOWN, ^mon, _, _, _} -> :ok
    end

    receive do
      {^ref, _} -> :ok
    after
      0 -> :ok
    end
  end
end
