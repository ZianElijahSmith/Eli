defmodule Eli.Settings do
  @moduledoc """
  Settings are ordinary variables in the session. Set them at the prompt (or in
  `~/.config/eli/init.exs`) and they apply from the next prompt on:

    * `eli_colors`       - map of token class => colour spec (see `Eli.Style`)
    * `eli_color`        - `false` turns all colour off
    * `eli_prompt`       - input prompt, `{n}` is the input number
    * `eli_out_prompt`   - result prompt, `{n}` is the input number
    * `eli_history_size` - number of history entries kept
    * `eli_inspect`      - options passed to `inspect/2` when printing results
    * `eli_plain_symbols` - `false` leaves symbols such as `（` and `＝` as typed (see `Eli.Plain`)
  """

  alias Eli.Style

  @doc "The initial binding that holds the default settings."
  def initial_binding do
    [
      eli_colors: Style.theme(:dark),
      eli_color: Style.color_default?(),
      eli_prompt: "In [{n}]: ",
      eli_out_prompt: "Out[{n}]: ",
      eli_history_size: 5000,
      eli_inspect: [pretty: true, limit: 50],
      eli_plain_symbols: true
    ]
  end

  @doc "Reads the effective settings out of a session binding (invalid values fall back)."
  def read(binding) do
    b = Map.new(binding)
    color? = Map.get(b, :eli_color, true) != false
    colors = merge_colors(Style.theme(:dark), Map.get(b, :eli_colors))

    %{
      color?: color?,
      colors: colors,
      ansi: if(color?, do: Style.compile(colors), else: %{}),
      prompt: string(Map.get(b, :eli_prompt), "In [{n}]: "),
      out_prompt: string(Map.get(b, :eli_out_prompt), "Out[{n}]: "),
      history_size: pos_int(Map.get(b, :eli_history_size), 5000),
      inspect: kw(Map.get(b, :eli_inspect), pretty: true, limit: 50),
      plain_symbols?: Map.get(b, :eli_plain_symbols, true) != false
    }
  end

  @doc "Human readable problems with the settings in `binding` (unknown keys, bad colours)."
  def problems(binding) do
    case Keyword.get(binding, :eli_colors) do
      colors when is_map(colors) or is_list(colors) ->
        known = Style.classes()

        Enum.flat_map(colors, fn
          {k, v} when is_atom(k) ->
            cond do
              k not in known -> ["eli_colors: unknown class #{inspect(k)}"]
              Style.ansi(v) == :error -> ["eli_colors: invalid colour #{inspect(v)} for #{k}"]
              true -> []
            end

          other ->
            ["eli_colors: unexpected entry #{inspect(other)}"]
        end)

      _ ->
        ["eli_colors should be a map such as %{keyword: :red}"]
    end
  end

  def expand_prompt(template, n), do: String.replace(template, "{n}", Integer.to_string(n))

  defp merge_colors(base, user) when is_map(user) or is_list(user) do
    Enum.reduce(user, base, fn
      {k, v}, acc when is_atom(k) ->
        if Map.has_key?(acc, k) and Style.ansi(v) != :error, do: Map.put(acc, k, v), else: acc

      _, acc ->
        acc
    end)
  end

  defp merge_colors(base, _), do: base

  defp string(v, _default) when is_binary(v), do: v
  defp string(_, default), do: default

  defp pos_int(v, _default) when is_integer(v) and v > 0, do: v
  defp pos_int(_, default), do: default

  defp kw(v, default) do
    if is_list(v) and Keyword.keyword?(v), do: v, else: default
  end
end
