defmodule Eli.Buffer do
  @moduledoc """
  A multi-line text buffer with a cursor, stored as the text left and right of
  the cursor. Pure and grapheme aware; the editor draws it.
  """

  defstruct left: "", right: ""

  @type t :: %__MODULE__{left: String.t(), right: String.t()}

  @spec new(String.t()) :: t
  def new(text \\ ""), do: %__MODULE__{left: text, right: ""}

  def text(%__MODULE__{left: l, right: r}), do: l <> r

  def to_end(b), do: new(text(b))
  def to_start(b), do: %__MODULE__{left: "", right: text(b)}

  def insert(%__MODULE__{} = b, str), do: %{b | left: b.left <> str}

  def backspace(%__MODULE__{left: left} = b) do
    {init, _last} = String.split_at(left, -1)
    %{b | left: init}
  end

  def delete(%__MODULE__{right: right} = b) do
    {_first, rest} = String.split_at(right, 1)
    %{b | right: rest}
  end

  def left(%__MODULE__{left: left, right: right} = b) do
    {init, last} = String.split_at(left, -1)
    %{b | left: init, right: last <> right}
  end

  def right(%__MODULE__{left: left, right: right} = b) do
    {first, rest} = String.split_at(right, 1)
    %{b | left: left <> first, right: rest}
  end

  @doc "Move to the start of the current line."
  def home(%__MODULE__{left: left, right: right}) do
    {kept, current} = split_last_line(left)
    %__MODULE__{left: kept, right: current <> right}
  end

  @doc "Move to the end of the current line."
  def end_of_line(%__MODULE__{left: left, right: right}) do
    {line, rest} = split_first_line(right)
    %__MODULE__{left: left <> line, right: rest}
  end

  @doc "Returns `{lines, row, col}` with the cursor position (0-based, in graphemes)."
  def position(%__MODULE__{left: left} = b) do
    left_lines = String.split(left, "\n")
    {String.split(text(b), "\n"), length(left_lines) - 1, String.length(List.last(left_lines))}
  end

  @doc "Move up one line; `:edge` if already on the first line."
  def up(%__MODULE__{} = b) do
    {lines, row, col} = position(b)
    if row == 0, do: :edge, else: {:ok, put_position(lines, row - 1, col)}
  end

  @doc "Move down one line; `:edge` if already on the last line."
  def down(%__MODULE__{} = b) do
    {lines, row, col} = position(b)
    if row == length(lines) - 1, do: :edge, else: {:ok, put_position(lines, row + 1, col)}
  end

  defp put_position(lines, row, col) do
    col = min(col, String.length(Enum.at(lines, row)))
    {before_rows, _} = Enum.split(lines, row)
    offset = Enum.reduce(before_rows, col, fn l, acc -> acc + String.length(l) + 1 end)
    {l, r} = lines |> Enum.join("\n") |> String.split_at(offset)
    %__MODULE__{left: l, right: r}
  end

  # -- words ---------------------------------------------------------------------

  def word_left(%__MODULE__{left: left, right: right} = b) do
    new_left = strip_word_end(left)
    moved = String.slice(left, String.length(new_left)..-1//1)
    %{b | left: new_left, right: moved <> right}
  end

  def word_right(%__MODULE__{left: left, right: right} = b) do
    [moved] = Regex.run(~r/\A\s*(?:\w+|[^\w\s]+)?/u, right)
    {_, rest} = String.split_at(right, String.length(moved))
    %{b | left: left <> moved, right: rest}
  end

  def kill_word(%__MODULE__{left: left} = b), do: %{b | left: strip_word_end(left)}

  @doc "Delete the word after the cursor (Alt-D, Ctrl-Delete)."
  def kill_word_forward(%__MODULE__{right: right} = b) do
    [gone] = Regex.run(~r/\A\s*(?:\w+|[^\w\s]+)?/u, right)
    %{b | right: binary_part(right, byte_size(gone), byte_size(right) - byte_size(gone))}
  end

  defp strip_word_end(left) do
    left |> String.trim_trailing() |> then(&Regex.replace(~r/(?:\w+|[^\w\s]+)\z/u, &1, ""))
  end

  # -- kills ---------------------------------------------------------------------

  @doc "Delete to the end of the line (or the newline itself at end of line)."
  def kill_eol(%__MODULE__{right: "\n" <> rest} = b), do: %{b | right: rest}

  def kill_eol(%__MODULE__{right: right} = b) do
    {_line, rest} = split_first_line(right)
    %{b | right: rest}
  end

  @doc "Delete from the start of the line to the cursor."
  def kill_bol(%__MODULE__{left: left} = b) do
    {kept, _current} = split_last_line(left)
    %{b | left: kept}
  end

  # -- indentation -------------------------------------------------------------

  @doc "Insert a newline, keeping the indentation (plus two spaces after `do`, `->`, `(` ...)."
  def newline(%__MODULE__{left: left} = b) do
    {_, current} = split_last_line(left)
    indent = byte_size(current) - byte_size(String.trim_leading(current, " "))
    extra = if opens_block?(current), do: 2, else: 0
    insert(b, "\n" <> String.duplicate(" ", indent + extra))
  end

  defp opens_block?(line),
    do: Regex.match?(~r/(?:\bdo|->|[\(\[\{]|\b(?:else|rescue|catch|after))\s*\z/, line)

  @doc """
  Dedent a line that consists only of `end`, `else`, `rescue`, `catch`, `after`
  or a closing bracket.
  """
  def dedent(%__MODULE__{left: left, right: right} = b) do
    {kept, current} = split_last_line(left)
    at_eol? = right == "" or String.starts_with?(right, "\n")

    if at_eol? and Regex.match?(~r/\A {2,}(?:end|else|rescue|catch|after|[\)\]\}])\z/, current) do
      <<_::binary-size(2), keep::binary>> = current
      %{b | left: kept <> keep}
    else
      b
    end
  end

  # -- line helpers ------------------------------------------------------------

  # {everything up to and including the last "\n", text after it}
  defp split_last_line(text) do
    case :binary.matches(text, "\n") do
      [] ->
        {"", text}

      matches ->
        {pos, 1} = List.last(matches)
        {binary_part(text, 0, pos + 1), binary_part(text, pos + 1, byte_size(text) - pos - 1)}
    end
  end

  # {text up to (not including) the first "\n", the rest starting at "\n"}
  defp split_first_line(text) do
    case :binary.match(text, "\n") do
      :nomatch ->
        {text, ""}

      {pos, 1} ->
        {binary_part(text, 0, pos), binary_part(text, pos, byte_size(text) - pos)}
    end
  end
end
