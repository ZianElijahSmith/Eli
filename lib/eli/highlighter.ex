defmodule Eli.Highlighter do
  @moduledoc """
  A small, forgiving lexer used for syntax highlighting.

  Unlike the real Elixir tokenizer it never fails: it must cope with half-typed
  code (unterminated strings, unbalanced brackets, ...) on every keystroke.
  The concatenation of the token texts is always exactly the input.
  """

  alias Eli.{Command, Style}

  @reserved ~w(do end fn else after rescue catch when and or not in)
  @constants ~w(true false nil __MODULE__ __ENV__ __DIR__ __CALLER__ __STACKTRACE__)
  @macros ~w(def defp defmodule defmacro defmacrop defstruct defprotocol defimpl defdelegate
             defguard defguardp defexception defoverridable import alias require use
             quote unquote unquote_splicing if unless case cond with for receive try
             raise reraise throw super)
  @def_names ~w(def defp defmacro defmacrop defdelegate defguard defguardp)

  @ops3 ["<<<", ">>>", "===", "!==", "|||", "&&&", "^^^", "~~~", "<~>", "<<~", "~>>", "..."]
  @ops2 [
    "|>",
    "<>",
    "++",
    "--",
    "..",
    "//",
    "&&",
    "||",
    "==",
    "!=",
    "<=",
    ">=",
    "=~",
    "::",
    "\\\\",
    "=>",
    "->",
    "<-",
    "~>",
    "<~",
    "<|>"
  ]
  @ops1 [?+, ?-, ?*, ?/, ?<, ?>, ?=, ?!, ?|, ?&, ?^, ?~, ?@, ?., ?\\]
  @punct [?(, ?), ?[, ?], ?{, ?}, ?,, ?;, ?%, ?:]

  @type token :: {atom, String.t()}

  @doc "Splits `src` into `{class, text}` tokens."
  @spec tokenize(String.t()) :: [token]
  def tokenize(src) when is_binary(src) do
    {first, rest} = split_first_line(src)

    tokens =
      case Command.parse(first) do
        :code ->
          lex(src, [])

        {:magic, _, _} ->
          case Regex.run(~r/\A(\s*)(%[a-z][a-z0-9_]*)(.*)\z/s, first, capture: :all_but_first) do
            [lead, name, tail] -> lex(rest, lex(tail, [{:magic, name} | push([], :ws, lead)]))
            _ -> lex(src, [])
          end

        _shell ->
          lex(rest, [{:shell, first}])
      end

    tokens |> Enum.reverse() |> merge()
  end

  @doc """
  Highlights `src`; returns one iodata per logical line (split on `"\\n"`).

  `theme` is a compiled `%{class => ansi}` map (see `Eli.Style.compile/1`).
  """
  @spec render_lines(String.t(), map) :: [iodata]
  def render_lines(src, theme) do
    {lines, cur} =
      Enum.reduce(tokenize(src), {[], []}, fn {class, text}, {lines, cur} ->
        {init, [last]} = text |> String.split("\n") |> Enum.split(-1)
        color = Map.get(theme, class)

        {lines, cur} =
          Enum.reduce(init, {lines, cur}, fn piece, {lines, cur} ->
            {[Enum.reverse([Style.paint(piece, color) | cur]) | lines], []}
          end)

        {lines, [Style.paint(last, color) | cur]}
      end)

    Enum.reverse([Enum.reverse(cur) | lines])
  end

  # -- helpers ---------------------------------------------------------------

  defp split_first_line(src) do
    case :binary.split(src, "\n") do
      [first, rest] -> {first, "\n" <> rest}
      [first] -> {first, ""}
    end
  end

  defp merge([{c, a}, {c, b} | rest]), do: merge([{c, a <> b} | rest])
  defp merge([tok | rest]), do: [tok | merge(rest)]
  defp merge([]), do: []

  defp push(acc, _class, ""), do: acc
  defp push(acc, class, text), do: [{class, text} | acc]

  defp prev_significant(acc), do: Enum.find(acc, fn {c, _} -> c != :ws end)

  defp split_span(bin, pred), do: split_span(bin, pred, 0)

  defp split_span(bin, pred, n) do
    if n < byte_size(bin) and pred.(:binary.at(bin, n)),
      do: split_span(bin, pred, n + 1),
      else: split_at(bin, n)
  end

  defp split_at(bin, n) do
    {binary_part(bin, 0, n), binary_part(bin, n, byte_size(bin) - n)}
  end

  defp alnum?(c), do: c in ?a..?z or c in ?A..?Z or c in ?0..?9 or c == ?_
  defp digit_us?(c), do: c in ?0..?9 or c == ?_
  defp ws?(c), do: c in [?\s, ?\t, ?\n, ?\r]
  defp alpha?(c), do: c in ?a..?z or c in ?A..?Z

  # Consume `bin` up to and including `close` (escape aware).
  defp take_until(close, bin), do: take_until(byte_size(close), close, bin, "")

  defp take_until(_n, _close, "", acc), do: {acc, ""}

  defp take_until(n, close, <<"\\", c::utf8, rest::binary>>, acc),
    do: take_until(n, close, rest, acc <> <<"\\", c::utf8>>)

  defp take_until(n, close, bin, acc)
       when byte_size(bin) >= n and binary_part(bin, 0, n) == close,
       do: {acc <> close, binary_part(bin, n, byte_size(bin) - n)}

  defp take_until(n, close, <<b, rest::binary>>, acc),
    do: take_until(n, close, rest, acc <> <<b>>)

  # Lex a string body (after the opening delimiter, which is in `buf`).
  defp string(close, bin, buf, acc), do: string(byte_size(close), close, bin, buf, acc)

  defp string(_n, _close, "", buf, acc), do: {push(acc, :string, buf), ""}

  defp string(n, close, <<"\\", c::utf8, rest::binary>>, buf, acc),
    do: string(n, close, rest, buf <> <<"\\", c::utf8>>, acc)

  defp string(n, close, <<"\#{", rest::binary>>, buf, acc) do
    {inner, rest, closed?} = split_interp(rest, 0, "")

    acc =
      acc
      |> push(:string, buf)
      |> push(:interpolation, "\#{")
      |> then(&lex(inner, &1))

    acc = if closed?, do: push(acc, :interpolation, "}"), else: acc
    string(n, close, rest, "", acc)
  end

  defp string(n, close, bin, buf, acc)
       when byte_size(bin) >= n and binary_part(bin, 0, n) == close,
       do: {push(acc, :string, buf <> close), binary_part(bin, n, byte_size(bin) - n)}

  defp string(n, close, <<b, rest::binary>>, buf, acc),
    do: string(n, close, rest, buf <> <<b>>, acc)

  # Split an interpolation body at its matching "}".
  defp split_interp("", _depth, acc), do: {acc, "", false}
  defp split_interp(<<"}", rest::binary>>, 0, acc), do: {acc, rest, true}
  defp split_interp(<<"}", rest::binary>>, d, acc), do: split_interp(rest, d - 1, acc <> "}")
  defp split_interp(<<"{", rest::binary>>, d, acc), do: split_interp(rest, d + 1, acc <> "{")

  defp split_interp(<<"\"", rest::binary>>, d, acc) do
    {quoted, rest} = take_until("\"", rest)
    split_interp(rest, d, acc <> "\"" <> quoted)
  end

  defp split_interp(<<b, rest::binary>>, d, acc), do: split_interp(rest, d, acc <> <<b>>)

  defp closing("("), do: ")"
  defp closing("["), do: "]"
  defp closing("{"), do: "}"
  defp closing("<"), do: ">"
  defp closing(other), do: other

  defp sigil_open(?", <<"\"\"", rest::binary>>), do: {"\"\"\"", rest}
  defp sigil_open(?', <<"''", rest::binary>>), do: {"'''", rest}
  defp sigil_open(d, rest), do: {<<d>>, rest}

  # -- the lexer ---------------------------------------------------------------

  defp lex("", acc), do: acc

  defp lex(<<c, _::binary>> = bin, acc) when c in [?\s, ?\t, ?\n, ?\r] do
    {t, rest} = split_span(bin, &ws?/1)
    lex(rest, [{:ws, t} | acc])
  end

  defp lex(<<"#", _::binary>> = bin, acc) do
    {t, rest} = split_span(bin, &(&1 != ?\n))
    lex(rest, [{:comment, t} | acc])
  end

  defp lex(<<"\"\"\"", rest::binary>>, acc) do
    {acc, rest} = string("\"\"\"", rest, "\"\"\"", acc)
    lex(rest, acc)
  end

  defp lex(<<"'''", rest::binary>>, acc) do
    {acc, rest} = string("'''", rest, "'''", acc)
    lex(rest, acc)
  end

  defp lex(<<"\"", rest::binary>>, acc) do
    {acc, rest} = string("\"", rest, "\"", acc)
    lex(rest, acc)
  end

  defp lex(<<"'", rest::binary>>, acc) do
    {acc, rest} = string("'", rest, "'", acc)
    lex(rest, acc)
  end

  defp lex(<<"~", s, d, rest::binary>>, acc)
       when (s in ?a..?z or s in ?A..?Z) and d in [?/, ?|, ?", ?', ?(, ?[, ?{, ?<] do
    {open, rest} = sigil_open(d, rest)
    {body, rest} = take_until(closing(open), rest)
    {mods, rest} = split_span(rest, &alpha?/1)
    lex(rest, [{:sigil, <<"~", s>> <> open <> body <> mods} | acc])
  end

  defp lex(<<":\"", rest::binary>>, acc) do
    {body, rest} = take_until("\"", rest)
    lex(rest, [{:atom, ":\"" <> body} | acc])
  end

  defp lex(<<":", c, _::binary>> = bin, acc) when c in ?a..?z or c in ?A..?Z or c == ?_ do
    <<":", after_colon::binary>> = bin
    {word, rest} = split_span(after_colon, &(alnum?(&1) or &1 == ?@))

    {suffix, rest} =
      case rest do
        <<s, r::binary>> when s in [??, ?!] -> {<<s>>, r}
        _ -> {"", rest}
      end

    lex(rest, [{:atom, ":" <> word <> suffix} | acc])
  end

  defp lex(<<":", c, _::binary>> = bin, acc)
       when c in [?+, ?-, ?*, ?/, ?<, ?>, ?=, ?!, ?|, ?&, ?^, ?~] do
    <<":", after_colon::binary>> = bin

    {ops, rest} =
      split_span(after_colon, &(&1 in [?+, ?-, ?*, ?/, ?<, ?>, ?=, ?!, ?|, ?&, ?^, ?~]))

    lex(rest, [{:atom, ":" <> ops} | acc])
  end

  defp lex(<<"?\\", c::utf8, rest::binary>>, acc),
    do: lex(rest, [{:number, <<"?\\", c::utf8>>} | acc])

  defp lex(<<"?", c::utf8, rest::binary>>, acc) when c > 32,
    do: lex(rest, [{:number, <<"?", c::utf8>>} | acc])

  defp lex(<<c, _::binary>> = bin, acc) when c in ?0..?9 do
    {num, rest} = number(bin)
    lex(rest, [{:number, num} | acc])
  end

  defp lex(<<"@", c, _::binary>> = bin, acc) when c in ?a..?z or c == ?_ do
    <<"@", after_at::binary>> = bin
    {word, rest} = split_span(after_at, &alnum?/1)
    lex(rest, [{:attribute, "@" <> word} | acc])
  end

  defp lex(<<c, _::binary>> = bin, acc) when c in ?a..?z or c == ?_ do
    {word, rest} = split_span(bin, &alnum?/1)

    {suffix, rest} =
      case rest do
        <<s, r::binary>> when s in [??, ?!] -> {<<s>>, r}
        _ -> {"", rest}
      end

    word = word <> suffix

    case rest do
      # `foo: value` keyword key (but not `foo::bar`)
      <<":", n, _::binary>> when n != ?: ->
        lex(rest |> binary_part(1, byte_size(rest) - 1), [{:key, word <> ":"} | acc])

      <<":">> ->
        lex("", [{:key, word <> ":"} | acc])

      _ ->
        lex(rest, [{classify(word, rest, acc), word} | acc])
    end
  end

  defp lex(<<c, _::binary>> = bin, acc) when c in ?A..?Z do
    {word, rest} = split_span(bin, &alnum?/1)
    lex(rest, [{:module, word} | acc])
  end

  defp lex(<<op::binary-size(3), rest::binary>>, acc) when op in @ops3,
    do: lex(rest, [{:operator, op} | acc])

  defp lex(<<op::binary-size(2), rest::binary>>, acc) when op in ["<<", ">>"],
    do: lex(rest, [{:punct, op} | acc])

  defp lex(<<op::binary-size(2), rest::binary>>, acc) when op in @ops2,
    do: lex(rest, [{:operator, op} | acc])

  defp lex(<<op, rest::binary>>, acc) when op in @ops1,
    do: lex(rest, [{:operator, <<op>>} | acc])

  defp lex(<<c, rest::binary>>, acc) when c in @punct,
    do: lex(rest, [{:punct, <<c>>} | acc])

  defp lex(<<c::utf8, rest::binary>>, acc), do: lex(rest, [{:default, <<c::utf8>>} | acc])
  defp lex(<<b, rest::binary>>, acc), do: lex(rest, [{:default, <<b>>} | acc])

  defp classify(word, rest, acc) do
    prev = prev_significant(acc)

    cond do
      prev == {:operator, "."} -> :function
      word in @reserved -> :keyword
      word in @constants -> :constant
      word in @macros -> :macro
      match?(<<"(", _::binary>>, rest) -> :function
      match?({:macro, m} when m in @def_names, prev) -> :function
      true -> :identifier
    end
  end

  defp number(<<"0x", r::binary>>),
    do: prefixed("0x", r, &(&1 in ?0..?9 or &1 in ?a..?f or &1 in ?A..?F or &1 == ?_))

  defp number(<<"0b", r::binary>>), do: prefixed("0b", r, &(&1 in [?0, ?1, ?_]))
  defp number(<<"0o", r::binary>>), do: prefixed("0o", r, &(&1 in ?0..?7 or &1 == ?_))

  defp number(bin) do
    {int, rest} = split_span(bin, &digit_us?/1)

    {frac, rest} =
      case rest do
        <<".", d, _::binary>> when d in ?0..?9 ->
          <<".", r::binary>> = rest
          {f, r2} = split_span(r, &digit_us?/1)
          {"." <> f, r2}

        _ ->
          {"", rest}
      end

    {exp, rest} =
      case rest do
        <<e, sign, d, _::binary>> when e in [?e, ?E] and sign in [?+, ?-] and d in ?0..?9 ->
          <<e, sign, r::binary>> = rest
          {digits, r2} = split_span(r, &digit_us?/1)
          {<<e, sign>> <> digits, r2}

        <<e, d, _::binary>> when e in [?e, ?E] and d in ?0..?9 ->
          <<e, r::binary>> = rest
          {digits, r2} = split_span(r, &digit_us?/1)
          {<<e>> <> digits, r2}

        _ ->
          {"", rest}
      end

    {int <> frac <> exp, rest}
  end

  defp prefixed(prefix, rest, pred) do
    {digits, rest} = split_span(rest, pred)
    {prefix <> digits, rest}
  end
end
