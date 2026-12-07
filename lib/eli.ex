defmodule Eli do
  @moduledoc """
  Eli: an IPython-style interactive shell for Elixir, written in Elixir.

  Start it with the `bin/eli` launcher. See the README for the full feature list.

  This is the core Eli program
  """

  @version "0.2.0"

  def version, do: @version

  @usage """
  Usage: eli [options]
         eli -S mix [mix run options]     # inside a Mix project (like iex -S mix)

  Options:
    -d, --dep NAME[@REQ]   Mix.install a Hex package first, e.g. -d jason -d 'req@~> 0.5'
    -h, --help             show this help
    -v, --version          show the version
  """

  @doc false
  def main(argv \\ System.argv()) do
    {opts, _rest, invalid} =
      OptionParser.parse(argv,
        strict: [dep: :keep, help: :boolean, version: :boolean],
        aliases: [d: :dep, h: :help, v: :version]
      )

    cond do
      invalid != [] ->
        IO.puts(:stderr, "eli: unknown option #{inspect(invalid)}\n\n" <> @usage)
        System.halt(2)

      opts[:help] ->
        IO.write(@usage)

      opts[:version] ->
        IO.puts("Eli #{@version}")

      true ->
        install_deps(Keyword.get_values(opts, :dep))
        Eli.Repl.run()
    end
  end

  defp install_deps([]), do: :ok

  defp install_deps(specs) do
    # Non-interactive: Mix would otherwise ask before installing Hex and rebar.
    Mix.start()
    Mix.Task.run("local.hex", ["--force", "--if-missing"])
    Mix.Task.run("local.rebar", ["--force", "--if-missing"])
    specs |> Enum.map(&parse_dep/1) |> Mix.install()
  end

  @doc false
  def parse_dep(spec) do
    case String.split(spec, "@", parts: 2) do
      [name] -> {String.to_atom(String.trim(name)), ">= 0.0.0"}
      [name, req] -> {String.to_atom(String.trim(name)), String.trim(req)}
    end
  end
end
