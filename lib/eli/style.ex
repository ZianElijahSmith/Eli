defmodule Eli.Style do
  @moduledoc """
  Colour specs and themes.

  A colour spec is any of:

    * a name: `:red`, `:light_blue`, `:bold`, `:italic`, `:underline`, `:default`
      (see `names/0`; `:bright_*` and `:light_*` are the same)
    * an integer `0..255` (256-colour palette)
    * an `{r, g, b}` tuple (24-bit colour, `0..255` each)
    * a list of any of the above, e.g. `[:bold, :red]` or `[:italic, 208]`
  """

  @reset "\e[0m"

  @sgr %{
    black: 30,
    red: 31,
    green: 32,
    yellow: 33,
    blue: 34,
    magenta: 35,
    cyan: 36,
    white: 37,
    light_black: 90,
    light_red: 91,
    light_green: 92,
    light_yellow: 93,
    light_blue: 94,
    light_magenta: 95,
    light_cyan: 96,
    light_white: 97,
    bright_black: 90,
    bright_red: 91,
    bright_green: 92,
    bright_yellow: 93,
    bright_blue: 94,
    bright_magenta: 95,
    bright_cyan: 96,
    bright_white: 97,
    gray: 90,
    grey: 90,
    bold: 1,
    faint: 2,
    italic: 3,
    underline: 4,
    inverse: 7,
    default_color: 39
  }

  @dark %{
    keyword: :magenta,
    macro: :light_blue,
    constant: :light_magenta,
    atom: :cyan,
    key: :cyan,
    module: :light_yellow,
    number: :yellow,
    string: :green,
    interpolation: :light_green,
    sigil: :light_green,
    comment: :light_black,
    attribute: :light_cyan,
    function: :default,
    operator: :default,
    identifier: :default,
    shell: :light_yellow,
    magic: :light_magenta,
    prompt_in: :green,
    prompt_cont: :green,
    prompt_out: :red,
    error: :red,
    info: :light_black
  }

  @light %{
    keyword: 127,
    macro: 25,
    constant: 91,
    atom: 31,
    key: 31,
    module: 130,
    number: 166,
    string: 28,
    interpolation: 70,
    sigil: 28,
    comment: 245,
    attribute: 24,
    function: :default,
    operator: :default,
    identifier: :default,
    shell: 94,
    magic: 91,
    prompt_in: 28,
    prompt_cont: 28,
    prompt_out: 160,
    error: 160,
    info: 245
  }

  @doc "The ANSI reset sequence."
  def reset, do: @reset

  @doc "Token classes that can be coloured (the keys of a theme)."
  def classes, do: @dark |> Map.keys() |> Enum.sort()

  @doc "Names accepted in colour specs."
  def names, do: @sgr |> Map.keys() |> Enum.sort()

  @doc "A built-in theme: `:dark` (default) or `:light`."
  def theme(:dark), do: @dark
  def theme(:light), do: @light

  def theme(other),
    do: raise(ArgumentError, "unknown theme #{inspect(other)}, expected :dark or :light")

  @doc "Whether colour should be on by default (honours NO_COLOR and TERM=dumb)."
  def color_default? do
    no_color = System.get_env("NO_COLOR")
    (no_color == nil or no_color == "") and System.get_env("TERM") != "dumb"
  end

  @doc """
  Converts a colour spec to an ANSI escape string.

  Returns `{:ok, binary}` or `:error` for an invalid spec.
  """
  def ansi(nil), do: {:ok, ""}
  def ansi(:default), do: {:ok, ""}
  def ansi(:none), do: {:ok, ""}

  def ansi(n) when is_integer(n) and n in 0..255, do: {:ok, "\e[38;5;#{n}m"}

  def ansi({r, g, b})
      when r in 0..255 and g in 0..255 and b in 0..255,
      do: {:ok, "\e[38;2;#{r};#{g};#{b}m"}

  def ansi(name) when is_atom(name) do
    case @sgr do
      %{^name => code} -> {:ok, "\e[#{code}m"}
      _ -> :error
    end
  end

  def ansi(list) when is_list(list) do
    Enum.reduce_while(list, {:ok, ""}, fn spec, {:ok, acc} ->
      case ansi(spec) do
        {:ok, s} -> {:cont, {:ok, acc <> s}}
        :error -> {:halt, :error}
      end
    end)
  end

  def ansi(_), do: :error

  @doc "Turns a `%{class => spec}` map into a `%{class => ansi_binary}` map."
  def compile(colors) when is_map(colors) do
    Map.new(colors, fn {class, spec} ->
      case ansi(spec) do
        {:ok, s} -> {class, s}
        :error -> {class, ""}
      end
    end)
  end

  @doc "Wraps `text` in the given (already compiled) ANSI sequence."
  def paint(text, ansi) when ansi in [nil, ""], do: text
  def paint(text, ansi), do: [ansi, text, @reset]
end
