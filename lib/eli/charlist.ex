defmodule Eli.Charlist do
  @moduledoc """
  Finds the text in lists of numbers. Elixir prints `~c"日本"` as
  `[26085, 26412]`; Eli shows the text next to it.

  A list of numbers may of course be just numbers, so this only speaks up when the
  characters look like writing: all from one script (or one that is used together
  with it, like kanji and kana), and not a row of round or consecutive numbers.
  """

  alias Eli.Chars

  @max_length 1_000
  @max_texts 5
  @max_visits 2_000

  @doc """
  The texts in `value`: `{:self, text}` if it is a charlist itself, `{:inside, texts}`
  for charlists somewhere in it, or `nil`.
  """
  @spec texts(term) :: {:self, String.t()} | {:inside, [String.t()]} | nil
  def texts(value) do
    case text(value) do
      nil ->
        {found, _visits} = search([value], [], @max_visits)

        if found == [],
          do: nil,
          else: {:inside, found |> Enum.reverse() |> Enum.uniq() |> Enum.take(@max_texts)}

      text ->
        {:self, text}
    end
  end

  # Breadth first, so the outer charlists come before deeply nested ones.
  defp search([], found, visits), do: {found, visits}

  defp search(_queue, found, visits) when visits <= 0 or length(found) >= @max_texts,
    do: {found, 0}

  defp search(queue, found, visits) do
    {found, next, visits} =
      Enum.reduce(queue, {found, [], visits}, fn
        _value, {found, next, visits} when visits <= 0 ->
          {found, next, visits}

        value, {found, next, visits} ->
          case text(value) do
            nil -> {found, [parts(value) | next], visits - 1}
            text -> {[text | found], next, visits - 1}
          end
      end)

    search(next |> Enum.reverse() |> Enum.concat(), found, visits)
  end

  defp parts(value) when is_list(value),
    do: value |> first(@max_length, []) |> Enum.reject(&is_integer/1)

  defp parts(value) when is_tuple(value) and tuple_size(value) <= @max_length,
    do: Tuple.to_list(value)

  defp parts(%{__struct__: _}), do: []

  defp parts(value) when is_map(value),
    do: value |> Enum.take(@max_length) |> Enum.flat_map(&Tuple.to_list/1)

  defp parts(_value), do: []

  # Works on improper lists ([1 | 2]) too.
  defp first([head | tail], n, acc) when n > 0, do: first(tail, n - 1, [head | acc])
  defp first(_tail, _n, acc), do: Enum.reverse(acc)

  @doc "The text of a charlist with characters beyond ASCII, or `nil` if it looks like plain numbers."
  @spec text(term) :: String.t() | nil
  def text([a, b | _] = list) when is_integer(a) and is_integer(b) do
    if characters?(list, @max_length) and Enum.any?(list, &(&1 > 0x7F)) and not numbers?(list) and
         writing?(list),
       do: List.to_string(list)
  end

  def text(_), do: nil

  defp characters?([], _room), do: true

  defp characters?([c | rest], room)
       when room > 0 and (c in 0x20..0x7E or c in [?\n, ?\t] or c in 0xA0..0xD7FF),
       do: characters?(rest, room - 1)

  defp characters?([c | rest], room)
       when room > 0 and (c in 0xF900..0xFFFD or c in 0x1F000..0x3FFFD),
       do: characters?(rest, room - 1)

  defp characters?(_, _), do: false

  defp numbers?(list) do
    Enum.all?(list, &(rem(&1, 10) == 0)) or
      (length(list) > 2 and list |> Enum.zip(tl(list)) |> Enum.all?(fn {a, b} -> b == a + 1 end))
  end

  defp writing?(list) do
    letters = Enum.filter(list, &Chars.letter?/1)
    {ascii, other} = Enum.split_with(letters, &(&1 < 0x80))

    case other |> Enum.map(&(&1 |> Chars.script() |> family())) |> Enum.uniq() do
      ["Latin"] ->
        length(ascii) > length(other) and
          not Regex.match?(~r/\p{Ll}\p{Lu}/u, List.to_string(list))

      [script] ->
        script != nil

      _ ->
        false
    end
  end

  defp family(script) when script in ["Han", "Hiragana", "Katakana", "Hangul", "Bopomofo"],
    do: "East Asian"

  defp family(script), do: script
end
