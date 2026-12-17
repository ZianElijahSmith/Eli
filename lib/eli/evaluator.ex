defmodule Eli.Evaluator do
  @moduledoc """
  Evaluates Elixir code while keeping variables, imports and aliases between inputs
  (`Code.eval_quoted_with_env/3`), and decides whether input is complete.
  """

  alias Eli.Style

  @doc """
  A fresh evaluation environment with the IEx helpers and `Eli.Helpers` imported
  (Eli's `v/0,1` replace IEx's, which need an IEx server).
  """
  def new_env do
    env = Code.env_for_eval(file: "eli", line: 1)
    quoted = Code.string_to_quoted!("import IEx.Helpers, except: [v: 0, v: 1]\nimport Eli.Helpers")
    {_, _, env} = Code.eval_quoted_with_env(quoted, [], env)
    env
  end

  @doc """
  `:complete`, `:incomplete` (the parser hit the end of input, so more is needed)
  or `:error` (a real syntax error - submit it and let the evaluator report it).
  """
  def status(code) do
    # the evaluator parses the code again and shows its warnings then
    case Code.string_to_quoted(code, emit_warnings: false) do
      {:ok, _} -> :complete
      {:error, {_, _, ""}} -> :incomplete
      {:error, _} -> :error
    end
  end

  @doc """
  Evaluates `code`; returns `{:ok, value, binding, env}` or `{:error, message}`.

  `opts[:file]` names the code in warnings, errors and stack traces (the shell
  uses `In[n]`).
  """
  def eval(code, binding, env, opts \\ []) do
    file = Keyword.get(opts, :file, "eli")
    quoted = Code.string_to_quoted!(code, file: file, line: 1)
    {value, binding, env} = Code.eval_quoted_with_env(quoted, binding, %{env | file: file})
    {:ok, value, binding, env}
  catch
    kind, reason -> {:error, format_error(kind, reason, __STACKTRACE__)}
  end

  @doc """
  Inspects a value with the user's `eli_inspect` options, coloured like the
  input, to fit in `width` columns.
  """
  def inspect_value(value, settings, width \\ 80) do
    opts =
      [width: width]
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

  @doc false
  def format_error(kind, reason, stack) do
    {blamed, stack} = Exception.blame(kind, reason, stack)

    case blamed do
      %CompileError{description: "cannot compile file (errors have been logged)" <> _} ->
        "** (CompileError) cannot compile code (errors have been logged)"

      %{__struct__: mod}
      when kind == :error and
             mod in [SyntaxError, TokenMissingError, MismatchedDelimiterError, CompileError] ->
        Exception.format_banner(kind, blamed)

      _ ->
        banner = Exception.format_banner(kind, blamed, stack)

        case prune(stack) do
          [] -> banner
          frames -> banner <> "\n" <> Exception.format_stacktrace(frames)
        end
    end
  end

  @doc false
  # Drops the frames of the machinery that runs the code (Eli, the evaluator,
  # the compiler); what is left is the code that was typed (`In[3]:1: (file)`)
  # and the functions it called. The evaluator often reports the same line of
  # typed code twice in a row (a fn and the call around it); once is enough.
  def prune(stack) do
    stack
    |> Enum.reject(&machinery?/1)
    |> Enum.dedup_by(fn
      {mod, :__FILE__, arity, info} -> {mod, arity, info[:file], info[:line]}
      frame -> {:keep, make_ref(), frame}
    end)
  end

  defp machinery?({mod, fun, _, _}) when is_atom(mod) do
    name = Atom.to_string(mod)

    cond do
      # the typed code itself (`:elixir_compiler` or a compiled `:elixir_compiler_N`)
      fun == :__FILE__ and String.starts_with?(name, "elixir_compiler") -> false
      mod in [:erl_eval, :elixir, Code, Module.ParallelChecker, Eli] -> true
      true -> String.starts_with?(name, "Elixir.Eli.") or String.starts_with?(name, "elixir_")
    end
  end

  defp machinery?(_frame), do: false
end
