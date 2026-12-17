defmodule Eli.Chars do
  @moduledoc """
  Explains what a text is made of (the `%chars` command): every character with its
  code points, bytes and script, and the things that can't be seen - letters that
  only look alike, accents stored as separate characters, invisible characters.
  """

  alias Eli.{Style, Width}

  @max_rows 60

  # First and last code point of the blocks of the larger scripts.
  @scripts [
    {"Latin", 0x0041, 0x024F},
    {"Latin", 0x0250, 0x02AF},
    {"Greek", 0x0370, 0x03FF},
    {"Cyrillic", 0x0400, 0x052F},
    {"Armenian", 0x0530, 0x058F},
    {"Hebrew", 0x0590, 0x05FF},
    {"Arabic", 0x0600, 0x06FF},
    {"Syriac", 0x0700, 0x074F},
    {"Arabic", 0x0750, 0x077F},
    {"Thaana", 0x0780, 0x07BF},
    {"N'Ko", 0x07C0, 0x07FF},
    {"Arabic", 0x08A0, 0x08FF},
    {"Devanagari", 0x0900, 0x097F},
    {"Bengali", 0x0980, 0x09FF},
    {"Gurmukhi", 0x0A00, 0x0A7F},
    {"Gujarati", 0x0A80, 0x0AFF},
    {"Oriya", 0x0B00, 0x0B7F},
    {"Tamil", 0x0B80, 0x0BFF},
    {"Telugu", 0x0C00, 0x0C7F},
    {"Kannada", 0x0C80, 0x0CFF},
    {"Malayalam", 0x0D00, 0x0D7F},
    {"Sinhala", 0x0D80, 0x0DFF},
    {"Thai", 0x0E00, 0x0E7F},
    {"Lao", 0x0E80, 0x0EFF},
    {"Tibetan", 0x0F00, 0x0FFF},
    {"Myanmar", 0x1000, 0x109F},
    {"Georgian", 0x10A0, 0x10FF},
    {"Hangul", 0x1100, 0x11FF},
    {"Ethiopic", 0x1200, 0x139F},
    {"Cherokee", 0x13A0, 0x13FF},
    {"Khmer", 0x1780, 0x17FF},
    {"Mongolian", 0x1800, 0x18AF},
    {"Latin", 0x1E00, 0x1EFF},
    {"Greek", 0x1F00, 0x1FFF},
    {"Hiragana", 0x3041, 0x309F},
    {"Katakana", 0x30A0, 0x30FF},
    {"Bopomofo", 0x3100, 0x312F},
    {"Hangul", 0x3130, 0x318F},
    {"Katakana", 0x31F0, 0x31FF},
    {"Han", 0x3400, 0x4DBF},
    {"Han", 0x4E00, 0x9FFF},
    {"Hangul", 0xA960, 0xA97F},
    {"Hangul", 0xAC00, 0xD7FF},
    {"Han", 0xF900, 0xFAFF},
    {"Hebrew", 0xFB1D, 0xFB4F},
    {"Arabic", 0xFB50, 0xFDFF},
    {"Arabic", 0xFE70, 0xFEFC},
    {"Latin", 0xFF21, 0xFF5A},
    {"Katakana", 0xFF66, 0xFF9F},
    {"Hangul", 0xFFA0, 0xFFDC},
    {"Han", 0x20000, 0x3FFFD}
  ]

  # Letters that look like a Latin one.
  @lookalikes Map.new(
                Enum.zip(~c"АВЕЅІЈКМНОРСТУХасеоріјѕухһԁԛԝӏ", ~c"ABESIJKMHOPCTYXaceopijsyxhdqwl") ++
                  Enum.zip(~c"ΑΒΕΖΗΙΚΜΝΟΡΤΥΧονν", ~c"ABEZHIKMNOPTYXovv") ++
                  Enum.zip(~c"ՕօԼհոսց", ~c"OoLhnug")
              )

  @invisible %{
    0x00A0 => "no-break space",
    0x00AD => "soft hyphen",
    0x034F => "combining grapheme joiner",
    0x061C => "Arabic letter mark",
    0x200B => "zero-width space",
    0x200C => "zero-width non-joiner",
    0x200D => "zero-width joiner",
    0x200E => "left-to-right mark",
    0x200F => "right-to-left mark",
    0x202A => "left-to-right embedding",
    0x202B => "right-to-left embedding",
    0x202C => "end of direction change",
    0x202D => "left-to-right override",
    0x202E => "right-to-left override",
    0x202F => "narrow no-break space",
    0x2060 => "word joiner",
    0x2066 => "left-to-right isolate",
    0x2067 => "right-to-left isolate",
    0x2068 => "first strong isolate",
    0x2069 => "end of isolate",
    0x3000 => "full-width space",
    0xFE0E => "text style selector",
    0xFE0F => "emoji style selector",
    0xFEFF => "byte order mark"
  }

  @control %{
    0 => "\\0",
    7 => "\\a",
    8 => "\\b",
    9 => "\\t",
    10 => "\\n",
    11 => "\\v",
    12 => "\\f",
    13 => "\\r",
    27 => "\\e"
  }

  @doc "The script of a letter (`\"Cyrillic\"`), or `nil` for one outside the larger scripts."
  @spec script(non_neg_integer) :: String.t() | nil
  for {name, first, last} <- @scripts do
    def script(c) when c in unquote(first)..unquote(last), do: unquote(name)
  end

  def script(_), do: nil

  @doc "Is this code point a letter?"
  def letter?(c) when c in ?a..?z or c in ?A..?Z, do: true
  def letter?(c) when c < 0xAA or c in 0xD800..0xDFFF or c > 0x10FFFF, do: false
  def letter?(c), do: <<c::utf8>> =~ ~r/\A\p{L}/u

  @doc """
  The report for a list of values (strings, charlists, atoms or code points). Two
  values are also compared. `theme` is compiled (`Eli.Style.compile/1`); notes are
  wrapped to `cols` columns.
  """
  @spec report([term], map, pos_integer) :: {:ok, iodata} | :error
  def report(values, theme, cols \\ 80)
  def report([], _theme, _cols), do: :error

  def report(values, theme, cols) do
    texts = Enum.map(values, &to_text/1)

    if :error in texts do
      :error
    else
      parts = Enum.map(texts, &describe(&1, theme, cols))

      compared =
        with [a, b] <- texts,
             do: [[paint("Compared", theme), "\n", wrap(compare(a, b), cols)]],
             else: (_ -> [])

      {:ok, Enum.intersperse(parts ++ compared, "\n")}
    end
  end

  defp to_text(v) when is_binary(v), do: v
  defp to_text(v) when is_atom(v), do: Atom.to_string(v)

  defp to_text(v) when is_integer(v) and (v in 0..0xD7FF or v in 0xE000..0x10FFFF),
    do: <<v::utf8>>

  defp to_text([_ | _] = v) do
    List.to_string(v)
  rescue
    _ -> :error
  end

  defp to_text(_), do: :error

  # -- one text ----------------------------------------------------------------------

  defp describe(text, theme, cols) do
    chars = String.graphemes(text)
    shown = Enum.take(chars, @max_rows)
    points = Enum.map(shown, &points/1)

    rows =
      for {{char, points}, i} <- shown |> Enum.zip(points) |> Enum.with_index(1) do
        [Integer.to_string(i), visible(char, points), codes(points), hex(char), what(points)]
      end

    count =
      "#{plural(length(chars), "character")}, #{plural(count_points(text), "code point")}, #{plural(byte_size(text), "byte")}"

    more = length(chars) - length(shown)

    [
      [inspect(text, printable_limit: 60), "  ", paint(count, theme), "\n"],
      if(rows == [],
        do: [],
        else: table([["#", "char", "code point", "bytes", "what it is"] | rows], theme)
      ),
      if(more > 0,
        do: [paint("  ... and #{plural(more, "more character")}", theme), "\n"],
        else: []
      ),
      for(note <- notes(text, chars), do: wrap("! " <> note, cols))
    ]
  end

  defp table([head | _] = rows, theme) do
    widths =
      for i <- 0..(length(head) - 2),
          do: rows |> Enum.map(&(&1 |> Enum.at(i) |> Width.of())) |> Enum.max() |> min(30)

    for {row, n} <- Enum.with_index(rows) do
      {cells, [last]} = Enum.split(row, -1)

      line = [
        "  ",
        Enum.map(Enum.zip(cells, widths), fn {cell, w} -> pad(cell, w) <> "  " end),
        last
      ]

      [if(n == 0, do: paint(IO.iodata_to_binary(line), theme), else: line), "\n"]
    end
  end

  defp pad(text, width), do: text <> String.duplicate(" ", max(width - Width.of(text), 0))

  defp paint(text, theme), do: Style.paint(text, theme[:info])

  # Indented by two columns, broken between words.
  defp wrap(text, cols) do
    {lines, last} =
      text
      |> String.split(" ")
      |> Enum.reduce({[], ""}, fn
        word, {lines, ""} ->
          {lines, word}

        word, {lines, line} ->
          longer = line <> " " <> word
          if Width.of(longer) + 2 < cols, do: {lines, longer}, else: {[line | lines], word}
      end)

    for line <- Enum.reverse([last | lines]), do: ["  ", line, "\n"]
  end

  defp points(<<c::utf8, rest::binary>>), do: [c | points(rest)]
  defp points(<<byte, rest::binary>>), do: [{:invalid, byte} | points(rest)]
  defp points(""), do: []

  defp count_points(text), do: text |> points() |> length()

  defp codes(points) do
    Enum.map_join(points, " ", fn
      {:invalid, _} -> "-"
      c -> code(c)
    end)
  end

  defp code(c), do: "U+" <> (c |> Integer.to_string(16) |> String.pad_leading(4, "0"))

  defp hex(char),
    do:
      for(<<b <- char>>, do: b |> Integer.to_string(16) |> String.pad_leading(2, "0"))
      |> Enum.join(" ")

  # Something to see for every character.
  defp visible(char, [c]) when is_integer(c) do
    cond do
      Map.has_key?(@control, c) -> @control[c]
      c < 0x20 or c in 0x7F..0x9F or Map.has_key?(@invisible, c) -> "-"
      c == ?\s -> "' '"
      mark?(c) -> "◌" <> char
      true -> char
    end
  end

  defp visible(_char, [{:invalid, _}]), do: "-"
  defp visible(char, _points), do: char

  defp what([c]), do: name(c)
  defp what(points), do: points |> Enum.map(&name/1) |> Enum.join(" + ")

  defp name({:invalid, _}), do: "not valid UTF-8"

  defp name(c) do
    char = <<c::utf8>>

    cond do
      name = @invisible[c] -> name <> " (invisible)"
      c == ?\s -> "space"
      c < 0x20 or c in 0x7F..0x9F -> "control character"
      c in 0xFF01..0xFF5E -> "full-width form of " <> <<c - 0xFEE0>>
      mark?(c) -> join(if(c not in 0x0300..0x036F, do: script(c)), "combining mark")
      letter?(c) and script(c) == "Han" -> "Han character (Chinese, kanji)"
      letter?(c) -> join(script(c), "letter")
      c in ?0..?9 -> "digit"
      char =~ ~r/\A\p{Nd}/u -> join(script(c), "digit")
      char =~ ~r/\A\p{N}/u -> "number"
      char =~ ~r/\A\p{P}/u -> "punctuation"
      char =~ ~r/\A\p{Z}/u -> "space (not the ordinary one)"
      c in 0x1F000..0x1FAFF -> "emoji or pictograph"
      true -> "symbol"
    end
  end

  defp join(nil, word), do: word
  defp join(script, word), do: script <> " " <> word

  defp mark?(c), do: c >= 0x0300 and <<c::utf8>> =~ ~r/\A\p{M}/u

  # -- what can't be seen --------------------------------------------------------------

  defp notes(text, chars) do
    points = points(text)

    if String.valid?(text) do
      List.flatten([lookalike_notes(text), accent_note(text, chars), invisible_note(points)])
    else
      [
        "Some bytes are not valid UTF-8, so this is not a proper string (String.valid?/1 is false)."
      ]
    end
  end

  # A word with letters of two scripts, or one that could be read as Latin throughout.
  defp lookalike_notes(text) do
    letters = text |> String.to_charlist() |> Enum.filter(&letter?/1)
    all_alike? = length(letters) > 1 and Enum.all?(letters, &Map.has_key?(@lookalikes, &1))

    suspects =
      ~r/\p{L}+/u
      |> Regex.scan(text)
      |> Enum.flat_map(fn [word] ->
        word = String.to_charlist(word)

        if all_alike? or Enum.any?(word, &(script(&1) == "Latin")),
          do: Enum.filter(word, &Map.has_key?(@lookalikes, &1)),
          else: []
      end)
      |> Enum.uniq()

    for c <- suspects,
        do:
          "#{<<c::utf8>>} (#{code(c)}) is a #{script(c)} letter. It looks like the Latin #{<<@lookalikes[c]::utf8>>} but is not equal to it."
  end

  defp accent_note(text, chars) do
    if String.normalize(text, :nfc) == text do
      []
    else
      example = Enum.find(chars, &(String.normalize(&1, :nfc) != &1))

      "#{example} is stored as #{plural(example |> points() |> length(), "code point")}; the usual form is " <>
        "#{example |> String.normalize(:nfc) |> points() |> codes()}. String.normalize(text, :nfc) converts it."
    end
  end

  # The joiners inside emoji and the style selectors are doing their job there.
  defp invisible_note(points) do
    hidden =
      points
      |> Enum.filter(
        &(Map.has_key?(@invisible, &1) and &1 not in [0x200C, 0x200D, 0xFE0E, 0xFE0F, 0x3000])
      )
      |> Enum.uniq()

    if hidden == [],
      do: [],
      else:
        "Can't be seen: " <>
          Enum.map_join(hidden, ", ", &"#{@invisible[&1]} (#{code(&1)})") <> "."
  end

  # -- two texts -----------------------------------------------------------------------

  defp compare(same, same), do: "They are equal."

  defp compare(a, b) do
    cond do
      not (String.valid?(a) and String.valid?(b)) ->
        "They are different."

      String.equivalent?(a, b) ->
        "They look the same but are not equal (==): the accents are stored differently. " <>
          "String.normalize(text, :nfc) on both makes them equal; String.equivalent?/2 says true."

      plain_look(a) == plain_look(b) ->
        "They look the same but are not equal (==). " <> first_difference(a, b)

      true ->
        "They are different. " <> first_difference(a, b)
    end
  end

  # The text as the eye reads it: lookalikes as Latin letters, nothing invisible.
  defp plain_look(text) do
    for c <- text |> String.normalize(:nfkc) |> String.to_charlist(),
        not (Map.has_key?(@invisible, c) and c not in [0x00A0, 0x3000]),
        do: Map.get(@lookalikes, c, c)
  end

  defp first_difference(a, b), do: first_difference(String.graphemes(a), String.graphemes(b), 1)

  defp first_difference([same | a], [same | b], i), do: first_difference(a, b, i + 1)

  defp first_difference([], [extra | _], i),
    do: "Only the second has character #{i}: #{full(extra)}."

  defp first_difference([extra | _], [], i),
    do: "Only the first has character #{i}: #{full(extra)}."

  defp first_difference([x | _], [y | _], i),
    do: "First difference, character #{i}: #{full(x)} and #{full(y)}."

  defp full(char) do
    points = points(char)
    "#{visible(char, points)} #{codes(points)} (#{what(points)})"
  end

  defp plural(1, word), do: "1 " <> word
  defp plural(n, word), do: "#{n} #{word}s"
end
