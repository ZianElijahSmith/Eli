defmodule Eli.Dir do
  @moduledoc """
  `dir`: Python's `dir()` for Elixir. It says what something is and what you can
  do with it. Imported into every session (see `Eli.Helpers`):

      dir()                  your variables, settings and the helpers you can call
      dir Enum               a module: its functions, macros, callbacks and types,
                             each with its arguments and the first line of its docs
      dir Enum, "sort"       only the names that contain "sort" (a ~r/regex/ works too)
      dir Enum.map           one function: its arities, @spec and summary
      dir Enum.map/2         one arity
      dir is_atom            an imported function or macro (Kernel, IEx helpers, ...)
      dir x                  a value: its type, keys or fields, the protocols it
                             implements and the functions that work on it
      dir &String.upcase/1   a function value

  `h` shows the full documentation of anything `dir` lists.
  """

  alias Eli.{Highlighter, Style, Width}

  # Keys, fields or elements listed for one value.
  @shown 40

  # Protocols that are not interesting to list (every value implements them).
  @boring_protocols [IEx.Info]

  # Protocols that `dir` loads to check, besides the ones already loaded.
  @known_protocols [Collectable, Enumerable, Inspect, List.Chars, String.Chars, JSON.Encoder]

  # ---------------------------------------------------------------------------
  # What was written (compile time, called by the `dir` macro)

  @doc false
  # Turns the code given to `dir` into quoted code that builds a target when it
  # runs. `Enum.map`, `Enum.map/2` and `is_atom` name a function (they must not
  # be called); anything else is evaluated and looked at as a value.
  def target(ast, env) do
    case ast do
      {:/, _, [{{:., _, [mod, name]}, _, []}, arity]}
      when is_atom(name) and is_integer(arity) and arity >= 0 ->
        if module_ast?(mod), do: remote(mod, name, arity), else: value(ast)

      {:/, _, [{name, _, ctx}, arity]}
      when is_atom(name) and is_atom(ctx) and is_integer(arity) and arity >= 0 ->
        if var?(env, name, ctx), do: value(ast), else: local(env, name, arity)

      {{:., _, [mod, name]}, meta, []} when is_atom(name) ->
        if meta[:no_parens] && module_ast?(mod), do: remote(mod, name, nil), else: value(ast)

      {name, _, ctx} when is_atom(name) and is_atom(ctx) ->
        if var?(env, name, ctx) or special_var?(name), do: value(ast), else: local(env, name, nil)

      _ ->
        value(ast)
    end
  end

  defp module_ast?(mod) when is_atom(mod), do: true
  defp module_ast?({:__aliases__, _, _}), do: true
  defp module_ast?({:__MODULE__, _, ctx}) when is_atom(ctx), do: true
  defp module_ast?(_), do: false

  # __ENV__, __MODULE__, __DIR__, ...: their value is what is wanted.
  defp special_var?(name) do
    s = Atom.to_string(name)
    String.starts_with?(s, "__") and String.ends_with?(s, "__")
  end

  defp var?(env, name, ctx), do: Macro.Env.has_var?(env, {name, ctx})

  defp value(ast), do: quote(do: {:value, unquote(ast)})

  defp remote(mod, name, arity),
    do: quote(do: {:fun, unquote(mod), unquote(name), unquote(arity)})

  # A name without a module: the function or macro it is imported from.
  defp local(env, name, arity) do
    sources =
      env.functions ++
        env.macros ++ [{Kernel.SpecialForms, Kernel.SpecialForms.__info__(:macros)}]

    found =
      for {mod, list} <- sources,
          Enum.any?(list, fn {n, a} -> n == name and (arity == nil or a == arity) end),
          do: mod

    case found do
      [mod | _] -> Macro.escape({:fun, mod, name, arity})
      [] -> Macro.escape({:unknown, name, arity})
    end
  end

  # ---------------------------------------------------------------------------
  # Printing (run time)

  @doc false
  # Prints the report for `target` with the session's colours and returns the
  # value that tells the shell there is no result to print.
  def show(target, filter, binding) do
    settings = Eli.Settings.read(binding)
    ansi = if settings.color?, do: Map.put(settings.ansi, :heading, "\e[1m"), else: %{}
    IO.write(render(target, filter, ansi, columns(), binding))
    IEx.dont_display_result()
  end

  @doc false
  # The report as iodata. `ansi` is a compiled theme (`%{}` for no colour),
  # `width` the number of terminal columns.
  def render(target, filter, ansi, width, binding \\ []) do
    filter = check_filter!(filter)
    width = max(width, 40)

    case target do
      :scope ->
        scope_view(binding, filter, ansi, width)

      {:value, v} when is_atom(v) and v not in [nil, true, false] ->
        if Code.ensure_loaded?(v),
          do: module_view(v, filter, ansi, width),
          else: value_view(v, filter, ansi, width)

      {:value, f} when is_function(f) ->
        case Function.info(f, :type) do
          {:type, :external} ->
            {:module, m} = Function.info(f, :module)
            {:name, n} = Function.info(f, :name)
            {:arity, a} = Function.info(f, :arity)

            [
              p("A function value: ", ansi, :info),
              hl(inspect(f), ansi),
              p("  (call it with fun.(...))\n\n", ansi, :info),
              function_view(m, n, a, ansi, width)
            ]

          _ ->
            value_view(f, filter, ansi, width)
        end

      {:value, v} ->
        value_view(v, filter, ansi, width)

      {:fun, mod, name, arity} when is_atom(mod) ->
        if Code.ensure_loaded?(mod),
          do: function_view(mod, name, arity, ansi, width),
          else: error_line("no module named #{inspect(mod)} is available", ansi)

      {:fun, mod, _name, _arity} ->
        error_line("#{inspect(mod)} is not a module", ansi)

      {:unknown, name, arity} ->
        what = if arity, do: "#{name}/#{arity}", else: Atom.to_string(name)

        error_line(
          "#{what} is not a variable or an imported function " <>
            "(for a module's function write Module.#{name})",
          ansi
        )
    end
  end

  defp check_filter!(nil), do: nil
  defp check_filter!(f) when is_binary(f), do: f
  defp check_filter!(%Regex{} = f), do: f
  defp check_filter!(f) when is_atom(f), do: Atom.to_string(f)

  defp check_filter!(f) do
    raise ArgumentError,
          "dir: the filter should be a string or a regex, like dir Enum, \"sort\" " <>
            "(got #{inspect(f)})"
  end

  defp columns do
    Eli.Terminal.columns()
  rescue
    _ -> 80
  catch
    _, _ -> 80
  end

  # ---------------------------------------------------------------------------
  # A module

  defp module_view(mod, filter, ansi, width) do
    {moduledoc, entries} = docs(mod)
    {visible, hidden} = Enum.split_with(entries, &(not &1.hidden))
    name = inspect(mod)

    sections =
      for {kinds, title} <- [
            {[:function], "Functions"},
            {[:macro], "Macros"},
            {[:callback, :macrocallback], "Callbacks"},
            {[:type, :opaque], "Types"}
          ],
          all = Enum.filter(visible, &(&1.kind in kinds)),
          all != [] do
        shown = Enum.filter(all, &matches?(&1.name, filter))
        {title, length(all), Enum.sort_by(shown, &{&1.name, &1.arity})}
      end

    listed = Enum.flat_map(sections, &elem(&1, 2))

    body =
      cond do
        sections == [] ->
          [p("  (no public functions)\n", ansi, :info)]

        listed == [] ->
          ["\n", p("Nothing in #{name} matches #{describe_filter(filter)}.\n", ansi, :info)]

        true ->
          for {title, total, shown} <- sections, shown != [] do
            count =
              if filter,
                do: "#{length(shown)} of #{total} match #{describe_filter(filter)}",
                else: "#{total}"

            [
              "\n",
              heading(title, ansi),
              p(" (#{count})", ansi, :info),
              "\n",
              rows(shown, ansi, width)
            ]
          end
      end

    hidden_note =
      case length(hidden) do
        0 -> []
        n -> [" Not listed: #{n} hidden (@doc false)."]
      end

    [
      p(name, ansi, :module) |> heading(ansi),
      "  ",
      p(module_kind(mod, entries), ansi, :info),
      "\n",
      case first_paragraph(moduledoc) do
        nil -> []
        text -> wrap(text, width - 3, "  ")
      end,
      module_facts(mod, ansi, width),
      body,
      "\n",
      p(
        [
          "h #{name}: full docs.  dir #{name}.name: one function.  ",
          ~s|dir #{name}, "text": only matching names.|,
          hidden_note
        ]
        |> IO.iodata_to_binary()
        |> wrap(width - 1, ""),
        ansi,
        :info
      )
    ]
  end

  defp module_kind(mod, entries) do
    erlang? = not String.starts_with?(Atom.to_string(mod), "Elixir.")

    traits =
      [
        if(erlang?, do: "Erlang module", else: "module"),
        if(function_exported?(mod, :__protocol__, 1), do: "protocol"),
        if(
          Enum.any?(entries, &(&1.kind in [:callback, :macrocallback])) or
            function_exported?(mod, :behaviour_info, 1),
          do: "behaviour"
        ),
        cond do
          exception?(mod) -> "exception"
          function_exported?(mod, :__struct__, 0) -> "struct"
          true -> nil
        end
      ]

    traits |> Enum.reject(&is_nil/1) |> Enum.join(", ")
  end

  defp exception?(mod) do
    function_exported?(mod, :__struct__, 0) and Map.has_key?(mod.__struct__(), :__exception__)
  end

  # Struct fields, protocol implementations, behaviours, source file.
  defp module_facts(mod, ansi, width) do
    fields =
      if function_exported?(mod, :__struct__, 0) do
        struct_fields(mod) |> Enum.reject(&(&1 == :__exception__)) |> Enum.map(&Atom.to_string/1)
      end

    impls =
      if function_exported?(mod, :__protocol__, 1) do
        case mod.__protocol__(:impls) do
          {:consolidated, list} -> list |> Enum.map(&inspect/1) |> Enum.sort()
          _ -> nil
        end
      end

    behaviours =
      mod.module_info(:attributes)
      |> Enum.flat_map(fn
        {k, list} when k in [:behaviour, :behavior] -> list
        _ -> []
      end)
      |> Enum.map(&inspect/1)

    [
      fact("Fields", fields, ansi, width),
      fact("Implemented for", impls, ansi, width),
      fact("Behaviours", behaviours, ansi, width),
      case source(mod) do
        nil -> []
        path -> [p("  Source  ", ansi, :info), path, "\n"]
      end
    ]
  end

  defp fact(_label, nil, _ansi, _width), do: []
  defp fact(_label, [], _ansi, _width), do: []

  defp fact(label, items, ansi, width) do
    fact_line(["  ", p(label, ansi, :info)], "  " <> label, items, width)
  end

  # `painted` is `plain` with colour; the items wrap under the first one.
  defp fact_line(painted, plain, items, width) do
    pad = String.duplicate(" ", Width.of(plain) + 2)

    case wrap(Enum.join(items, ", "), width - 1 - Width.of(pad), pad) do
      [[_pad, first, nl] | rest] -> [painted, "  ", first, nl, rest]
      [] -> []
    end
  end

  defp struct_fields(mod) do
    case mod.__info__(:struct) do
      list when is_list(list) -> Enum.map(list, & &1.field)
      _ -> mod.__struct__() |> Map.keys() |> List.delete(:__struct__) |> Enum.sort()
    end
  rescue
    _ -> mod.__struct__() |> Map.keys() |> List.delete(:__struct__) |> Enum.sort()
  end

  defp source(mod) do
    with path when is_list(path) <- mod.module_info(:compile)[:source],
         path = List.to_string(path),
         true <- File.regular?(path) do
      path
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  # One line per entry: its signature and the first sentence(s) of its docs.
  defp rows(entries, ansi, width) do
    sigs = Enum.map(entries, & &1.signature)

    col =
      sigs |> Enum.map(&Width.of/1) |> Enum.max(fn -> 0 end) |> min(max(div(width * 2, 5), 20))

    for {e, sig} <- Enum.zip(entries, sigs) do
      sw = Width.of(sig)
      room = width - 1 - 2 - max(sw, col) - 2

      tail =
        case summary(e) do
          text when is_binary(text) and room >= 12 ->
            [String.duplicate(" ", max(col - sw, 0) + 2), p(fit(text, room), ansi, :info)]

          _ ->
            []
        end

      ["  ", hl(sig, ansi), tail, "\n"]
    end
  end

  defp summary(%{deprecated: d}) when is_binary(d), do: "Deprecated: " <> d
  defp summary(e), do: first_paragraph(e.doc)

  # ---------------------------------------------------------------------------
  # A function

  defp function_view(mod, name, arity, ansi, width) do
    {_, entries} = docs(mod)
    mname = inspect(mod)
    candidates = Enum.filter(entries, &(&1.kind in [:function, :macro] and &1.name == name))

    matching =
      if arity,
        do: Enum.filter(candidates, &(arity in arities(&1))),
        else: candidates

    cond do
      matching != [] ->
        specs = fetch_specs(mod)
        src = source(mod)

        blocks =
          for e <- Enum.sort_by(matching, & &1.arity) do
            function_block(mod, e, specs, src, ansi, width)
          end

        target = if arity, do: "#{mname}.#{name}/#{arity}", else: "#{mname}.#{name}"

        [
          Enum.intersperse(blocks, "\n"),
          "\n",
          p("h #{target} shows the full documentation and examples.\n", ansi, :info)
        ]

      candidates != [] ->
        takes = candidates |> Enum.flat_map(&arities/1) |> Enum.uniq() |> Enum.sort()

        error_line(
          "#{mname}.#{name} takes #{Enum.join(takes, " or ")} arguments, not #{arity} " <>
            "(dir #{mname}.#{name} shows them all)",
          ansi
        )

      true ->
        wanted = Atom.to_string(name)

        close =
          entries
          |> Enum.filter(&(&1.kind in [:function, :macro] and not &1.hidden))
          |> Enum.map(&Atom.to_string(&1.name))
          |> Enum.uniq()
          |> Enum.filter(
            &(String.jaro_distance(&1, wanted) >= 0.8 or String.contains?(&1, wanted))
          )
          |> Enum.sort_by(&(-String.jaro_distance(&1, wanted)))
          |> Enum.take(6)

        [
          error_line("#{mname} has no function or macro called #{wanted}", ansi),
          case close do
            [] -> p("dir #{mname} lists what it has.\n", ansi, :info)
            names -> p("Did you mean: #{Enum.join(names, ", ")}?\n", ansi, :info)
          end
        ]
    end
  end

  defp arities(%{arity: a, defaults: d}), do: Enum.to_list((a - d)..a//1)

  defp function_block(mod, e, specs, src, ansi, width) do
    as = arities(e)
    kind = if e.deprecated, do: "#{e.kind}, deprecated", else: Atom.to_string(e.kind)

    spec_lines =
      for a <- as,
          spec <- Map.get(specs, {e.name, a}, []),
          text = format_spec(e.name, spec, width) do
        [indent(hl(text, ansi), "  "), "\n"]
      end

    doc =
      case first_paragraph(e.doc) do
        nil -> [p("  (no documentation)\n", ansi, :info)]
        text -> wrap(text, width - 3, "  ")
      end

    [
      heading([p(inspect(mod), ansi, :module), ".", "#{e.name}/#{Enum.join(as, ",")}"], ansi),
      "  ",
      p(kind, ansi, :info),
      "\n",
      if(e.signature != "#{e.name}/#{e.arity}",
        do: ["  ", hl(e.signature, ansi), "\n"],
        else: []
      ),
      spec_lines,
      doc,
      if(e.deprecated, do: wrap("Deprecated: " <> e.deprecated, width - 3, "  "), else: []),
      if(src && e.line, do: [p("  Source  ", ansi, :info), "#{src}:#{e.line}\n"], else: [])
    ]
  end

  defp fetch_specs(mod) do
    case Code.Typespec.fetch_specs(mod) do
      {:ok, specs} -> Map.new(specs)
      _ -> %{}
    end
  rescue
    _ -> %{}
  end

  defp format_spec(name, spec, width) do
    quoted = Code.Typespec.spec_to_quoted(name, spec)

    text =
      quoted
      |> Code.quoted_to_algebra()
      |> Inspect.Algebra.format(max(width - 10, 30))
      |> IO.iodata_to_binary()

    "@spec " <> text
  rescue
    _ -> nil
  end

  # ---------------------------------------------------------------------------
  # A value

  defp value_view(v, filter, ansi, width) do
    {desc, modules} = describe(v)
    # every function counts as Enumerable, which is no help for an ordinary fn
    enumerable? = not is_binary(v) and not is_function(v) and impl?(Enumerable, v)

    # Enum is the toolbox for lists; for anything else that is Enumerable its
    # 80-odd names would bury the type's own functions, so it gets one line
    # (unless a filter keeps the list short).
    {modules, enum_note} =
      cond do
        not enumerable? -> {modules, []}
        is_list(v) or filter != nil -> {Enum.uniq(modules ++ [Enum]), []}
        true -> {modules, enum_note(v, ansi)}
      end

    [
      heading(desc, ansi),
      "\n",
      "  ",
      preview(v, width - 3, ansi),
      "\n",
      details(v, filter, ansi, width),
      case protocols(v) do
        [] -> []
        list -> ["\n", fact_line(heading("Protocols", ansi), "Protocols", list, width)]
      end,
      for mod <- modules, Code.ensure_loaded?(mod) do
        functions_in(mod, v, filter, ansi, width)
      end,
      enum_note
    ]
  end

  defp enum_note(v, ansi) do
    pairs = if is_map(v) and not is_struct(v), do: " (as {key, value} pairs)", else: ""

    [
      "\n",
      heading("Enumerable", ansi),
      "  Enum and Stream functions work on it#{pairs}: ",
      p("dir Enum", ansi, :info),
      "\n"
    ]
  end

  defp preview(v, room, ansi) do
    text = inspect(v, limit: 20, printable_limit: 200, width: :infinity, pretty: false)
    short = fit(text, room)
    # `#PID<...>` and friends would be coloured as a comment
    if String.starts_with?(short, "#"), do: short, else: hl(short, ansi)
  end

  # {"what it is", modules whose functions work on it}
  defp describe(v) when is_boolean(v), do: {"boolean (the atom #{v})", []}
  defp describe(nil), do: {"nil (an atom)", []}

  defp describe(v) when is_atom(v) do
    s = Atom.to_string(v)

    if String.starts_with?(s, "Elixir."),
      do: {"atom (no module named #{inspect(v)} is available)", [Atom]},
      else: {"atom", [Atom]}
  end

  defp describe(v) when is_integer(v), do: {"integer", [Integer]}
  defp describe(v) when is_float(v), do: {"float", [Float]}

  defp describe(v) when is_binary(v) do
    cond do
      String.printable?(v) ->
        {"string, #{plural(String.length(v), "character")}, #{plural(byte_size(v), "byte")}",
         [String]}

      String.valid?(v) ->
        {"string (UTF-8, not all printable), #{plural(byte_size(v), "byte")}", [String, :binary]}

      true ->
        {"binary, #{plural(byte_size(v), "byte")} (not valid UTF-8)", [:binary, Base]}
    end
  end

  defp describe(v) when is_bitstring(v), do: {"bitstring, #{plural(bit_size(v), "bit")}", []}
  defp describe([]), do: {"empty list", [List]}

  defp describe(v) when is_list(v) do
    case proper_length(v) do
      nil ->
        {"improper list (its tail is not a list)", [List]}

      n ->
        cond do
          Keyword.keyword?(v) ->
            {"keyword list, #{plural(n, "entry", "entries")}", [Keyword, List]}

          List.ascii_printable?(v) ->
            {"charlist, #{plural(n, "character")}", [List]}

          true ->
            {"list, #{plural(n, "element")}", [List]}
        end
    end
  end

  defp describe(%{__struct__: mod} = v) when is_atom(mod) do
    cond do
      Map.get(v, :__exception__) == true -> {"#{inspect(mod)} exception", [mod]}
      true -> {"%#{inspect(mod)}{} struct", [mod]}
    end
  end

  defp describe(v) when is_map(v), do: {"map, #{plural(map_size(v), "key")}", [Map]}
  defp describe(v) when is_tuple(v), do: {"tuple, #{plural(tuple_size(v), "element")}", [Tuple]}

  defp describe(v) when is_function(v) do
    {:arity, a} = Function.info(v, :arity)
    {"anonymous function, arity #{a}", [Function]}
  end

  defp describe(v) when is_pid(v) do
    state = if Process.alive?(v), do: "alive", else: "not alive"
    {"process (pid), #{state}", [Process]}
  end

  defp describe(v) when is_port(v), do: {"port", [Port]}
  defp describe(v) when is_reference(v), do: {"reference", []}

  defp proper_length(list) do
    length(list)
  rescue
    ArgumentError -> nil
  end

  defp plural(1, word), do: "1 #{word}"
  defp plural(n, word), do: "#{n} #{word}s"
  defp plural(1, word, _words), do: "1 #{word}"
  defp plural(n, _word, words), do: "#{n} #{words}"

  # Keys, fields, elements, process info.
  defp details(%{__struct__: mod} = v, filter, ansi, width) when is_atom(mod) do
    fields =
      v
      |> Map.delete(:__struct__)
      |> Map.delete(:__exception__)
      |> Enum.sort_by(fn {k, _} -> field_index(mod, k) end)

    message =
      if Map.get(v, :__exception__) == true do
        try do
          [p("  Message  ", ansi, :info), fit(Exception.message(v), width - 12), "\n"]
        rescue
          _ -> []
        end
      else
        []
      end

    [message, pairs("Fields", fields, &key_label/1, filter, ansi, width)]
  end

  defp details(v, filter, ansi, width) when is_map(v) do
    pairs("Keys", Enum.sort(v), &key_label/1, filter, ansi, width)
  end

  defp details([_ | _] = v, filter, ansi, width) do
    if proper_length(v) && Keyword.keyword?(v),
      do: pairs("Keys", v, &key_label/1, filter, ansi, width),
      else: []
  end

  defp details(v, _filter, ansi, width) when is_tuple(v) do
    elements = v |> Tuple.to_list() |> Enum.with_index(fn x, i -> {i, x} end)
    pairs("Elements", elements, &"elem #{&1}", nil, ansi, width)
  end

  defp details(v, filter, ansi, width) when is_pid(v) do
    keys = [
      :registered_name,
      :status,
      :message_queue_len,
      :current_function,
      :initial_call,
      :links,
      :memory
    ]

    case Process.info(v, keys) do
      nil ->
        []

      info ->
        info = Enum.map(info, fn {k, x} -> {k, if(k == :links, do: length(x), else: x)} end)
        pairs("Process.info", info, &Atom.to_string/1, filter, ansi, width)
    end
  end

  defp details(v, _filter, ansi, _width) when is_integer(v) do
    sign = if v < 0, do: "-", else: ""
    a = abs(v)

    [
      p("  Also written  ", ansi, :info),
      hl(
        ("#{sign}0x#{Integer.to_string(a, 16)}  #{sign}0o#{Integer.to_string(a, 8)}  " <>
           "#{sign}0b#{Integer.to_string(a, 2)}")
        |> fit(200),
        ansi
      ),
      "\n"
    ]
  end

  defp details(v, _filter, ansi, _width) when is_function(v) do
    case Function.info(v, :module) do
      {:module, m} when m in [:erl_eval, :elixir_eval] ->
        [p("  Defined at the prompt", ansi, :info), "\n"]

      {:module, m} ->
        {:name, n} = Function.info(v, :name)
        [p("  Defined in  ", ansi, :info), inspect(m), p("  (#{n})", ansi, :info), "\n"]
    end
  end

  defp details(_v, _filter, _ansi, _width), do: []

  defp field_index(mod, key) do
    Enum.find_index(struct_fields(mod), &(&1 == key)) || 1_000_000
  rescue
    _ -> 1_000_000
  end

  defp key_label(k) when is_atom(k) do
    s = inspect(k)
    if String.starts_with?(s, ":"), do: String.slice(s, 1..-1//1) <> ":", else: s <> " =>"
  end

  defp key_label(k), do: inspect(k, limit: 5, printable_limit: 40) <> " =>"

  # A labelled two-column list: key, value.
  defp pairs(title, pairs, label, filter, ansi, width) do
    total = length(pairs)
    pairs = Enum.filter(pairs, fn {k, _} -> matches?(label.(k), filter) end)
    shown = Enum.take(pairs, @shown)

    labels = Enum.map(shown, fn {k, _} -> label.(k) end)
    col = labels |> Enum.map(&Width.of/1) |> Enum.max(fn -> 0 end) |> min(28)

    count =
      if filter,
        do: "#{length(pairs)} of #{total} match #{describe_filter(filter)}",
        else: "#{total}"

    lines =
      for {{_k, x}, l} <- Enum.zip(shown, labels) do
        lw = Width.of(l)
        room = width - 1 - 2 - max(lw, col) - 2

        text = inspect(x, limit: 10, printable_limit: 200, width: :infinity, pretty: false)

        [
          "  ",
          l,
          String.duplicate(" ", max(col - lw, 0) + 2),
          value_text(fit(text, room), ansi),
          "\n"
        ]
      end

    more =
      if length(pairs) > @shown,
        do: [p("  ... #{length(pairs) - @shown} more\n", ansi, :info)],
        else: []

    if pairs == [],
      do: [],
      else: ["\n", heading(title, ansi), p(" (#{count})", ansi, :info), "\n", lines, more]
  end

  defp value_text(text, ansi) do
    if String.starts_with?(text, "#"), do: text, else: hl(text, ansi)
  end

  defp protocols(v) do
    loaded = for {m, _} <- :code.all_loaded(), do: m

    (@known_protocols ++ loaded)
    |> Enum.uniq()
    |> Enum.filter(&protocol?/1)
    |> Enum.reject(&(&1 in @boring_protocols))
    |> Enum.filter(&impl?(&1, v))
    |> Enum.map(&inspect/1)
    |> Enum.sort()
  end

  defp protocol?(m) do
    is_atom(m) and String.starts_with?(Atom.to_string(m), "Elixir.") and Code.ensure_loaded?(m) and
      function_exported?(m, :__protocol__, 1)
  end

  defp impl?(protocol, v) do
    Code.ensure_loaded?(protocol) and protocol.impl_for(v) != nil
  rescue
    _ -> false
  end

  # The functions of a module that work on the value, names only, in columns.
  defp functions_in(mod, v, filter, ansi, width) do
    {_, entries} = docs(mod)

    by_name =
      entries
      |> Enum.filter(&(&1.kind in [:function, :macro] and not &1.hidden))
      |> Enum.reject(&dunder?(&1.name))
      |> Enum.filter(&matches?(&1.name, filter))
      |> Enum.group_by(& &1.name, &arities/1)

    names =
      by_name
      |> Enum.map(fn {n, as} ->
        "#{n}/" <> (as |> List.flatten() |> Enum.uniq() |> Enum.sort() |> Enum.join(","))
      end)
      |> Enum.sort()

    note =
      cond do
        mod != Enum -> ""
        is_map(v) and not is_struct(v) -> " (they see {key, value} pairs)"
        not is_list(v) -> " (it is Enumerable; Stream works too)"
        true -> ""
      end

    if names == [] do
      []
    else
      [
        "\n",
        heading(["Functions in ", p(inspect(mod), ansi, :module)], ansi),
        p("#{note}  dir #{inspect(mod)}.name for one\n", ansi, :info),
        in_columns(names, width)
      ]
    end
  end

  # ---------------------------------------------------------------------------
  # dir(): the session

  defp scope_view(binding, filter, ansi, width) do
    {settings, vars} =
      binding
      |> Enum.sort()
      |> Enum.split_with(fn {k, _} -> String.starts_with?(Atom.to_string(k), "eli_") end)

    vars = Enum.filter(vars, fn {k, _} -> matches?(k, filter) end)

    var_lines =
      if vars == [] do
        [p(if(filter, do: "  (none match)\n", else: "  (none yet)\n"), ansi, :info)]
      else
        names = Enum.map(vars, fn {k, _} -> Atom.to_string(k) end)
        types = Enum.map(vars, fn {_, x} -> x |> describe() |> elem(0) |> short_type() end)
        nw = names |> Enum.map(&Width.of/1) |> Enum.max() |> min(24)
        tw = types |> Enum.map(&Width.of/1) |> Enum.max() |> min(20)

        for {{_k, x}, name, type} <- Enum.zip([vars, names, types]) do
          room = width - 1 - 2 - max(Width.of(name), nw) - 2 - max(Width.of(type), tw) - 2
          text = inspect(x, limit: 10, printable_limit: 100, width: :infinity, pretty: false)

          [
            "  ",
            pad(name, nw),
            "  ",
            p(pad(type, tw), ansi, :info),
            "  ",
            if(room >= 8, do: value_text(fit(text, room), ansi), else: []),
            "\n"
          ]
        end
      end

    helpers =
      for {mod, except} <- [{Eli.Helpers, []}, {IEx.Helpers, [v: 0, v: 1]}] do
        {_, entries} = docs(mod)

        names =
          entries
          |> Enum.filter(&(&1.kind in [:function, :macro] and not &1.hidden))
          |> Enum.reject(&({&1.name, &1.arity} in except))
          |> Enum.filter(&matches?(&1.name, filter))
          |> Enum.group_by(& &1.name, &arities/1)
          |> Enum.map(fn {n, as} ->
            "#{n}/" <> (as |> List.flatten() |> Enum.uniq() |> Enum.sort() |> Enum.join(","))
          end)
          |> Enum.sort()

        if names == [],
          do: [],
          else: [p("  #{inspect(mod)}\n", ansi, :module), in_columns(names, width, 4)]
      end

    [
      heading("Variables", ansi),
      p(" (#{length(vars)})", ansi, :info),
      "\n",
      var_lines,
      "\n",
      heading("Settings", ansi),
      p(" (%settings shows their values)", ansi, :info),
      "\n",
      in_columns(Enum.map(settings, fn {k, _} -> Atom.to_string(k) end), width),
      "\n",
      heading("Helpers", ansi),
      p(" (Kernel is imported too: dir Kernel)", ansi, :info),
      "\n",
      helpers,
      "\n",
      p(
        ("dir x: a value.  dir Enum: a module.  dir Enum.map: a function.  " <>
           ~s|dir Enum, "sort": only matching names.  h ...: the full docs.|)
        |> wrap(width - 1, ""),
        ansi,
        :info
      )
    ]
  end

  defp short_type(desc), do: desc |> String.split([",", " ("], parts: 2) |> hd()

  # ---------------------------------------------------------------------------
  # Docs

  # {module doc, entries}; without a docs chunk (Erlang modules built without
  # docs, modules defined at the prompt), the exported functions.
  defp docs(mod) do
    case Code.fetch_docs(mod) do
      {:docs_v1, _anno, _lang, _format, moduledoc, _meta, docs} ->
        {doc_text(moduledoc), Enum.map(docs, &entry/1)}

      _ ->
        {nil, exports(mod)}
    end
  end

  defp entry({{kind, name, arity}, anno, sigs, doc, meta}) do
    meta = if is_map(meta), do: meta, else: %{}

    %{
      kind: kind,
      name: name,
      arity: arity,
      defaults: Map.get(meta, :defaults, 0),
      signature: List.first(sigs) || "#{name}/#{arity}",
      doc: doc_text(doc),
      hidden: doc == :hidden or (doc == :none and dunder?(name)),
      deprecated: meta[:deprecated],
      line: anno_line(anno)
    }
  end

  defp exports(mod) do
    {funs, macros} =
      if function_exported?(mod, :__info__, 1),
        do: {mod.__info__(:functions), mod.__info__(:macros)},
        else: {mod.module_info(:exports) -- [module_info: 0, module_info: 1], []}

    for {kind, list} <- [function: funs, macro: macros], {n, a} <- list do
      %{
        kind: kind,
        name: n,
        arity: a,
        defaults: 0,
        signature: "#{n}/#{a}",
        doc: nil,
        hidden: dunder?(n),
        deprecated: nil,
        line: nil
      }
    end
  rescue
    _ -> []
  end

  defp dunder?(name) do
    s = Atom.to_string(name)
    String.starts_with?(s, "__") and String.ends_with?(s, "__")
  end

  defp anno_line(anno) do
    case :erl_anno.line(anno) do
      n when is_integer(n) and n > 0 -> n
      _ -> nil
    end
  rescue
    _ -> nil
  end

  defp doc_text(%{} = map) when map_size(map) > 0 do
    case Map.get(map, "en") || map |> Map.values() |> hd() do
      text when is_binary(text) -> text
      html when is_list(html) -> html_text(html)
      _ -> nil
    end
  end

  defp doc_text(_), do: nil

  # Erlang docs in the older "application/erlang+html" format.
  @blocks [:p, :div, :pre, :ul, :ol, :li, :dl, :dt, :dd, :h1, :h2, :h3, :h4, :h5, :h6, :br]
  defp html_text(list) when is_list(list), do: Enum.map_join(list, &html_text/1)
  defp html_text(text) when is_binary(text), do: text
  defp html_text({tag, _, content}) when tag in @blocks, do: html_text(content) <> "\n\n"
  defp html_text({_, _, content}), do: html_text(content)
  defp html_text(_), do: ""

  # The first paragraph of prose, as plain text on one line.
  defp first_paragraph(nil), do: nil

  defp first_paragraph(doc) do
    doc
    |> String.split(~r/\n[ \t]*\n/)
    |> Enum.map(&String.trim_trailing/1)
    |> Enum.find(fn para ->
      t = String.trim_leading(para)

      t != "" and not String.starts_with?(t, ["#", "```", "iex>", "> "]) and
        not String.starts_with?(para, "    ")
    end)
    |> case do
      nil -> nil
      para -> plain(para)
    end
  end

  defp plain(text) do
    text
    |> String.replace(~r/\[([^\]]*)\]\([^)]*\)/, "\\1")
    |> String.replace(~r/`([^`]*)`/, "\\1")
    |> String.replace(~r/\*\*([^*]+)\*\*/, "\\1")
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
  end

  # ---------------------------------------------------------------------------
  # Text

  defp matches?(_name, nil), do: true
  defp matches?(name, %Regex{} = re), do: Regex.match?(re, to_string(name))

  defp matches?(name, text),
    do: String.contains?(String.downcase(to_string(name)), String.downcase(text))

  defp describe_filter(%Regex{} = re), do: inspect(re)
  defp describe_filter(text), do: inspect(text)

  defp p(text, ansi, class), do: Style.paint(text, Map.get(ansi, class))
  defp heading(text, ansi), do: Style.paint(text, Map.get(ansi, :heading))

  defp error_line(text, ansi), do: [p("dir: " <> text, ansi, :error), "\n"]

  # Highlighted like typed code.
  defp hl(code, ansi), do: code |> Highlighter.render_lines(ansi) |> Enum.intersperse("\n")

  defp indent(iodata, pad) do
    iodata
    |> IO.iodata_to_binary()
    |> String.split("\n")
    |> Enum.map(&[pad, &1])
    |> Enum.intersperse("\n")
  end

  defp fit(text, room) do
    cond do
      Width.of(text) <= room -> text
      room <= 3 -> Width.truncate(text, max(room, 0))
      true -> Width.truncate(text, room - 3) <> "..."
    end
  end

  defp pad(text, w), do: text <> String.duplicate(" ", max(w - Width.of(text), 0))

  defp wrap(text, width, indent) do
    {lines, cur} =
      text
      |> String.split()
      |> Enum.reduce({[], ""}, fn word, {lines, cur} ->
        cond do
          cur == "" -> {lines, word}
          Width.of(cur) + 1 + Width.of(word) <= width -> {lines, cur <> " " <> word}
          true -> {[cur | lines], word}
        end
      end)

    [cur | lines]
    |> Enum.reverse()
    |> Enum.reject(&(&1 == ""))
    |> Enum.map(&[indent, &1, "\n"])
  end

  defp in_columns(items, width, indent \\ 2)
  defp in_columns([], _width, _indent), do: []

  defp in_columns(items, width, indent) do
    colw = (items |> Enum.map(&Width.of/1) |> Enum.max()) + 2
    per = max(div(width - 1 - indent, colw), 1)
    lead = String.duplicate(" ", indent)

    items
    |> Enum.chunk_every(per)
    |> Enum.map(fn row ->
      [lead, row |> Enum.map_join(&pad(&1, colw)) |> String.trim_trailing(), "\n"]
    end)
  end
end
