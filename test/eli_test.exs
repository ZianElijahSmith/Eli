defmodule Eli.HighlighterTest do
  use ExUnit.Case, async: true
  alias Eli.Highlighter

  defp classes(src),
    do: src |> Highlighter.tokenize() |> Enum.reject(&(elem(&1, 0) in [:ws, :punct]))

  test "classifies common tokens" do
    assert classes("def foo(x), do: :ok # hi") == [
             {:macro, "def"},
             {:function, "foo"},
             {:identifier, "x"},
             {:key, "do:"},
             {:atom, ":ok"},
             {:comment, "# hi"}
           ]

    assert {:module, "Enum"} in classes("Enum.map(l, &(&1 * 2))")
    assert {:function, "map"} in classes("Enum.map(l, &(&1 * 2))")
    assert {:number, "0x1F"} in classes("0x1F")
    assert {:number, "1_000.5e-3"} in classes("1_000.5e-3")
    assert {:constant, "nil"} in classes("x == nil")
    assert {:keyword, "fn"} in classes("fn x -> x end")
    assert {:attribute, "@doc"} in classes("@doc \"x\"")
  end

  test "strings, interpolation and sigils" do
    assert classes(~S|"a #{b + 1} c"|) == [
             {:string, "\"a "},
             {:interpolation, "\#{"},
             {:identifier, "b"},
             {:operator, "+"},
             {:number, "1"},
             {:interpolation, "}"},
             {:string, " c\""}
           ]

    assert classes("~r/a\\/b/i") == [{:sigil, "~r/a\\/b/i"}]
    assert classes(~s|~s"""\nx\n"""|) == [{:sigil, ~s|~s"""\nx\n"""|}]
  end

  test "shell lines and magics" do
    assert [{:shell, "!ls -la"}] = Highlighter.tokenize("!ls -la")
    assert [{:shell, "files = !ls"}] = Highlighter.tokenize("files = !ls")
    assert [{:magic, "%time"}, {:ws, " "} | _] = Highlighter.tokenize("%time 1 + 1")
    # a map literal is code, not a magic
    assert {:key, "a:"} in Highlighter.tokenize("%{a: 1}")
  end

  test "tokens always reassemble to the input (fuzz, incl. invalid utf-8)" do
    alphabet = ~c"\"'#{}~:@%!?\\()[]<>|&=-+*/., \n\tabcXYZ019_" ++ [0xC3, 0xA9, 0xFF, 0x80]
    :rand.seed(:exsss, {1, 2, 3})

    for _ <- 1..3_000 do
      len = :rand.uniform(30)
      src = for _ <- 1..len, into: <<>>, do: <<Enum.random(alphabet)>>
      toks = Highlighter.tokenize(src)
      assert Enum.map_join(toks, &elem(&1, 1)) == src, "failed for #{inspect(src)}"
    end
  end

  test "render_lines gives one entry per logical line" do
    theme = Eli.Style.compile(Eli.Style.theme(:dark))
    lines = Highlighter.render_lines("a = \"x\ny\"\nb", theme)
    assert length(lines) == 3
    assert IO.iodata_to_binary(Enum.at(lines, 2)) == "b"
    # the colour of a string that spans lines is re-applied on each line
    assert IO.iodata_to_binary(Enum.at(lines, 1)) =~ "\e[32my\""
  end
end

defmodule Eli.KeysTest do
  use ExUnit.Case, async: true
  alias Eli.Keys

  defp all(bin, acc \\ []) do
    case Keys.next(bin) do
      {:ok, k, rest} -> all(rest, [k | acc])
      :empty -> Enum.reverse(acc)
      :incomplete -> Enum.reverse([:incomplete | acc])
    end
  end

  test "arrows, home/end, delete" do
    assert all("\e[A\e[B\e[C\e[D") == [:up, :down, :right, :left]
    assert all("\eOA\e[H\e[F\e[3~") == [:up, :home, :end, :delete]
    assert all("\e[1;5C\e[1;5D") == [:word_right, :word_left]
  end

  test "enter, alt-enter, control keys" do
    assert all("\r\e\r\n\x03\x04\x7f") ==
             [:enter, :newline, :newline, :interrupt, :eof, :backspace]
  end

  test "characters, utf-8 and truncated sequences" do
    assert all("aé€") == [{:char, "a"}, {:char, "é"}, {:char, "€"}]
    <<first::binary-size(2), _::binary>> = "€"
    assert all(first) == [:incomplete]
    assert all("\e") == [:incomplete]
    assert all("\e[") == [:incomplete]
  end

  test "bracketed paste keeps newlines and strips control characters" do
    assert all("\e[200~a\r\nb\tc\e[201~x") == [{:paste, "a\nb  c"}, {:char, "x"}]
    assert all("\e[200~abc") == [:incomplete]
  end
end

