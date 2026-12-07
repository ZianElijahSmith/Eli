defmodule Eli.Timeit do
  @moduledoc """
  Benchmarks a zero-arity function the way IPython's `%timeit` does: it finds a
  number of loops that takes at least 0.2 s, times that several times (up to 7
  runs, about 3 s in total) and reports the mean and standard deviation of the
  time per loop.

  `%timeit EXPR` turns `EXPR` into `fn -> EXPR end` at the prompt, so the time
  includes interpreting `EXPR` itself; the functions it calls run compiled.
  """

  @target_ns 200_000_000
  @budget_ns 3_000_000_000
  @max_runs 7
  @max_loops 100_000_000

  @doc "Returns `{:ok, {loops, [ns per loop of each run]}}` or `{:error, message}`."
  def run(fun) when is_function(fun, 0) do
    {loops, first} = calibrate(fun, 1)
    runs = first |> max(1) |> then(&div(@budget_ns, &1)) |> min(@max_runs) |> max(1)
    {:ok, {loops, for(_ <- 1..runs, do: time(fun, loops) / loops)}}
  catch
    kind, reason -> {:error, Exception.format(kind, reason, Eli.Evaluator.prune(__STACKTRACE__))}
  end

  def run(_other), do: {:error, "%timeit needs an expression"}

  @doc "`1.23 µs ± 45.6 ns per loop (mean ± std. dev. of 7 runs, 100,000 loops each)`"
  def report({loops, times}) do
    n = length(times)
    mean = Enum.sum(times) / n
    each = "#{group(loops)} loop#{if loops == 1, do: "", else: "s"} each"

    if n > 1 do
      std = :math.sqrt(Enum.sum(Enum.map(times, &((&1 - mean) * (&1 - mean)))) / n)
      "#{duration(mean)} ± #{duration(std)} per loop (mean ± std. dev. of #{n} runs, #{each})"
    else
      "#{duration(mean)} per loop (1 run, #{each})"
    end
  end

  @doc "A duration in nanoseconds with three significant digits and a unit."
  def duration(ns) when ns < 1_000, do: "#{sig(ns)} ns"
  def duration(ns) when ns < 1_000_000, do: "#{sig(ns / 1_000)} µs"
  def duration(ns) when ns < 1_000_000_000, do: "#{sig(ns / 1_000_000)} ms"
  def duration(ns), do: "#{sig(ns / 1_000_000_000)} s"

  # 1, 2, 5, 10, 20, 50, ... loops until a run takes long enough to measure.
  defp calibrate(fun, loops) do
    t = time(fun, loops)

    if t >= @target_ns or loops >= @max_loops,
      do: {loops, t},
      else: calibrate(fun, next(loops))
  end

  defp next(n) do
    case n |> Integer.digits() |> hd() do
      2 -> div(n * 5, 2)
      _ -> n * 2
    end
  end

  defp time(fun, loops) do
    start = System.monotonic_time(:nanosecond)
    repeat(fun, loops)
    System.monotonic_time(:nanosecond) - start
  end

  defp repeat(_fun, 0), do: :ok

  defp repeat(fun, n) do
    fun.()
    repeat(fun, n - 1)
  end

  defp sig(x) when x >= 100, do: :erlang.float_to_binary(x / 1, decimals: 0)
  defp sig(x) when x >= 10, do: :erlang.float_to_binary(x / 1, decimals: 1)
  defp sig(x), do: :erlang.float_to_binary(x / 1, decimals: 2)

  defp group(n) do
    n
    |> Integer.to_string()
    |> String.reverse()
    |> String.replace(~r/(\d{3})(?=\d)/, "\\1,")
    |> String.reverse()
  end
end
