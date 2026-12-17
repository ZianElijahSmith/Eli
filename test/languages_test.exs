defmodule Eli.PlainTest do
  use ExUnit.Case, async: true
  alias Eli.Plain

  test "full-width, CJK and Arabic symbols outside quotes" do
    assert Plain.code("String.length（\"abc\"）") == "String.length(\"abc\")"
    assert Plain.code("x ＝ １ ＋ ２") == "x = 1 + 2"
    assert Plain.code("[1、2，3، 4]") == "[1,2,3, 4]"
    assert Plain.code("【1, 2】") == "[1, 2]"
    assert Plain.code("「1」 ++ [2]") == "[1] ++ [2]"
    assert Plain.code("[1] ｜＞ hd") == "[1] |> hd"
    assert Plain.code("x　=　1") == "x = 1"
    assert Plain.code("x = 1") == "x = 1"
    assert Plain.code("x​ = 1") == "x = 1"
    assert Plain.code("f（a） ＃ done（1）") == "f(a) # done（1）"
  end

  test "digits of other scripts" do
    assert Plain.code("١٢ + ٣") == "12 + 3"
    assert Plain.code("٣٫١٤ * ۲") == "3.14 * 2"
    assert Plain.code("१०० + ๕") == "100 + 5"
    # part of a name, where Elixir allows them
    assert Plain.code("س١ ＋ ١") == "س١ + 1"
  end

  test "curly and full-width quotes" do
    assert Plain.code("“你好”") == ~s("你好")
    assert Plain.code("＂a＂ <> ”b”") == ~s("a" <> "b")
    assert Plain.code("“say \"hi\"”") == ~S("say \"hi\"")
    assert Plain.code("“（ ＝ ，”") == ~s("（ ＝ ，")
    assert Plain.code("“a\" <> “b”") == ~s("a" <> "b")
    assert Plain.code("“a \#{x} b”") == "\"a \#{x} b\""
  end

  test "text in quotes, sigils and comments is kept" do
    for code <- [
          "\"（＝）\"",
          "\"（＝）",
          "~s(，。)",
          "x = 1 # （１）",
          "?（",
          ":\"（\"",
          "%{\"，\" => ~c\"１\"}",
          "'''\n（\n'''"
        ] do
      assert Plain.code(code) == code
    end

    assert Plain.code("f（\"（\", ~s(，)） # ＝") == "f(\"（\", ~s(，)) # ＝"
    assert Plain.code("\"\#{f（１）}（\"") == "\"\#{f(1)}（\""
  end

  test "code that is valid already is never changed" do
    for code <- ["س١ = 1", "名前 = \"太郎\"", "été = ~s(é)", "%{犬: 2}", "x = 1", ""],
        do: assert(Plain.code(code) == code)
  end

  test "commands" do
    assert Plain.code("％time f（1）") == "%time f(1)"
    assert Plain.code("%chars “（”") == "%chars \"（\""
    assert Plain.code("！echo （１）") == "!echo （１）"
    assert Plain.code("x ＝ ！echo （１）") == "x = !echo （１）"
    assert Plain.code("%cd （dir）") == "%cd （dir）"
    assert Plain.code("%{“a” => 1}") == "%{\"a\" => 1}"
  end

  test "invalid UTF-8 and unfinished code do not crash" do
    assert Plain.code(<<0xFF, "（">>) == <<0xFF, "（">>

    for code <- ["“", "“abc", "＂", "f（", "＃", "～", "？", "‘", "“\#{"],
        do: assert(is_binary(Plain.code(code)))
  end

  test "every full-width ASCII symbol becomes plain, whatever surrounds it" do
    for c <- 0xFF01..0xFF5E, before <- ["", "a ", "1 "] do
      plain = Plain.code(before <> <<c::utf8>> <> " ，")
      refute plain == before <> <<c::utf8>> <> " ，"
    end
  end
end

