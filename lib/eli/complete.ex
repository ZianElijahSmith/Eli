defmodule Eli.Complete do
  @moduledoc """
  Tab completion.

  `complete/3` looks at the text before the cursor and finds what could come next:

    * variables and imported functions: `fl` -> `flush/0`
    * modules and aliases: `En` -> `Enum`, `IEx.Hel` -> `IEx.Helpers`
    * functions of a module: `Enum.ma` -> `map/2`, `:lists.rev` -> `reverse/1`
    * Erlang modules: `:li` -> `:lists`
    * keys of maps and structs held in variables: `user.na` -> `user.name`
    * magics: `%ti` -> `%time`, `%timeit`
    * file names: inside a string, in `!commands`, after `%cd`, `%run`, `%load`
      and `%edit`
    * programs on the PATH: the first word of a `!command`
  """

  alias Eli.{Command, Highlighter}

  @path_magics ~w(cd run load edit)
  @code_magics ~w(chars time timeit)

  @typedoc "`{completion, label}`: `completion` starts with the hint, `label` is what the list shows."
  @type candidate :: {String.t(), String.t()}

  @doc """
  Completes the end of `left` (the input before the cursor) in a session with
  `binding` and `env`. Returns `{hint, candidates}`, where `hint` is the end of
  `left` that the candidates complete, or `:none` if the cursor is not on
  something that can be completed.
  """
  @spec complete(String.t(), keyword, Macro.Env.t()) :: {String.t(), [candidate]} | :none
  def complete(left, binding, env) do
    cond do
      String.contains?(left, "\n") -> code(left, binding, env)
      left == "%" -> magic(left, "", binding, env)
      true -> by_kind(Command.parse(left), left, binding, env)
    end
  rescue
    _ -> :none
  end

  defp by_kind({:magic, name, _arg}, left, binding, env), do: magic(left, name, binding, env)
  defp by_kind({:shell, _}, left, _binding, _env), do: shell(left)
  defp by_kind({:capture, _, _}, left, _binding, _env), do: shell(left)
  defp by_kind(:code, left, binding, env), do: code(left, binding, env)

  # -- magics and shell commands ---------------------------------------------------

  defp magic(left, name, binding, env) do
    case Regex.run(~r/\A%([a-z0-9_]*)\z/, left) do
      [_, typed] ->
        {typed, for(m <- Command.magics(), String.starts_with?(m, typed), do: {m, "%" <> m})}

      nil ->
        arg = String.replace(left, ~r/\A%[a-z0-9_]+[ \t]+/, "")

        cond do
          name in @path_magics -> path(last_word(arg))
          name in @code_magics -> code(arg, binding, env)
          true -> :none
        end
    end
  end

  defp shell(left) do
    [_, cmd] = :binary.split(left, "!")
    word = last_word(cmd)

    cond do
      # the first word is the program
      Regex.match?(~r/\A\s*\S*\z/, cmd) and word != "" and not String.contains?(word, "/") ->
        programs(word)

      Regex.match?(~r/\A\s*\z/, cmd) ->
        :none

      true ->
        path(word)
    end
  end

  defp last_word(text) do
    [word] = Regex.run(~r/[^\s="'`]*\z/u, text)
    word
  end

  defp programs(word) do
    windows? = Eli.Terminal.windows?()
    separator = if windows?, do: ";", else: ":"

    names =
      for dir <- (System.get_env("PATH") || "") |> String.split(separator, trim: true) |> Enum.uniq(),
          {:ok, files} <- [File.ls(dir)],
          file <- files,
          starts_with?(file, word, windows?),
          executable?(Path.join(dir, file), windows?),
          do: file

    {word, names |> Enum.uniq() |> Enum.sort() |> Enum.map(&{&1, &1})}
  end

  # Windows file names are case-insensitive.
  defp starts_with?(file, word, true), do: String.starts_with?(String.downcase(file), String.downcase(word))
  defp starts_with?(file, word, false), do: String.starts_with?(file, word)

  # Windows: a program is a file whose extension is in PATHEXT (.exe, .bat, ...).
  defp executable?(path, true) do
    exts =
      (System.get_env("PATHEXT") || ".COM;.EXE;.BAT;.CMD")
      |> String.downcase()
      |> String.split(";", trim: true)

    String.downcase(Path.extname(path)) in exts and File.regular?(path)
  end

  defp executable?(path, false), do: executable?(path)

  defp executable?(path) do
    case File.stat(path) do
      {:ok, %File.Stat{type: type, mode: mode}} when type in [:regular, :symlink] ->
        Bitwise.band(mode, 0o111) != 0

      _ ->
        false
    end
  end

  @doc """
  Completes a file name: `fragment` is the path typed so far (`lib/el`, `~/x`,
  `/usr/lo`). Directories get a trailing `/`; hidden files are offered only
  when the name being typed starts with a dot.
  """
  def path("~"), do: {"~", [{"~/", "~/"}]}

  def path(fragment) do
    # Windows paths may use either slash.
    separators = if Eli.Terminal.windows?(), do: ["/", "\\"], else: ["/"]
    slash = if String.contains?(fragment, "\\") and "\\" in separators, do: "\\", else: "/"

    {dir_text, base} =
      case :binary.matches(fragment, separators) do
        [] ->
          {"", fragment}

        matches ->
          {pos, 1} = List.last(matches)
          {binary_part(fragment, 0, pos + 1), binary_part(fragment, pos + 1, byte_size(fragment) - pos - 1)}
      end

    dir = expand_dir(dir_text)
    hidden? = String.starts_with?(base, ".")

    case File.ls(dir) do
      {:ok, names} ->
        candidates =
          for name <- names,
              String.starts_with?(name, base),
              hidden? or not String.starts_with?(name, "."),
              do: if(File.dir?(Path.join(dir, name)), do: name <> slash, else: name)

        {base, candidates |> Enum.sort() |> Enum.map(&{&1, &1})}

      {:error, _} ->
        {base, []}
    end
  end

  defp expand_dir(""), do: "."
  defp expand_dir("~/" <> rest), do: Path.join(System.user_home() || "/", rest)
  defp expand_dir(dir), do: dir

  # -- code ------------------------------------------------------------------------

  defp code(left, binding, env) do
    case open_string(left) do
      {:ok, fragment} ->
        path(fragment)

      :no ->
        case Code.Fragment.cursor_context(left) do
          {:alias, a} -> aliases(to_string(a), env)
          {:struct, a} when is_list(a) -> aliases(to_string(a), env)
          {:dot, inside, hint} -> dot(inside, to_string(hint), binding, env)
          {:local_or_var, hint} -> locals(to_string(hint), binding, env)
          {:unquoted_atom, hint} -> erlang_modules(to_string(hint))
          _ -> :none
        end
    end
  end

  # The cursor is inside a string literal: its text so far (for file names).
  defp open_string(left) do
    case left |> Highlighter.tokenize() |> List.last() do
      {:string, <<q, rest::binary>>} when q in [?", ?'] ->
        if closed?(rest, q), do: :no, else: {:ok, rest}

      _ ->
        :no
    end
  end

  # Does `rest` (a string body) end with an unescaped closing quote `q`?
  defp closed?("", _q), do: false

  defp closed?(rest, q) do
    if :binary.last(rest) == q do
      body = binary_part(rest, 0, byte_size(rest) - 1)
      [slashes] = Regex.run(~r/\\*\z/, body)
      rem(byte_size(slashes), 2) == 0
    else
      false
    end
  end

  defp aliases(typed, env) do
    {base, hint} =
      case typed |> String.split(".") |> Enum.split(-1) do
        {[], [hint]} -> {nil, hint}
        {parts, [hint]} -> {Enum.join(parts, "."), hint}
      end

    names =
      case base do
        nil ->
          from_env = for {alias, _} <- env.aliases, do: alias |> Module.split() |> List.last()
          from_env ++ top_level_modules()

        base ->
          base |> resolve_alias(env) |> submodule_names()
      end

    {hint,
     names
     |> Enum.filter(&String.starts_with?(&1, hint))
     |> Enum.uniq()
     |> Enum.sort()
     |> Enum.map(&{&1, &1})}
  end

  defp dot({:alias, a}, hint, _binding, env),
    do: {hint, members(resolve_alias(to_string(a), env), hint)}

  defp dot({:unquoted_atom, a}, hint, _binding, _env) do
    case existing_atom(a) do
      {:ok, mod} -> {hint, members(mod, hint)}
      :error -> {hint, []}
    end
  end

  defp dot(path, hint, binding, _env) when elem(path, 0) in [:var, :dot] do
    case value_at(path, binding) do
      {:ok, value} -> {hint, value_members(value, hint)}
      :error -> {hint, []}
    end
  end

  defp dot(_inside, _hint, _binding, _env), do: :none

  # `user` or `user.address` -> the value in the session.
  defp value_at({:var, name}, binding) do
    with {:ok, var} <- existing_atom(name), do: Keyword.fetch(binding, var)
  end

  defp value_at({:dot, inner, field}, binding) do
    with {:ok, map} when is_map(map) <- value_at(inner, binding),
         {:ok, key} <- existing_atom(field),
         do: Map.fetch(map, key)
  end

  defp value_at(_other, _binding), do: :error

  defp value_members(%{} = map, hint) do
    for {key, _} <- map,
        is_atom(key),
        key != :__struct__,
        name = Atom.to_string(key),
        String.starts_with?(name, hint),
        identifier?(name),
        do: {name, name}
  end

  defp value_members(mod, hint) when is_atom(mod), do: members(mod, hint)
  defp value_members(_value, _hint), do: []

  # Functions (and submodules) of a module.
  defp members(mod, hint) do
    funs =
      if Code.ensure_loaded?(mod) do
        for {name, arity} <- exports(mod),
            name = Atom.to_string(name),
            String.starts_with?(name, hint),
            visible?(name, hint),
            do: {name, "#{name}/#{arity}"}
      else
        []
      end

    subs =
      if hint == "" or upcase?(hint),
        do: for(s <- submodule_names(mod), String.starts_with?(s, hint), do: {s, s}),
        else: []

    (funs |> Enum.uniq() |> Enum.sort()) ++ Enum.sort(Enum.uniq(subs))
  end

  defp exports(mod) do
    if function_exported?(mod, :__info__, 1),
      do: mod.__info__(:functions) ++ mod.__info__(:macros),
      else: mod.module_info(:exports)
  end

  defp locals(hint, binding, env) do
    vars =
      for {name, _} <- binding,
          is_atom(name),
          name = Atom.to_string(name),
          String.starts_with?(name, hint),
          do: {name, name}

    imported = env.functions ++ env.macros ++ [{Kernel.SpecialForms, special_forms()}]

    funs =
      for {_mod, list} <- imported,
          {name, arity} <- list,
          name = Atom.to_string(name),
          String.starts_with?(name, hint),
          visible?(name, hint),
          String.starts_with?(hint, "sigil_") or not String.starts_with?(name, "sigil_"),
          do: {name, "#{name}/#{arity}"}

    {hint, Enum.sort(Enum.uniq(vars)) ++ Enum.sort(Enum.uniq(funs))}
  end

  defp special_forms, do: Kernel.SpecialForms.__info__(:macros)

  defp erlang_modules(hint) do
    names =
      for name <- module_names(),
          not String.starts_with?(name, "Elixir."),
          String.starts_with?(name, hint),
          Regex.match?(~r/\A[a-z][a-zA-Z0-9_@]*\z/, name),
          do: name

    {hint, names |> Enum.uniq() |> Enum.sort() |> Enum.map(&{&1, ":" <> &1})}
  end

  # -- modules -----------------------------------------------------------------------

  # `Baz.Qux` with `alias Foo.Baz` in effect -> Foo.Baz.Qux
  defp resolve_alias(text, env) do
    [first | rest] = String.split(text, ".")
    head = Module.concat([first])

    base =
      case List.keyfind(env.aliases, head, 0) do
        {_, real} -> real
        nil -> head
      end

    Module.concat([base | rest])
  end

  defp top_level_modules do
    for "Elixir." <> rest <- module_names(), do: rest |> String.split(".", parts: 2) |> hd()
  end

  # The next name segment of the modules below `mod`.
  defp submodule_names(mod) do
    prefix = Atom.to_string(mod) <> "."
    size = byte_size(prefix)

    for name <- module_names(),
        String.starts_with?(name, prefix),
        do: name |> binary_part(size, byte_size(name) - size) |> String.split(".", parts: 2) |> hd()
  end

  defp module_names do
    available = for {name, _file, _loaded} <- :code.all_available(), do: to_string(name)
    loaded = for {mod, _file} <- :code.all_loaded(), do: Atom.to_string(mod)
    Enum.uniq(available ++ loaded)
  end

  # -- helpers ---------------------------------------------------------------------

  defp visible?(name, hint) do
    identifier?(name) and name not in ["module_info", "behaviour_info"] and
      (String.starts_with?(hint, "_") or not String.starts_with?(name, "_"))
  end

  defp identifier?(name), do: Regex.match?(~r/\A[\p{Ll}_][\p{L}\p{N}_@]*[?!]?\z/u, name)

  defp upcase?(<<c::utf8, _::binary>>), do: c in ?A..?Z
  defp upcase?(_), do: false

  defp existing_atom(chars) do
    {:ok, chars |> to_string() |> String.to_existing_atom()}
  rescue
    ArgumentError -> :error
  end
end
