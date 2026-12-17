defmodule Eli.Plain do
  @moduledoc """
  Turns the symbols that other keyboards and input methods type into the ones
  Elixir reads, when Enter is pressed:

      String.length（“日本語”）   ->   String.length("日本語")
      x ＝ ١٢ + ٣                ->   x = 12 + 3

  Covered: full-width forms (`（ ） ＝ ， ｜ １ ａ`), CJK and Arabic punctuation
  (`、 。 「 」 【 】 ، ؛ ؟`), curly quotes, digits of other scripts (Arabic, Persian,
  Devanagari, Thai, ...), and the invisible characters that come along when code
  is pasted from a web page (no-break space, zero-width space).

  Two rules keep it safe:

    * code that Elixir can already parse is never changed;
    * text inside quotes, sigils, comments, shell commands and file names is never
      changed.

  `eli_plain_symbols = false` turns it off.
  """

  alias Eli.{Command, Evaluator, Highlighter}

  @double [?“, ?”, ?„, ?＂]
  @single [?‘, ?’, ?＇]

  @symbols %{
    0x00A0 => " ",
    0x3000 => " ",
    0x200B => "",
    0xFEFF => "",
    ?、 => ",",
    ?。 => ".",
    ?「 => "[",
    ?」 => "]",
    ?【 => "[",
    ?】 => "]",
    ?《 => "<",
    ?》 => ">",
    0x060C => ",",
    0x061B => ";",
    0x061F => "?",
    0x066A => "%",
    0x066B => ".",
    0x066C => "_"
  }

  # The zero of each script; the other nine digits follow it.
  @zeros [0x0660, 0x06F0, 0x07C0, 0x0966, 0x09E6, 0x0A66, 0x0AE6, 0x0B66, 0x0BE6, 0x0C66] ++
           [0x0CE6, 0x0D66, 0x0E50, 0x0ED0, 0x0F20, 0x1040, 0x17E0, 0x1810]

  # These change how the text after them is read, so it has to be read again.
  @rereads [?＃, ?？, ?～]

  @doc "`text` with plain symbols where Elixir needs them (unchanged if nothing is to be done)."
  @spec code(String.t()) :: String.t()
  def code(text) do
    if String.valid?(text) and Enum.any?(String.to_charlist(text), &foreign?/1),
      do: text |> start() |> body(),
      else: text
  end

  defp foreign?(c),
    do: c >= 0xA0 and (c in @double or c in @single or symbol(c) != nil or digit(c) != nil)

  # `％time`, `！ls` and `x ＝ ！ls` decide whether this is Elixir at all.
  defp start(text) do
    text =
      Regex.replace(~r/\A(\s*)([％！])/u, text, fn _, space, c ->
        space <> if(c == "％", do: "%", else: "!")
      end)

    Regex.replace(~r/\A(\s*[a-z_][A-Za-z0-9_]*\s*)[=＝](\s*)[!！]/u, text, "\\1=\\2!")
  end

  defp body(text) do
    code =
      case Command.parse(text) do
        :code -> text
        {:magic, name, arg} when name in ["time", "timeit"] -> arg
        {:magic, "chars", arg} -> "[" <> arg <> "\n]"
        _ -> nil
      end

    if code == nil or Evaluator.status(code) == :complete, do: text, else: rewrite(text)
  end

  defp rewrite(text), do: text |> Highlighter.tokenize() |> walk(:none, [])

  # `before` says what the last characters were: part of a `:name`, of a `:number`
  # or `:none`. A digit that belongs to a name (`س١`) is fine as it is.
  defp walk([], _before, out), do: IO.iodata_to_binary(out)

  defp walk([{:default, <<c::utf8, rest::binary>>} | tokens], before, out) do
    tokens = if rest == "", do: tokens, else: [{:default, rest} | tokens]

    cond do
      c in @double -> quoted(?", @double, tokens, out)
      c in @single -> quoted(?', @single, tokens, out)
      c in @rereads -> rewrite(IO.iodata_to_binary([out, symbol(c), text_of(tokens)]))
      plain = symbol(c) -> walk(tokens, kind(plain, before), [out, plain])
      (plain = digit(c)) && before != :name -> walk(tokens, :number, [out, plain])
      true -> walk(tokens, kind(<<c::utf8>>, before), [out, <<c::utf8>>])
    end
  end

  defp walk([{class, text} | tokens], _before, out) do
    before =
      case class do
        :number ->
          :number

        c
        when c in [
               :ws,
               :operator,
               :punct,
               :string,
               :sigil,
               :comment,
               :shell,
               :interpolation,
               :key
             ] ->
          :none

        _ ->
          :name
      end

    walk(tokens, before, [out, text])
  end

  defp kind(<<c, _::binary>>, before) when c in ?0..?9,
    do: if(before == :name, do: :name, else: :number)

  defp kind("_", before), do: if(before == :number, do: :number, else: :name)
  defp kind(text, _before), do: if(text =~ ~r/\A[\p{L}\p{M}\p{N}]/u, do: :name, else: :none)

  # A string in curly or full-width quotes. Plain quotes inside it are escaped;
  # an odd number of them means one of them is the closing quote.
  defp quoted(plain, family, tokens, out) do
    rest = text_of(tokens)
    plain = <<plain>>

    with {inner, rest} <- split_at_quote(rest, family, ""),
         true <- rem(inner |> unescaped(plain) |> length(), 2) == 0 do
      inner = if inner =~ "\#{", do: inner, else: escape(inner, plain)
      rewrite(IO.iodata_to_binary([out, plain, inner, plain, rest]))
    else
      _ -> rewrite(IO.iodata_to_binary([out, plain, rest]))
    end
  end

  defp split_at_quote("", _family, _acc), do: nil

  defp split_at_quote(<<c::utf8, rest::binary>>, family, acc) do
    if c in family, do: {acc, rest}, else: split_at_quote(rest, family, acc <> <<c::utf8>>)
  end

  defp unescaped(text, quote_mark), do: Regex.scan(~r/(?<!\\)#{quote_mark}/, text)

  defp escape(text, quote_mark),
    do: Regex.replace(~r/(?<!\\)#{quote_mark}/, text, "\\\\" <> quote_mark)

  defp text_of(tokens), do: tokens |> Enum.map(&elem(&1, 1)) |> IO.iodata_to_binary()

  # The full-width forms are ASCII, moved up by 0xFEE0.
  defp symbol(c) when c in 0xFF01..0xFF5E, do: <<c - 0xFEE0>>
  defp symbol(c), do: Map.get(@symbols, c)

  for zero <- @zeros do
    defp digit(c) when c in unquote(zero)..unquote(zero + 9), do: <<c - unquote(zero) + ?0>>
  end

  defp digit(_), do: nil
end