defmodule Eli.BufferTest do
  use ExUnit.Case, async: true
  alias Eli.Buffer

  defp buf(l, r \\ ""), do: %Buffer{left: l, right: r}

  test "editing" do
    b = Buffer.new("ab") |> Buffer.insert("é") |> Buffer.left() |> Buffer.backspace()
    assert {Buffer.text(b), b.left} == {"aé", "a"}
    assert Buffer.delete(buf("a", "bc")) == buf("a", "c")
    assert Buffer.right(buf("a", "bc")) == buf("ab", "c")
  end

  test "up/down move between lines keeping the column, `:edge` at the ends" do
    b = buf("one\ntw", "o\nthree")
    assert {:ok, up} = Buffer.up(b)
    assert up == buf("on", "e\ntwo\nthree")
    assert Buffer.up(up) == :edge
    assert {:ok, down} = Buffer.down(b)
    assert down == buf("one\ntwo\nth", "ree")
    assert Buffer.down(down) == :edge
    # a short target line clamps the column
    assert {:ok, short} = Buffer.up(buf("a\nlonger"))
    assert short == buf("a", "\nlonger")
  end

  test "home / end of line and kills" do
    assert Buffer.home(buf("a\nbc", "d")) == buf("a\n", "bcd")
    assert Buffer.end_of_line(buf("a\nb", "cd\ne")) == buf("a\nbcd", "\ne")
    assert Buffer.kill_eol(buf("a", "bc\nd")) == buf("a", "\nd")
    assert Buffer.kill_eol(buf("a", "\nd")) == buf("a", "d")
    assert Buffer.kill_bol(buf("a\nbc", "d")) == buf("a\n", "d")
  end

  test "word movement" do
    assert Buffer.word_left(buf("foo bar", "")) == buf("foo ", "bar")
    assert Buffer.word_left(buf("foo.bar", "")) == buf("foo.", "bar")
    assert Buffer.word_right(buf("", "foo bar")) == buf("foo", " bar")
    assert Buffer.kill_word(buf("foo bar  ", "x")) == buf("foo ", "x")
  end

  test "newline auto-indents and indents after block openers" do
    assert Buffer.newline(buf("  foo")).left == "  foo\n  "
    assert Buffer.newline(buf("if x do")).left == "if x do\n  "
    assert Buffer.newline(buf("  fn x ->")).left == "  fn x ->\n    "
    assert Buffer.newline(buf("foo(")).left == "foo(\n  "
  end

  test "typing `end` dedents" do
    assert Buffer.dedent(buf("if x do\n  y\n  end")).left == "if x do\n  y\nend"
    assert Buffer.dedent(buf("end")).left == "end"
    assert Buffer.dedent(buf("  end", " tail")).left == "  end"
  end
end

defmodule Eli.HistoryTest do
  use ExUnit.Case, async: false
  alias Eli.History

  test "multi-line entries and backslashes round-trip" do
    for text <- ["a", "a\nb", "x = \"\\n\"", "a\\\nb\\", "\\n", "é\n€"] do
      refute History.encode(text) =~ "\n"
      assert History.decode(History.encode(text)) == text
    end
  end

  test "persists to ELI_HISTORY" do
    path = Path.join(System.tmp_dir!(), "eli_hist_#{System.unique_integer([:positive])}")
    System.put_env("ELI_HISTORY", path)

    on_exit(fn ->
      System.delete_env("ELI_HISTORY")
      File.rm(path)
    end)

    entries = History.add([], "1 + 1", 10)
    entries = History.add(entries, "def f do\n  1\nend", 10)
    assert History.add(entries, "def f do\n  1\nend", 10) == entries
    assert History.load(10) == ["def f do\n  1\nend", "1 + 1"]
    assert History.load(1) == ["def f do\n  1\nend"]
    # Unix permission bits; on Windows the user's profile folder is what keeps it private.
    unless match?({:win32, _}, :os.type()),
      do: assert(Bitwise.band(File.stat!(path).mode, 0o777) == 0o600)
  end
end

defmodule Eli.CommandTest do
  use ExUnit.Case, async: true
  alias Eli.{Command, Evaluator}

  test "parse" do
    assert Command.parse("1 + 1") == :code
    assert Command.parse("!ls -la") == {:shell, "ls -la"}
    assert Command.parse("files = !ls") == {:capture, "files", "ls"}
    assert Command.parse("%time Enum.sum(1..3)") == {:magic, "time", "Enum.sum(1..3)"}
    assert Command.parse("%cd") == {:magic, "cd", ""}
    assert Command.parse("exit") == {:magic, "exit", ""}
    # these stay Elixir
    assert Command.parse("%{a: 1}") == :code
    assert Command.parse("%URI{}") == :code
    assert Command.parse("!is_nil(x)") == :code
    assert Command.parse("!Enum.empty?([])") == :code
    assert Command.parse("ok = !is_nil(x)") == :code
    assert Command.parse("!!x") == :code
    # ... but ordinary commands are shell
    assert Command.parse("!python3.11 x.py") == {:shell, "python3.11 x.py"}
    assert Command.parse("!./run.sh") == {:shell, "./run.sh"}
  end

  test "completeness" do
    for code <- ["foo(", "if x do", "[1,", "\"abc", "x = 1 +", "fn x ->", "%{a: ", "'''\nabc"] do
      assert Evaluator.status(code) == :incomplete, "status(#{inspect(code)})"
    end

    for code <- ["1 + 1", "", "x = [1, 2]", "if x, do: 1"] do
      assert Evaluator.status(code) == :complete, "status(#{inspect(code)})"
    end

    assert Evaluator.status("1 +* 2)") == :error
    refute Command.incomplete?("!echo \"unterminated")
    assert Command.incomplete?("def f do")
  end

  test "evaluator keeps variables, imports and aliases between inputs" do
    env = Evaluator.new_env()
    {:ok, 1, b, env} = Evaluator.eval("x = 1", [], env)
    {:ok, 2, b, env} = Evaluator.eval("y = x + 1", b, env)
    {:ok, _, b, env} = Evaluator.eval("alias Enum, as: E", b, env)
    {:ok, 6, _b, _env} = Evaluator.eval("E.sum([x, y, 3])", b, env)
    assert {:error, msg} = Evaluator.eval("1 / 0", [], env)
    assert msg =~ "ArithmeticError"
    assert {:error, msg} = Evaluator.eval("nope(", [], env)
    assert msg =~ "TokenMissingError"
  end
end
