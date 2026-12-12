defmodule Eli.DirTest do
  use ExUnit.Case, async: true
  import ExUnit.CaptureIO

  # Runs `code` like a session would (colour off) and returns what `dir` printed.
  defp run(code, setup \\ "") do
    env = Eli.Evaluator.new_env()
    binding = [eli_color: false]

    {binding, env} =
      if setup == "" do
        {binding, env}
      else
        {:ok, _, binding, env} = Eli.Evaluator.eval(setup, binding, env)
        {binding, env}
      end

    capture_io(fn ->
      case Eli.Evaluator.eval(code, binding, env) do
        {:ok, value, _, _} -> send(self(), {:value, value})
        {:error, message} -> send(self(), {:error, message})
      end
    end)
  end

  test "dir returns nothing for the shell to print" do
    run("dir Enum")
    assert_received {:value, :"do not show this result in output"}
  end

  test "a module lists its functions with signatures and summaries" do
    out = run("dir Enum")
    assert out =~ ~r/^Enum  module$/m
    assert out =~ "Functions for working with collections"
    assert out =~ ~r/^Functions \(\d+\)$/m
    assert out =~ ~r/^  map\(enumerable, fun\) +Returns a list where/m
    assert out =~ "h Enum: full docs."
  end

  test "a filter keeps matching names (string or regex)" do
    out = run(~S|dir Enum, "sort"|)
    assert out =~ ~r/Functions \(3 of \d+ match "sort"\)/
    assert out =~ "sort_by("
    refute out =~ "  map("

    out = run(~S|dir Enum, ~r/^map_/|)
    assert out =~ "map_join("
    refute out =~ "  map(enumerable"

    out = run(~S|dir Enum, "zzz"|)
    assert out =~ ~s|Nothing in Enum matches "zzz".|
  end

  test "a bad filter is an error" do
    run("dir Enum, 5")
    assert_received {:error, message}
    assert message =~ "the filter should be a string or a regex"
  end

  test "a function shows each arity with its spec and summary" do
    out = run("dir Enum.reduce")
    assert out =~ ~r/^Enum.reduce\/2  function$/m
    assert out =~ ~r/^Enum.reduce\/3  function$/m
    assert out =~ "@spec reduce("
    assert out =~ "Invokes fun for each element"
    assert out =~ "h Enum.reduce shows the full documentation"

    out = run("dir Enum.reduce/3")
    refute out =~ "Enum.reduce/2"
    assert out =~ "Enum.reduce/3"
  end

  test "default arguments are shown as one entry with all its arities" do
    out = run("dir String.split/2")
    assert out =~ "String.split/2,3"
  end

  test "wrong arity and misspelt names get help" do
    assert run("dir Enum.map/3") =~ "dir: Enum.map takes 2 arguments, not 3"

    out = run("dir Enum.mapp")
    assert out =~ "dir: Enum has no function or macro called mapp"
    assert out =~ "Did you mean: map"
  end

  test "an imported name resolves to its module" do
    assert run("dir is_atom") =~ "Kernel.is_atom/1  function"
    assert run("dir if") =~ "Kernel.if/2  macro"
    assert run("dir case") =~ "Kernel.SpecialForms.case/2  macro"
    assert run("dir h") =~ "IEx.Helpers.h/"
  end

  test "an unknown bare name says so" do
    assert run("dir nope") =~ "dir: nope is not a variable or an imported function"
  end

  test "a variable is looked at as a value, even if it shadows a function" do
    out = run("dir self", "self = %{a: 1}")
    assert out =~ "map, 1 key"
  end

  test "a map shows its keys, protocols and Map's functions" do
    out = run("dir x", ~S|x = %{:a => 1, "b" => [2]}|)
    assert out =~ ~r/^map, 2 keys$/m
    assert out =~ ~r/^  a: +1$/m
    assert out =~ ~r/^  "b" => +\[2\]$/m
    assert out =~ ~r/^Protocols  .*Enumerable/m
    assert out =~ "Functions in Map"
    assert out =~ "get/2,3"
    assert out =~ "Enum and Stream functions work on it"
  end

  test "map.key evaluates to the value" do
    assert run("dir x.a", "x = %{a: 1}") =~ ~r/^integer$/m
  end

  test "a struct shows its fields in order and its module's functions" do
    out = run("dir u", ~S|u = URI.parse("https://example.com/p?q=1")|)
    assert out =~ "%URI{} struct"
    assert out =~ ~r/scheme: +"https".*host: +"example.com"/s
    assert out =~ "Functions in URI"
    refute out =~ "__struct__/0"
  end

  test "an exception shows its message" do
    out = run(~S|dir ArgumentError.exception("boom")|)
    assert out =~ "ArgumentError exception"
    assert out =~ ~r/Message  boom/
  end

  test "strings, lists, tuples, integers, pids" do
    out = run(~S|dir "héllo"|)
    assert out =~ "string, 5 characters, 6 bytes"
    assert out =~ "Functions in String"
    assert out =~ "String.Chars"

    out = run("dir [1, 2, 3]")
    assert out =~ "list, 3 elements"
    assert out =~ "Functions in List"
    assert out =~ "Functions in Enum"

    assert run("dir [a: 1]") =~ "keyword list, 1 entry"
    assert run(~S|dir ~c"hi"|) =~ "charlist, 2 characters"
    assert run("dir <<255>>") =~ "binary, 1 byte (not valid UTF-8)"

    out = run("dir {:ok, 2}")
    assert out =~ "tuple, 2 elements"
    assert out =~ ~r/^  elem 1  2$/m

    assert run("dir 255") =~ "0xFF  0o377  0b11111111"
    assert run("dir self()") =~ "process (pid), alive"
  end

  test "an atom that is not a module says so" do
    assert run("dir NoSuchModule") =~ "atom (no module named NoSuchModule is available)"
    assert run("dir :ok") =~ ~r/^atom$/m
  end

  test "function values: captures show the function, anonymous ones what they are" do
    out = run("dir &String.upcase/1")
    assert out =~ "A function value: &String.upcase/1"
    assert out =~ "String.upcase/1,2  function"

    out = run("dir f", "f = fn a -> a end")
    assert out =~ "anonymous function, arity 1"
    assert out =~ "Defined at the prompt"
    refute out =~ "Functions in Enum"
  end

  test "Erlang modules and modules defined at the prompt" do
    out = run(~S|dir :lists, "map"|)
    assert out =~ ":lists  Erlang module"
    assert out =~ "mapfoldl"

    out =
      run("dir Foo", "defmodule Eli.DirTest.Foo do def hi(a), do: a end; alias Eli.DirTest.Foo")

    assert out =~ "Eli.DirTest.Foo  module"
    assert out =~ "  hi/1"
  end

  test "protocols and behaviours" do
    out = run("dir Enumerable")
    assert out =~ "Enumerable  module, protocol, behaviour"
    assert out =~ ~r/Implemented for  .*List/s
    assert out =~ "Callbacks (4)"

    assert run(~S|dir GenServer, "call"|) =~ "handle_call/3"
  end

  test "dir() lists variables, settings and helpers" do
    out = run("dir()", "answer = 42; name = \"Eli\"")
    assert out =~ ~r/^Variables \(2\)$/m
    assert out =~ ~r/^  answer  integer +42$/m
    assert out =~ ~r/^  name +string +"Eli"$/m
    assert out =~ "eli_color"
    assert out =~ "Eli.Helpers"
    assert out =~ "dir/0,1,2"
    assert out =~ "IEx.Helpers"
  end

  test "colour follows the settings" do
    env = Eli.Evaluator.new_env()

    out =
      capture_io(fn ->
        Eli.Evaluator.eval("dir Enum.map", Eli.Settings.initial_binding(), env)
      end)

    if Eli.Style.color_default?(), do: assert(out =~ "\e[")
    refute run("dir Enum.map") =~ "\e["
  end

  test "lines fit the width" do
    out = Eli.Dir.render({:value, Enum}, nil, %{}, 60) |> IO.iodata_to_binary()

    for line <- String.split(out, "\n"), String.starts_with?(line, "  ") do
      assert Eli.Width.of(line) <= 60 or not String.contains?(line, "..."), line
    end
  end
end
