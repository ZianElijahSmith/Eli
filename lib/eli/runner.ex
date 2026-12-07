defmodule Eli.Runner do
  @moduledoc """
  Runs code in the session's evaluator process while watching the terminal for
  Ctrl-C.

  The evaluator is one long-lived process, like IEx's: `self()`, the process
  dictionary, the mailbox (`flush/0`) and processes linked to it (anything
  started with `start_link`) carry over from one input to the next. Variables,
  imports and aliases are kept by the shell, so they survive the evaluator.

  The terminal is in raw mode, so Ctrl-C is just the byte 3: when it arrives
  the evaluator is killed (a "KeyboardInterrupt") and a new one starts with the
  next input. Other bytes typed meanwhile go to `Eli.TTYIO` (for `IO.gets/1`) or
  become type-ahead.

  Everything here runs in (and keeps its state in) the shell process.
  """

  alias Eli.{Terminal, TTYIO}

  @doc """
  Runs `fun` in the evaluator. Returns `{:ok, result}`, `:interrupted`, or
  `{:crashed, pid, reason}` (the evaluator died, e.g. because a process linked
  to it crashed).
  """
  def run(fun) do
    {pid, mon} = worker()
    ref = make_ref()
    send(pid, {:eli_run, self(), ref, fun})

    outcome = wait(pid, mon, ref)

    case io() && TTYIO.drain(io()) do
      leftover when leftover in [nil, ""] ->
        :ok

      leftover ->
        Process.put(:eli_typeahead, (Process.get(:eli_typeahead) || "") <> leftover)
    end

    outcome
  end

  @doc "Kills the evaluator (and what is linked to it); the next input gets a fresh one."
  def restart do
    case Process.delete(:eli_worker) do
      {pid, mon} ->
        Process.demonitor(mon, [:flush])
        Process.exit(pid, :kill)

      nil ->
        :ok
    end

    :ok
  end

  @doc """
  Checks a `:DOWN` message that arrived while no code was running: if it is the
  evaluator's, returns `{:worker, pid, reason}` (a new one starts with the next
  input).
  """
  def down({:DOWN, mon, :process, pid, reason}) do
    case Process.get(:eli_worker) do
      {^pid, ^mon} ->
        Process.delete(:eli_worker)
        {:worker, pid, reason}

      _ ->
        :other
    end
  end

  def down(_msg), do: :other

  @doc "The evaluator's pid (started if needed)."
  def worker_pid, do: worker() |> elem(0)

  defp worker do
    case Process.get(:eli_worker) do
      {_pid, _mon} = worker -> worker
      nil -> start_worker()
    end
  end

  defp start_worker do
    {pid, mon} = spawn_monitor(__MODULE__, :worker_loop, [])
    # Its IO (and that of everything it starts) goes through Eli.TTYIO.
    if io(), do: Process.group_leader(pid, io())
    Process.put(:eli_worker, {pid, mon})
    {pid, mon}
  end

  @doc false
  def worker_loop do
    receive do
      {:eli_run, from, ref, fun} ->
        send(from, {ref, fun.()})
        worker_loop()
    end
  end

  defp io, do: Process.get(:eli_ttyio)

  defp wait(pid, mon, ref) do
    receive do
      {^ref, result} ->
        {:ok, result}

      {:DOWN, ^mon, _, _, reason} ->
        Process.delete(:eli_worker)
        {:crashed, pid, reason}

      {:eli_input, data} ->
        case :binary.split(data, <<3>>) do
          [_no_ctrl_c] ->
            if io(), do: TTYIO.feed(io(), data)
            wait(pid, mon, ref)

          [before, _after] ->
            if io() && before != "", do: TTYIO.feed(io(), before)
            kill(pid, mon, ref)
            :interrupted
        end

      :eli_winch ->
        Terminal.refresh_size()
        wait(pid, mon, ref)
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

    Process.delete(:eli_worker)
  end
end
