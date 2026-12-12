defmodule Eli.Helpers do
  @moduledoc """
  Functions imported into every Eli session (next to `IEx.Helpers`: `h/1`, `i/1`,
  `t/1`, `exports/1`, `c/1`, `r/1`, `pwd/0`, `cd/1`, `ls/0`, `flush/0`, ...).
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

  @doc """
  A result of an earlier input, like IEx's `v/1`: `v()` is the last result,
  `v(3)` the result of input 3 (`Out[3]`) and `v(-2)` the one before the last.
  """
  def v(n \\ -1)

  def v(n) when is_integer(n) and n < 0 do
    case Eli.Results.nth_last(-n) do
      {:ok, value} -> value
      :error -> raise ArgumentError, "no result #{n}: only the last 100 results are kept"
    end
  end

  def v(n) when is_integer(n), do: out(n)

  @doc "Runs a shell command and returns its output as a list of lines."
  def sh(cmd) when is_binary(cmd) do
    case Eli.Shell.capture(cmd) do
      {:ok, lines, _status} -> lines
      {:error, message} -> raise RuntimeError, message
    end
  end

  @doc "A built-in colour theme (`:dark` or `:light`); assign it with `eli_colors = theme(:light)`."
  def theme(name), do: Eli.Style.theme(name)

  @doc """
  Like Python's `dir()`: your variables, settings and the helpers you can call.
  `dir(x)` looks at one thing (see `dir/2`).
  """
  defmacro dir do
    quote do: Eli.Dir.show(:scope, nil, binding())
  end

  @doc """
  Like Python's `dir(x)`: what `x` is and what you can do with it.

      dir Enum               a module: functions, macros, callbacks, types, with a summary each
      dir Enum, "sort"       only names containing "sort" (or a ~r/regex/)
      dir Enum.map           a function: arities, @spec, summary (dir Enum.map/2: one arity)
      dir is_atom            an imported function or macro
      dir x                  a value: type, keys or fields, protocols, functions that take it
      dir &String.upcase/1   a function value

  `h` shows the full documentation of anything listed.
  """
  defmacro dir(term, filter \\ nil) do
    target = Eli.Dir.target(term, __CALLER__)
    quote do: Eli.Dir.show(unquote(target), unquote(filter), binding())
  end
end
