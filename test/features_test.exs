defmodule Eli.WidthTest do
  use ExUnit.Case, async: true
  alias Eli.Width

  test "ASCII, accents, CJK, emoji" do
    assert Width.of("abc") == 3
    assert Width.of("é") == 1
    # e + combining acute accent is one grapheme, one column
    assert Width.of("é") == 1
    assert Width.of("你好") == 4
    assert Width.of("한국") == 4
    assert Width.of("🙂") == 2
    assert Width.of("a🙂b") == 4
    assert Width.of("") == 0
  end

  test "truncate keeps whole characters within the width" do
    assert Width.truncate("abcdef", 3) == "abc"
    assert Width.truncate("你好世界", 5) == "你好"
    assert Width.truncate("ab", 10) == "ab"
  end
end

defmodule Eli.KeysNewTest do
  use ExUnit.Case, async: true
  alias Eli.Keys

  defp all(bin, acc \\ []) do
    case Keys.next(bin) do
      {:ok, k, rest} -> all(rest, [k | acc])
      :empty -> Enum.reverse(acc)
      :incomplete -> Enum.reverse([:incomplete | acc])
    end
  end

  test "new control keys" do
    assert all("\x12\x13\x07\x19\x1f") == [:search, :search_forward, :cancel, :yank, :undo]
  end

  test "Alt-D, Ctrl-Delete and rxvt word moves" do
    assert all("\ed\e[3;5~\eOc\eOd") == [:kill_word_forward, :kill_word_forward, :word_right, :word_left]
    assert all("\e[5C") == [:word_right]
  end

  test "ESC followed by an unbound key is Escape, and the key is kept" do
    assert all("\ex") == [:escape, {:char, "x"}]
    assert all("\e") == [:incomplete]
  end

  test "flush decides what an incomplete key was" do
    assert Keys.flush("\e") == {:ok, :escape, ""}
    assert Keys.flush("\e[1;") == {:ok, :escape, "[1;"}
    assert Keys.flush("\e[200~half a paste") == {:ok, {:paste, "half a paste"}, ""}
    assert Keys.flush(<<0xE2, 0x82>>) == {:ok, :ignore, <<0x82>>}
    assert Keys.flush("") == :empty
  end
end

defmodule Eli.BufferNewTest do
  use ExUnit.Case, async: true
  alias Eli.Buffer

  defp buf(l, r \\ ""), do: %Buffer{left: l, right: r}

  test "kill_word_forward deletes the next word" do
    assert Buffer.kill_word_forward(buf("a ", "foo bar")) == buf("a ", " bar")
    assert Buffer.kill_word_forward(buf("a", "  foo.bar")) == buf("a", ".bar")
    assert Buffer.kill_word_forward(buf("a", "")) == buf("a", "")
  end

  test "a closing bracket on its own line dedents" do
    assert Buffer.dedent(buf("foo(\n  1\n  )")).left == "foo(\n  1\n)"
    assert Buffer.dedent(buf("[\n    ]")).left == "[\n  ]"
    assert Buffer.dedent(buf("  x)")).left == "  x)"
  end
end

