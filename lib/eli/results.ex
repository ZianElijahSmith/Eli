defmodule Eli.Results do
  @moduledoc false
  # Results of previous inputs, in an ETS table so code running in the evaluator
  # process can read them (`ans/0`, `out/1`).

  @table :eli_results
  @keep 100

  def init do
    if :ets.whereis(@table) == :undefined,
      do: :ets.new(@table, [:named_table, :public, :set])

    :ok
  end

  def put(n, value) do
    :ets.insert(@table, [{n, value}, {:last, value}])
    :ets.delete(@table, n - @keep)
    :ok
  end

  def last do
    case :ets.lookup(@table, :last) do
      [{:last, value}] -> value
      [] -> nil
    end
  end

  def fetch(n) do
    case :ets.lookup(@table, n) do
      [{^n, value}] -> {:ok, value}
      [] -> :error
    end
  end

  def clear, do: :ets.delete_all_objects(@table)
end
