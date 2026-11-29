defmodule Eli.Helpers do
  @moduledoc """
  Functions imported into every Eli session (next to `IEx.Helpers`: `h/1`, `i/1`,
  `t/1`, `exports/1`, `c/1`, `r/1`, `pwd/0`, `cd/1`, `ls/0`, ...).
  """

  @doc "The value of the last expression (Elixir's `_` can't be assigned, so this stands in for it)."
  def ans, do: Eli.Results.last()

  @doc "The result of input number `n` (the number in `Out[n]`; the last 100 are kept)."
  def out(n) when is_integer(n) do
    case Eli.Results.fetch(n) do
      {:ok, value} -> value
      :error -> raise ArgumentError, "no result stored for input #{n}"
    end
  end

  @doc "Runs a shell command and returns its output as a list of lines."
  def sh(cmd) when is_binary(cmd) do
    case Eli.Shell.capture(cmd) do
      {:ok, lines, _status} -> lines
      {:error, message} -> raise RuntimeError, message
    end
  end

  @doc "A built-in colour theme (`:dark` or `:light`); assign it with `eli_colors = theme(:light)`."
  def theme(name), do: Eli.Style.theme(name)
end
