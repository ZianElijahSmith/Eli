defmodule Eli.Evaluator do
  @moduledoc """
  Evaluates Elixir code while keeping variables, imports and aliases between inputs
  (`Code.eval_quoted_with_env/3`), and decides whether input is complete.
  """

  alias Eli.Style

  @doc "A fresh evaluation environment with the IEx helpers and `Eli.Helpers` imported."
  def new_env do
    env = Code.env_for_eval(file: "eli", line: 1)
    quoted = Code.string_to_quoted!("import IEx.Helpers\nimport Eli.Helpers")
    {_, _, env} = Code.eval_quoted_with_env(quoted, [], env)
    env
  end

  @doc """
  `:complete`, `:incomplete` (the parser hit the end of input, so more is needed)
  or `:error` (a real syntax error - submit it and let the evaluator report it).
  """
  def status(code) do
    case Code.string_to_quoted(code) do
      {:ok, _} -> :complete
      {:error, {_, _, ""}} -> :incomplete
      {:error, _} -> :error
    end
  end

  @doc "Evaluates `code`; returns `{:ok, value, binding, env}` or `{:error, message}`."
  def eval(code, binding, env) do
    quoted = Code.string_to_quoted!(code, file: "eli", line: 1)
    {value, binding, env} = Code.eval_quoted_with_env(quoted, binding, env)
    {:ok, value, binding, env}
  catch
    kind, reason -> {:error, format_error(kind, reason, __STACKTRACE__)}
  end

  @doc "Inspects a value with the user's `eli_inspect` options, coloured like the input."
  def inspect_value(value, settings) do
    opts =
      [width: Process.get(:eli_cols, 80)]
      |> Keyword.merge(settings.inspect)
      |> Keyword.put(:syntax_colors, syntax_colors(settings.ansi))

    inspect(value, opts)
  rescue
    e -> "#Inspect.Error<#{Exception.message(e)}>"
  end

  defp syntax_colors(ansi) do
    pairs = [
      atom: :atom,
      boolean: :constant,
      nil: :constant,
      number: :number,
      string: :string,
      binary: :string,
      regex: :sigil
    ]

    colors =
      for {key, class} <- pairs, c <- [Map.get(ansi, class)], c not in [nil, ""], do: {key, c}

    if colors == [], do: [], else: colors ++ [reset: Style.reset()]
  end

  defp format_error(kind, %{__struct__: mod} = reason, _stack)
       when kind == :error and mod in [SyntaxError, TokenMissingError, CompileError],
       do: Exception.format_banner(kind, reason)

  defp format_error(kind, reason, stack), do: Exception.format(kind, reason, prune(stack))

  # Drop our own frames (and the evaluator's) from the end of the stacktrace.
  defp prune(stack), do: Enum.take_while(stack, fn {mod, _, _, _} -> not internal?(mod) end)

  defp internal?(mod) do
    name = Atom.to_string(mod)

    mod in [Code, Eli] or String.starts_with?(name, "Elixir.Eli.") or
      String.starts_with?(name, "elixir") or name == "erl_eval"
  end
end
