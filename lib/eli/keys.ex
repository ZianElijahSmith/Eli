defmodule Eli.Keys do
  @moduledoc """
  Decodes raw terminal bytes into key events. Pure; no I/O.

  `next/1` returns:

    * `{:ok, key, rest}` - one key was decoded
    * `:incomplete`      - the input ends in the middle of a key (needs more bytes)
    * `:empty`           - no input

  When no more bytes come for an incomplete key, `flush/1` decides what it was
  (a lone ESC is the Escape key).

  Keys are `{:char, grapheme}`, `{:paste, text}` or one of the atoms
  `:enter :newline :tab :backspace :delete :up :down :left :right :home :end
  :word_left :word_right :page_up :page_down :kill_eol :kill_bol :kill_word
  :kill_word_forward :yank :undo :search :search_forward :cancel :escape :clear
  :interrupt :eof :ignore`.
  """

  @type key :: {:char, String.t()} | {:paste, String.t()} | atom

  @spec next(binary) :: {:ok, key, binary} | :incomplete | :empty
  def next(""), do: :empty

  # Bracketed paste: ESC [ 200 ~ ... ESC [ 201 ~
  def next(<<"\e[200~", rest::binary>>) do
    case :binary.split(rest, "\e[201~") do
      [text, tail] -> {:ok, {:paste, clean_paste(text)}, tail}
      [_] -> :incomplete
    end
  end

  def next(<<"\e[", rest::binary>>), do: csi(rest)
  def next(<<"\eO">>), do: :incomplete
  def next(<<"\eO", c, rest::binary>>), do: {:ok, ss3_key(c), rest}
  def next(<<"\e">>), do: :incomplete

  # ESC followed by a key: Alt (or "meta") combinations
  def next(<<"\e", c, rest::binary>>) when c in [?\r, ?\n], do: {:ok, :newline, rest}
  def next(<<"\e", c, rest::binary>>) when c in [127, 8], do: {:ok, :kill_word, rest}
  def next(<<"\e", ?b, rest::binary>>), do: {:ok, :word_left, rest}
  def next(<<"\e", ?f, rest::binary>>), do: {:ok, :word_right, rest}
  def next(<<"\e", ?d, rest::binary>>), do: {:ok, :kill_word_forward, rest}
  # Anything else after ESC: the Escape key, then that key (nothing is lost).
  def next(<<"\e", rest::binary>>), do: {:ok, :escape, rest}

  def next(<<c, rest::binary>>) when c in 0..31 or c == 127, do: {:ok, ctrl(c), rest}
  def next(<<c::utf8, rest::binary>>), do: {:ok, {:char, <<c::utf8>>}, rest}

  def next(<<_, rest::binary>> = bin) do
    if truncated_utf8?(bin), do: :incomplete, else: {:ok, :ignore, rest}
  end

  @doc """
  Decodes the start of input that `next/1` called `:incomplete` once it is clear
  no more bytes are coming: a lone ESC (or a broken escape sequence) is
  `:escape`, an unfinished paste is pasted as it is, a broken UTF-8 byte is
  skipped.
  """
  @spec flush(binary) :: {:ok, key, binary} | :empty
  def flush(""), do: :empty
  def flush(<<"\e[200~", text::binary>>), do: {:ok, {:paste, clean_paste(text)}, ""}
  def flush(<<"\e", rest::binary>>), do: {:ok, :escape, rest}
  def flush(<<_, rest::binary>>), do: {:ok, :ignore, rest}

  # -- CSI sequences: ESC [ params final ---------------------------------------

  defp csi(bin) do
    {params, rest} = take_params(bin, "")

    case rest do
      "" -> :incomplete
      <<final, tail::binary>> when final in 0x40..0x7E -> {:ok, csi_key(params, final), tail}
      <<_, tail::binary>> -> {:ok, :ignore, tail}
    end
  end

  defp take_params(<<c, rest::binary>>, acc) when c in 0x20..0x3F,
    do: take_params(rest, acc <> <<c>>)

  defp take_params(rest, acc), do: {acc, rest}

  defp csi_key(_, ?A), do: :up
  defp csi_key(_, ?B), do: :down
  defp csi_key(p, ?C), do: if(modified?(p), do: :word_right, else: :right)
  defp csi_key(p, ?D), do: if(modified?(p), do: :word_left, else: :left)
  defp csi_key(_, ?H), do: :home
  defp csi_key(_, ?F), do: :end
  defp csi_key("1", ?~), do: :home
  defp csi_key("7", ?~), do: :home
  defp csi_key("3", ?~), do: :delete
  # Ctrl-Delete / Alt-Delete
  defp csi_key(p, ?~) when p in ["3;5", "3;3"], do: :kill_word_forward
  defp csi_key("4", ?~), do: :end
  defp csi_key("8", ?~), do: :end
  defp csi_key("5", ?~), do: :page_up
  defp csi_key("6", ?~), do: :page_down
  defp csi_key(_, _), do: :ignore

  # ESC O x: arrows in "application" mode; rxvt sends ESC O c / d for Ctrl-Right/Left.
  defp ss3_key(?c), do: :word_right
  defp ss3_key(?d), do: :word_left
  defp ss3_key(?M), do: :enter
  defp ss3_key(c), do: csi_key("", c)

  # Ctrl (5) or Alt (3) modifier: ESC [ 1 ; 5 C (or ESC [ 5 C on some terminals)
  defp modified?(p), do: p in ["1;5", "1;3", "5", "3"]

  # -- control bytes ---------------------------------------------------------------

  defp ctrl(1), do: :home
  defp ctrl(2), do: :left
  defp ctrl(3), do: :interrupt
  defp ctrl(4), do: :eof
  defp ctrl(5), do: :end
  defp ctrl(6), do: :right
  defp ctrl(7), do: :cancel
  defp ctrl(8), do: :backspace
  defp ctrl(9), do: :tab
  defp ctrl(10), do: :newline
  defp ctrl(11), do: :kill_eol
  defp ctrl(12), do: :clear
  defp ctrl(13), do: :enter
  defp ctrl(14), do: :down
  defp ctrl(16), do: :up
  defp ctrl(18), do: :search
  defp ctrl(19), do: :search_forward
  defp ctrl(21), do: :kill_bol
  defp ctrl(23), do: :kill_word
  defp ctrl(25), do: :yank
  defp ctrl(31), do: :undo
  defp ctrl(127), do: :backspace
  defp ctrl(_), do: :ignore

  defp truncated_utf8?(<<b, rest::binary>>) when b in 0xC2..0xF4 do
    needed =
      cond do
        b >= 0xF0 -> 3
        b >= 0xE0 -> 2
        true -> 1
      end

    byte_size(rest) < needed and continuation_bytes?(rest)
  end

  defp truncated_utf8?(_), do: false

  defp continuation_bytes?(<<c, rest::binary>>) when c in 0x80..0xBF,
    do: continuation_bytes?(rest)

  defp continuation_bytes?(""), do: true
  defp continuation_bytes?(_), do: false

  @doc "Normalises pasted text: LF newlines, no tabs or control characters, valid UTF-8."
  def clean_paste(text) do
    text
    |> sanitize_utf8("")
    |> String.replace("\r\n", "\n")
    |> String.replace("\r", "\n")
    |> String.replace("\t", "  ")
    |> String.replace(~r/[\x00-\x09\x0B-\x1F\x7F]/, "")
  end

  defp sanitize_utf8("", acc), do: acc
  defp sanitize_utf8(<<c::utf8, rest::binary>>, acc), do: sanitize_utf8(rest, acc <> <<c::utf8>>)
  defp sanitize_utf8(<<_, rest::binary>>, acc), do: sanitize_utf8(rest, acc)
end