defmodule Eli.CharlistTest do
  use ExUnit.Case, async: true
  alias Eli.Charlist

  test "writing is recognised" do
    for text <- [
          "日本",
          "こんにちは",
          "東京タワー",
          "안녕",
          "Привет",
          "مرحبا",
          "Γειά σου",
          "café",
          "日本 2026",
          "你好，世界"
        ],
        do: assert(Charlist.text(String.to_charlist(text)) == text)
  end

  test "numbers are left alone" do
    for list <- [
          [1, 2, 3],
          [200, 201, 404],
          [1000, 2000, 3000],
          Enum.to_list(1050..1060),
          [26085],
          [],
          [1.5, 2],
          [26085, -1],
          [26085, 99_999_999],
          [0xD800, 0xD801],
          [1000, 1100, 1203],
          ~c"plain"
        ],
        do: assert(Charlist.text(list) == nil)
  end

  test "charlists inside other values" do
    assert Charlist.texts(~c"日本") == {:self, "日本"}
    assert Charlist.texts({:ok, [~c"a", ~c"日本", %{k: ~c"東京"}]}) == {:inside, ["日本", "東京"]}
    assert Charlist.texts({:ok, [1, 2]}) == nil
    assert Charlist.texts([1 | 2]) == nil
    assert Charlist.texts([26085, 26412 | 5]) == nil
    assert Charlist.texts(Enum.to_list(1..100_000)) == nil
  end
end

defmodule Eli.CharsTest do
  use ExUnit.Case, async: true
  alias Eli.Chars

  defp report(values, cols \\ 200) do
    {:ok, text} = Chars.report(values, %{}, cols)
    IO.iodata_to_binary(text)
  end

  test "counts, codes and scripts" do
    text = report(["日é"])
    assert text =~ "2 characters, 2 code points, 5 bytes"
    assert text =~ ~r/日 +U\+65E5 +E6 97 A5 +Han character/
    assert text =~ ~r/é +U\+00E9 +C3 A9 +Latin letter/
    refute text =~ "!"
  end

  test "accents stored apart" do
    text = report(["é"])
    assert text =~ "U+0065 U+0301"
    assert text =~ "Latin letter + combining mark"
    assert text =~ "the usual form is U+00E9"
  end

  test "letters that look alike" do
    assert report(["pаypal"]) =~ "(U+0430) is a Cyrillic letter. It looks like the Latin a"
    # ordinary Russian gets no warning
    refute report(["раз два"]) =~ "looks like"
  end

  test "invisible characters and invalid bytes" do
    assert report(["a​b"]) =~ "Can't be seen: zero-width space (U+200B)."
    assert report([<<"a", 0xFF>>]) =~ "not valid UTF-8"
    assert report(["\n"]) =~ ~r/\\n +U\+000A +0A +control character/
    # the joiner in an emoji is doing its job
    refute report(["👨‍👩‍👧"]) =~ "Can't be seen"
  end

  test "comparing two texts" do
    assert report(["a", "a"]) =~ "They are equal."
    assert report(["é", "é"]) =~ "look the same but are not equal (==): the accents"

    assert report(["pay", "pаy"]) =~
             "look the same but are not equal (==). First difference, character 2"

    assert report(["a​", "a"]) =~ "look the same"
    assert report(["abc", "abd"]) =~ "They are different. First difference, character 3"
    assert report(["ab", "abc"]) =~ "Only the second has character 3"
  end

  test "charlists, atoms and code points are text too; other values are not" do
    assert report([~c"日本", :日本]) =~ "They are equal."
    assert report([0x65E5]) =~ "Han character"
    assert report([""]) =~ "0 characters"

    for value <- [1.5, %{}, {1}, [:a, 1.0], -1, 0xD800],
        do: assert(Chars.report([value], %{}) == :error)

    assert Chars.report([], %{}) == :error
  end

  test "long texts are cut, notes are wrapped" do
    assert report([String.duplicate("a", 100)]) =~ "... and 40 more characters"
    lines = ["pаy", "pay"] |> report(50) |> String.split("\n")
    assert Enum.all?(lines, &(Eli.Width.of(&1) <= 50))
  end
end