defmodule Eli.CompleteTest do
  use ExUnit.Case, async: true
  alias Eli.{Complete, Evaluator}

  setup_all do
    env = Evaluator.new_env()
    {:ok, _, binding, env} = Evaluator.eval("alias Eli.Width; user = %{name: 1, nick: 2}; num = 1", [], env)
    %{binding: binding, env: env}
  end

  defp names({_hint, candidates}), do: Enum.map(candidates, &elem(&1, 0))
  defp labels({_hint, candidates}), do: Enum.map(candidates, &elem(&1, 1))

  test "modules, submodules and aliases", %{binding: b, env: e} do
    assert {"Enu", _} = result = Complete.complete("Enu", b, e)
    assert "Enum" in names(result)
    assert "Helpers" in names(Complete.complete("IEx.Hel", b, e))
    # `alias Eli.Width` makes Width a name of its own
    assert "Width" in names(Complete.complete("x = Wid", b, e))
  end

  test "functions of a module, Elixir and Erlang", %{binding: b, env: e} do
    result = Complete.complete("Enum.ma", b, e)
    assert {"ma", _} = result
    assert "map/2" in labels(result)
    assert "max_by" in names(result)
    assert "reverse" in names(Complete.complete(":lists.rev", b, e))
    # functions of an alias
    assert "truncate" in names(Complete.complete("Width.tr", b, e))
    refute "module_info" in names(Complete.complete(":lists.mod", b, e))
  end

  test "Erlang modules", %{binding: b, env: e} do
    assert {"lis", cands} = Complete.complete(":lis", b, e)
    assert {"lists", ":lists"} in cands
  end

  test "variables, imported functions and map keys", %{binding: b, env: e} do
    assert names(Complete.complete("us", b, e)) |> Enum.member?("user")
    assert "flush" in names(Complete.complete("flu", b, e))
    assert "v" in names(Complete.complete("v", b, e))
    assert {"n", [{"name", "name"}, {"nick", "nick"}]} = Complete.complete("user.n", b, e)
    assert {"x", []} = Complete.complete("num.x", b, e)
  end

  test "magics", %{binding: b, env: e} do
    assert {"ti", [{"time", "%time"}, {"timeit", "%timeit"}]} = Complete.complete("%ti", b, e)
    assert {"", all} = Complete.complete("%", b, e)
    assert length(all) == length(Eli.Command.magics())
    # a map literal is code, not a magic
    assert Complete.complete("%{a: 1}", b, e) == :none
  end

  test "file names in strings, shell commands and magic arguments", %{binding: b, env: e} do
    root = Path.expand("..", __DIR__)

    File.cd!(root, fn ->
      assert {"li", [{"lib/", "lib/"}]} = Complete.complete(~S|File.read!("li|, b, e)
      assert "eli.ex" in names(Complete.complete(~S|File.read!("lib/el|, b, e))
      assert {"mi", [{"mix.exs", "mix.exs"}]} = Complete.complete("!cat mi", b, e)
      assert {"te", [{"test/", "test/"}]} = Complete.complete("%cd te", b, e)
      # a closed string is not completed
      assert Complete.complete(~S|"li"|, b, e) == :none
    end)
  end

  if match?({:win32, _}, :os.type()) do
    test "programs for the first word of a shell command", %{binding: b, env: e} do
      assert {"cm", cands} = Complete.complete("!cm", b, e)
      assert Enum.any?(cands, fn {name, _} -> String.downcase(name) == "cmd.exe" end)
    end
  else
    test "programs for the first word of a shell command", %{binding: b, env: e} do
      assert {"s", cands} = Complete.complete("!s", b, e)
      assert {"sh", "sh"} in cands
    end
  end

  test "nothing to complete", %{binding: b, env: e} do
    assert Complete.complete("1 + ", b, e) == :none
    assert Complete.complete("foo(", b, e) == :none
  end
end

defmodule Eli.CommandNewTest do
  use ExUnit.Case, async: true
  alias Eli.{Command, History, Shell}

  test "exit() and quit() leave like exit" do
    for t <- ["exit()", "quit()", " exit "], do: assert(Command.parse(t) == {:magic, "exit", ""})
    assert Command.parse("exit(:normal)") == :code
  end

  test "only a plain cd changes the session's directory" do
    assert Shell.plain_cd("cd") == {:cd, ""}
    assert Shell.plain_cd("cd /tmp") == {:cd, "/tmp"}
    assert Shell.plain_cd("cd -") == {:cd, "-"}
    assert Shell.plain_cd("cd ~/src") == {:cd, "~/src"}
    assert Shell.plain_cd(~S|cd "My Files"|) == {:cd, "My Files"}
    assert Shell.plain_cd("cd /tmp && ls") == :no
    assert Shell.plain_cd("cd $HOME") == :no
    assert Shell.plain_cd("cdrecord") == :no
    assert Shell.plain_cd("ls") == :no
  end

  if match?({:win32, _}, :os.type()) do
    test "shell quoting" do
      assert Shell.shell_quote(~S|C:\My Files\a.exs|) == ~S|"C:\My Files\a.exs"|
    end

    test "Windows cd forms" do
      assert Shell.plain_cd(~S|cd C:\Users|) == {:cd, ~S|C:\Users|}
      assert Shell.plain_cd(~S|cd /d D:\work|) == {:cd, ~S|D:\work|}
      assert Shell.plain_cd(~S|chdir "C:\My Files"|) == {:cd, ~S|C:\My Files|}
      assert Shell.plain_cd("cd %USERPROFILE%") == :no
      assert Shell.plain_cd("cd x & dir") == :no
    end
  else
    test "shell quoting" do
      assert Shell.shell_quote("a b") == "'a b'"
      assert Shell.shell_quote("it's") == ~S|'it'\''s'|
    end
  end

  test "input starting with one space is private" do
    assert History.private?(" secret = 1")
    refute History.private?("public = 1")
    refute History.private?("  indented")
  end

  test "Timeit formats like IPython" do
    assert Eli.Timeit.duration(512) == "512 ns"
    assert Eli.Timeit.duration(1_234) == "1.23 µs"
    assert Eli.Timeit.duration(45_600_000) == "45.6 ms"
    assert Eli.Timeit.duration(2_000_000_000) == "2.00 s"

    assert Eli.Timeit.report({100_000, [1_000.0, 1_000.0]}) ==
             "1.00 µs ± 0.00 ns per loop (mean ± std. dev. of 2 runs, 100,000 loops each)"

    assert {:ok, {loops, [_ | _]}} = Eli.Timeit.run(fn -> :ok end)
    assert loops > 1
    assert {:error, message} = Eli.Timeit.run(fn -> raise "nope" end)
    assert message =~ "RuntimeError"
  end
end

defmodule Eli.EvaluatorNewTest do
  use ExUnit.Case, async: true
  alias Eli.Evaluator

  test "errors name the input, and the frames of called functions survive" do
    env = Evaluator.new_env()
    code = ~S|Enum.map([1], fn x -> raise "in fn #{x}" end)|
    assert {:error, message} = Evaluator.eval(code, [], env, file: "In[7]")
    assert message =~ "** (RuntimeError) in fn 1"
    assert message =~ "In[7]:1"
    # the evaluator reports the typed line twice in a row; it is shown once
    assert length(Regex.scan(~r/In\[7\]:1/, message)) == 1
    assert message =~ "Enum."
    refute message =~ "Eli."
    refute message =~ "erl_eval"
  end

  test "function clause errors show the arguments, like IEx" do
    env = Evaluator.new_env()
    {:ok, _, b, env} = Evaluator.eval("defmodule FCE do def f(1), do: :one end", [], env)
    assert {:error, message} = Evaluator.eval("FCE.f(2)", b, env)
    # OTP 29 names it FCE."-inlined-f/1-"/1; older releases FCE.f/1
    assert message =~ "no function clause matching in FCE."
    assert message =~ "The following arguments were given"
  end

  test "v/0 and v/1 read stored results" do
    Eli.Results.init()
    Eli.Results.put(901, :a)
    Eli.Results.put(902, :b)
    env = Evaluator.new_env()
    assert {:ok, :b, _, _} = Evaluator.eval("v()", [], env)
    assert {:ok, :a, _, _} = Evaluator.eval("v(-2)", [], env)
    assert {:ok, :a, _, _} = Evaluator.eval("v(901)", [], env)
  end
end

defmodule Eli.RunnerTest do
  use ExUnit.Case, async: true
  alias Eli.Runner

  test "the evaluator process persists between runs" do
    {:ok, pid} = Runner.run(fn -> self() end)
    {:ok, ^pid} = Runner.run(fn -> self() end)
    {:ok, _} = Runner.run(fn -> Process.put(:x, 1) end)
    assert {:ok, 1} = Runner.run(fn -> Process.get(:x) end)
    {:ok, _} = Runner.run(fn -> send(self(), :hello) end)
    assert {:ok, :hello} = Runner.run(fn -> receive(do: (m -> m), after: (0 -> :none)) end)
  end

  test "a crash of a linked process ends the evaluator; the next run gets a new one" do
    {:ok, before} = Runner.run(fn -> self() end)

    assert {:crashed, ^before, _reason} =
             Runner.run(fn ->
               spawn_link(fn -> exit(:boom) end)
               Process.sleep(1_000)
             end)

    {:ok, now} = Runner.run(fn -> self() end)
    assert now != before
  end

  test "restart gives a fresh evaluator" do
    {:ok, before} = Runner.run(fn -> self() end)
    Runner.restart()
    {:ok, now} = Runner.run(fn -> self() end)
    assert now != before
  end
end

defmodule Eli.TTYIOTest do
  use ExUnit.Case, async: true
  alias Eli.TTYIO

  # A stand-in for the real terminal: records what is written.
  defp fake_terminal(test) do
    spawn_link(fn ->
      Stream.repeatedly(fn ->
        receive do
          {:io_request, from, ref, req} ->
            send(test, {:written, req})
            send(from, {:io_reply, ref, :ok})
        end
      end)
      |> Stream.run()
    end)
  end

  test "IO.gets reads what was typed, with echo" do
    io = TTYIO.start(fake_terminal(self()))
    TTYIO.feed(io, "hel\x7flo\r")
    assert IO.gets(io, "name? ") == "helo\n"
  end

  test "get_until requests (:io.read) are answered" do
    io = TTYIO.start(fake_terminal(self()))
    TTYIO.feed(io, "{ok, 42}.\r")
    assert :io.read(io, ~c"> ") == {:ok, {:ok, 42}}
  end

  test "terminal size is answered" do
    io = TTYIO.start(fake_terminal(self()))
    assert {:ok, cols} = :io.columns(io)
    assert cols > 0
  end

  test "while the prompt is shown, output is handed to the editor" do
    io = TTYIO.start(fake_terminal(self()))
    TTYIO.prompt_on(io, self())
    task = Task.async(fn -> IO.write(io, "from the background") end)
    assert_receive {:eli_output, from, ref, "from the background"}
    send(from, {ref, :done})
    assert Task.await(task) == :ok

    TTYIO.prompt_off(io, fn _ -> :ok end)
    IO.write(io, "direct")
    assert_receive {:written, {:put_chars, :unicode, "direct"}}
  end
end
