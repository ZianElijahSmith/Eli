defmodule Eli.Editor do
  @moduledoc """
  The interactive input line.

  Edits a multi-line `Eli.Buffer` with the keys that `Eli.Input` sends, and
  redraws it (syntax highlighted) after every batch of keys.

  Enter submits when the input is a complete expression and otherwise starts a
  new, auto-indented line. Up/Down move through the lines of a multi-line input
  first and only then through history, so a multi-line program from history can
  be walked line by line.

  Tab completes (`Eli.Complete`); when there are several choices they are listed
  under the input until the next key. Ctrl-R searches the history; the search
  line is drawn under the input, which shows the match.

  Output from background processes (and notices such as "the evaluator died")
  is printed above the input, which is then redrawn.
  """

  alias Eli.{Buffer, Complete, Highlighter, Keys, Style, Terminal, TTYIO, Width}

  # How long to wait for the rest of an escape sequence before a lone ESC counts
  # as the Escape key, and for the end of a bracketed paste.
  @esc_wait 100
  @paste_wait 3_000
  @undo_limit 200
  @kills [:kill_eol, :kill_bol, :kill_word, :kill_word_forward]

  @doc """
  Reads one input. `ctx` keys:

    * `:history`     - entries, newest first
    * `:prompt`, `:cont` - prompt iodata for the first / continuation lines
    * `:pw`          - visible width of both prompts
    * `:theme`       - compiled colours (`Eli.Style.compile/1`)
    * `:color?`      - highlight and colour the input
    * `:incomplete?` - `fn text -> boolean` (should Enter add a line?)
    * `:plain`       - `fn text -> text` applied when Enter is pressed (optional, see
                       `Eli.Plain`); the result is what is shown, run and kept
    * `:binding`, `:env` - the session, for completion
    * `:io`          - the `Eli.TTYIO` server (optional): background output is
                       printed above the input
    * `:on_message`  - `fn message -> nil | text` for other messages (optional):
                       text is printed above the input as a notice

  Returns `{:ok, text}`, `:interrupt` (Ctrl-C) or `:eof` (Ctrl-D on empty input,
  or the terminal went away).
  """
  def read(ctx) do
    ctx = Map.merge(%{binding: [], env: nil, io: nil, plain: & &1, on_message: fn _ -> nil end}, ctx)
    {rows, cols} = Terminal.size()

    # If the previous output did not end in a newline, start the prompt on a fresh
    # line instead of overwriting it (the same trick zsh uses).
    mark = if ctx.color?, do: "\e[7m%\e[0m", else: "%"
    IO.write([mark, String.duplicate(" ", max(cols - 1, 0)), "\r \r"])

    st = %{
      buf: Buffer.new(Process.delete(:eli_prefill) || ""),
      hist: ctx.history,
      idx: 0,
      draft: "",
      prefix: "",
      row: 0,
      top: 0,
      bottom: 0,
      rows: rows,
      cols: cols,
      pending: Process.delete(:eli_typeahead) || "",
      footer: nil,
      search: nil,
      undo: [],
      last: nil
    }

    if ctx.io, do: TTYIO.prompt_on(ctx.io, self())

    try do
      loop(st, ctx)
    after
      if ctx.io, do: TTYIO.prompt_off(ctx.io, &IO.write/1)
    end
  end

  defp loop(st, ctx) do
    case Keys.next(st.pending) do
      {:ok, key, rest} ->
        step(key, %{st | pending: rest}, ctx)

      :empty ->
        # draw only when caught up, not in the middle of a key or a paste
        st |> render(ctx) |> wait(ctx, :infinity)

      :incomplete ->
        timeout = if String.starts_with?(st.pending, "\e[200~"), do: @paste_wait, else: @esc_wait
        wait(st, ctx, timeout)
    end
  end

  defp step(key, st, ctx) do
    case dispatch(key, st, ctx) do
      {:cont, st} -> loop(st, ctx)
      {:done, result, st} -> finish(result, st, ctx)
    end
  end

  defp wait(st, ctx, timeout) do
    receive do
      {:eli_input, data} ->
        loop(%{st | pending: st.pending <> data <> more_input("")}, ctx)

      {:eli_input_closed, _reason} ->
        finish(:eof, st, ctx)

      :eli_winch ->
        st |> resize(ctx) |> render(ctx) |> wait(ctx, timeout)

      {:eli_output, from, ref, text} ->
        st = print_above(st, ctx, text)
        send(from, {ref, :done})
        wait(st, ctx, timeout)

      message ->
        case ctx.on_message.(message) do
          nil -> wait(st, ctx, timeout)
          text -> st |> print_above(ctx, Style.paint(text, ctx.theme[:error])) |> wait(ctx, timeout)
        end
    after
      timeout ->
        case Keys.flush(st.pending) do
          {:ok, key, rest} -> step(key, %{st | pending: rest}, ctx)
          :empty -> loop(st, ctx)
        end
    end
  end

  # Everything typed so far, so a paste or fast typing is handled in one go.
  defp more_input(acc) do
    receive do
      {:eli_input, data} -> more_input(acc <> data)
    after
      0 -> acc
    end
  end

  # -- finishing -------------------------------------------------------------------

  defp finish({:submit, text}, st, ctx) do
    # All of it, even if it is taller than the terminal: the scrollback then
    # holds the whole input, once.
    render(%{st | buf: Buffer.to_end(st.buf), footer: nil, search: nil}, ctx, true)
    IO.write("\r\n")
    if st.pending != "", do: Process.put(:eli_typeahead, st.pending)
    {:ok, text}
  end

  defp finish(:interrupt, st, ctx) do
    render(%{st | buf: Buffer.to_end(st.buf), footer: nil, search: nil}, ctx)
    IO.write("^C\r\n")
    :interrupt
  end

  defp finish(:eof, st, ctx) do
    render(%{st | footer: nil, search: nil}, ctx)
    IO.write("\r\n")
    :eof
  end

  # -- key handling ----------------------------------------------------------------

  defp dispatch(key, %{search: %{}} = st, ctx), do: search_key(key, st, ctx)

  defp dispatch(key, st, ctx) do
    # any key but Tab closes the list of completions
    st = if key == :tab, do: st, else: %{st | footer: nil}

    case handle(key, st, ctx) do
      {:cont, st} -> {:cont, %{st | last: kind(key)}}
      done -> done
    end
  end

  defp kind({:char, _}), do: :typing
  defp kind({:paste, _}), do: :paste
  defp kind(key), do: key

  defp handle({:char, c}, st, _ctx),
    do: {:cont, edit(st, &(&1 |> Buffer.insert(c) |> Buffer.dedent()), :typing)}

  defp handle({:paste, text}, st, _ctx), do: {:cont, edit(st, &Buffer.insert(&1, text))}

  defp handle(:enter, st, ctx) do
    text = ctx.plain.(Buffer.text(st.buf))

    if text != "" and ctx.incomplete?.(text),
      do: {:cont, edit(st, &Buffer.newline/1)},
      else: {:done, {:submit, text}, %{st | buf: Buffer.new(text)}}
  end

  defp handle(:newline, st, _ctx), do: {:cont, edit(st, &Buffer.newline/1)}
  defp handle(:tab, st, ctx), do: {:cont, complete(st, ctx)}
  defp handle(:backspace, st, _ctx), do: {:cont, edit(st, &Buffer.backspace/1)}
  defp handle(:delete, st, _ctx), do: {:cont, edit(st, &Buffer.delete/1)}
  defp handle(:left, st, _ctx), do: {:cont, edit(st, &Buffer.left/1)}
  defp handle(:right, st, _ctx), do: {:cont, edit(st, &Buffer.right/1)}
  defp handle(:word_left, st, _ctx), do: {:cont, edit(st, &Buffer.word_left/1)}
  defp handle(:word_right, st, _ctx), do: {:cont, edit(st, &Buffer.word_right/1)}
  defp handle(:home, st, _ctx), do: {:cont, edit(st, &Buffer.home/1)}
  defp handle(:end, st, _ctx), do: {:cont, edit(st, &Buffer.end_of_line/1)}
  defp handle(:kill_eol, st, _ctx), do: {:cont, kill(st, &Buffer.kill_eol/1, :forward)}
  defp handle(:kill_bol, st, _ctx), do: {:cont, kill(st, &Buffer.kill_bol/1, :backward)}
  defp handle(:kill_word, st, _ctx), do: {:cont, kill(st, &Buffer.kill_word/1, :backward)}

  defp handle(:kill_word_forward, st, _ctx),
    do: {:cont, kill(st, &Buffer.kill_word_forward/1, :forward)}

  defp handle(:yank, st, _ctx),
    do: {:cont, edit(st, &Buffer.insert(&1, Process.get(:eli_kill, "")))}

  defp handle(:undo, st, _ctx) do
    case st.undo do
      [previous | older] -> {:cont, %{st | buf: previous, undo: older}}
      [] -> {:cont, st}
    end
  end

  defp handle(:page_up, st, _ctx), do: {:cont, history_older(st)}
  defp handle(:page_down, st, _ctx), do: {:cont, history_newer(st)}
  defp handle(:search, st, _ctx), do: {:cont, %{st | search: new_search(st), footer: nil}}
  defp handle(:interrupt, st, _ctx), do: {:done, :interrupt, st}

  defp handle(:eof, st, _ctx) do
    if Buffer.text(st.buf) == "",
      do: {:done, :eof, st},
      else: {:cont, edit(st, &Buffer.delete/1)}
  end

  defp handle(:clear, st, _ctx) do
    IO.write("\e[H\e[2J")
    {:cont, %{st | row: 0}}
  end

  defp handle(:up, st, _ctx) do
    case Buffer.up(st.buf) do
      {:ok, buf} -> {:cont, %{st | buf: buf}}
      :edge -> {:cont, history_older(st)}
    end
  end

  defp handle(:down, st, _ctx) do
    case Buffer.down(st.buf) do
      {:ok, buf} -> {:cont, %{st | buf: buf}}
      :edge -> {:cont, history_newer(st)}
    end
  end

  # :escape, :cancel, :search_forward (outside a search), :ignore
  defp handle(_other, st, _ctx), do: {:cont, st}

  # Applies an edit; a change of the text can be undone (a run of typed
  # characters is undone in one step).
  defp edit(st, fun, kind \\ :edit) do
    buf = fun.(st.buf)

    cond do
      Buffer.text(buf) == Buffer.text(st.buf) -> %{st | buf: buf}
      kind == :typing and st.last == :typing -> %{st | buf: buf}
      true -> %{st | buf: buf, undo: Enum.take([st.buf | st.undo], @undo_limit)}
    end
  end

  # Deleted text goes to the kill buffer (Ctrl-Y puts it back); kills in a row
  # add up, as in readline.
  defp kill(st, fun, direction) do
    new = fun.(st.buf)
    killed = killed_text(st.buf, new)

    if killed != "" do
      before = if st.last in @kills, do: Process.get(:eli_kill, ""), else: ""
      Process.put(:eli_kill, if(direction == :forward, do: before <> killed, else: killed <> before))
    end

    edit(st, fn _ -> new end)
  end

  # Kills remove text right after the cursor (forward) or right before it.
  defp killed_text(old, new) do
    cond do
      byte_size(new.right) < byte_size(old.right) ->
        binary_part(old.right, 0, byte_size(old.right) - byte_size(new.right))

      byte_size(new.left) < byte_size(old.left) ->
        binary_part(old.left, byte_size(new.left), byte_size(old.left) - byte_size(new.left))

      true ->
        ""
    end
  end

  # -- completion ----------------------------------------------------------------

  # Tab at the start of a line indents; elsewhere it completes: the common start
  # of all choices is inserted, and if that adds nothing they are listed.
  defp complete(st, ctx) do
    line = st.buf.left |> String.split("\n") |> List.last()

    if String.trim(line) == "" do
      edit(st, &Buffer.insert(&1, "  "))
    else
      case Complete.complete(st.buf.left, ctx.binding, ctx.env) do
        {hint, [_ | _] = candidates} -> apply_completion(st, hint, candidates)
        _ -> st
      end
    end
  end

  defp apply_completion(st, hint, candidates) do
    common = candidates |> Enum.map(&elem(&1, 0)) |> Enum.uniq() |> common_prefix()

    if byte_size(common) > byte_size(hint) and String.starts_with?(common, hint) do
      rest = binary_part(common, byte_size(hint), byte_size(common) - byte_size(hint))
      edit(st, &Buffer.insert(&1, rest))
    else
      %{st | footer: {:list, candidates |> Enum.map(&elem(&1, 1)) |> Enum.uniq()}}
    end
  end

  defp common_prefix([first | rest]), do: Enum.reduce(rest, first, &common_prefix/2)

  defp common_prefix(a, b) do
    prefix = binary_part(a, 0, :binary.longest_common_prefix([a, b]))
    valid_utf8_prefix(prefix)
  end

  # don't split a multi-byte character
  defp valid_utf8_prefix(bin) do
    if String.valid?(bin), do: bin, else: valid_utf8_prefix(binary_part(bin, 0, byte_size(bin) - 1))
  end

  # -- history search (Ctrl-R) ---------------------------------------------------

  defp new_search(st), do: %{query: "", orig: st.buf, idx: 0, failed?: false}

  defp search_key(key, %{search: s} = st, ctx) do
    case key do
      {:char, c} ->
        {:cont, search_for(st, s.query <> c, max(s.idx, 1), :older)}

      {:paste, text} ->
        {:cont, search_for(st, s.query <> hd(String.split(text, "\n")), max(s.idx, 1), :older)}

      :backspace ->
        {:cont, search_for(st, drop_last(s.query), 1, :older)}

      :search ->
        query = if s.query == "", do: Process.get(:eli_last_search, ""), else: s.query
        {:cont, search_for(st, query, s.idx + 1, :older)}

      :search_forward ->
        {:cont, search_for(st, s.query, s.idx - 1, :newer)}

      :enter ->
        {:cont, accept_search(st)}

      k when k in [:escape, :cancel, :interrupt] ->
        {:cont, %{st | buf: s.orig, search: nil}}

      :ignore ->
        {:cont, st}

      # anything else (arrows, Ctrl-A, ...) keeps the match and does its job
      other ->
        dispatch(other, accept_search(st), ctx)
    end
  end

  defp search_for(%{search: s} = st, "", _from, _dir),
    do: %{st | buf: s.orig, search: %{s | query: "", idx: 0, failed?: false}}

  defp search_for(%{search: s} = st, query, from, dir) do
    case find(st.hist, query, from, dir) do
      {entry, i} -> %{st | buf: at_match(entry, query), search: %{s | query: query, idx: i, failed?: false}}
      nil -> %{st | search: %{s | query: query, failed?: true}}
    end
  end

  # History entries are numbered from 1 (newest): `:older` looks at `from`,
  # `from + 1`, ..., `:newer` at `from`, `from - 1`, ..., 1.
  defp find(hist, query, from, dir) do
    matches? = matcher(query)
    numbered = Enum.with_index(hist, 1)

    candidates =
      case dir do
        :older -> Enum.drop(numbered, max(from - 1, 0))
        :newer -> numbered |> Enum.take(max(from, 0)) |> Enum.reverse()
      end

    Enum.find(candidates, fn {entry, _} -> matches?.(entry) end)
  end

  # Smart case: a query in lower case matches any case.
  defp matcher(query) do
    if query == String.downcase(query),
      do: &String.contains?(String.downcase(&1), query),
      else: &String.contains?(&1, query)
  end

  # The match with the cursor at its start.
  defp at_match(entry, query) do
    hay = if query == String.downcase(query), do: String.downcase(entry), else: entry

    with true <- byte_size(hay) == byte_size(entry),
         {pos, _} <- :binary.match(hay, query),
         left = binary_part(entry, 0, pos),
         true <- String.valid?(left) do
      %Buffer{left: left, right: binary_part(entry, pos, byte_size(entry) - pos)}
    else
      _ -> Buffer.new(entry)
    end
  end

  defp accept_search(%{search: s} = st) do
    if s.query != "", do: Process.put(:eli_last_search, s.query)
    st = %{st | search: nil}

    # Up/Down continue from the match; Down past the newest entry restores the draft.
    if s.idx > 0, do: %{st | idx: s.idx, draft: Buffer.text(s.orig), prefix: ""}, else: st
  end

  defp drop_last(text), do: text |> String.split_at(-1) |> elem(0)

  # -- history -----------------------------------------------------------------

  # Browsing starts from what has been typed so far: if that is a single line it
  # acts as a prefix filter (type `Enum.` then Up).
  defp start_browsing(%{idx: 0} = st) do
    draft = Buffer.text(st.buf)
    %{st | draft: draft, prefix: if(String.contains?(draft, "\n"), do: "", else: draft)}
  end

  defp start_browsing(st), do: st

  defp history_older(st) do
    st = start_browsing(st)

    found =
      st.hist
      |> Enum.with_index(1)
      |> Enum.drop(st.idx)
      |> Enum.find(fn {entry, _} -> String.starts_with?(entry, st.prefix) end)

    case found do
      # cursor at the end, so Up keeps walking up through a multi-line entry
      {entry, i} -> %{st | idx: i, buf: Buffer.new(entry)}
      nil -> st
    end
  end

  defp history_newer(%{idx: 0} = st), do: st

  defp history_newer(st) do
    found =
      st.hist
      |> Enum.with_index(1)
      |> Enum.take(st.idx - 1)
      |> Enum.reverse()
      |> Enum.find(fn {entry, _} -> String.starts_with?(entry, st.prefix) end)

    case found do
      # cursor at the start, so Down keeps walking down through a multi-line entry
      {entry, i} -> %{st | idx: i, buf: entry |> Buffer.new() |> Buffer.to_start()}
      nil -> %{st | idx: 0, buf: Buffer.new(st.draft)}
    end
  end

  # -- drawing -------------------------------------------------------------------

  # Redraws the input region: the input and the lines under it (completions or
  # the search line). Input taller than the terminal is shown through a window
  # of whole lines that keeps the cursor in view (lines `st.top` to `st.bottom`),
  # so none of it scrolls off the top, and into the scrollback, while it is
  # edited; `full?` draws every line. `st.row` is the terminal row of the cursor,
  # counted from the first row drawn.
  defp render(st, ctx, full? \\ false) do
    {plain, crow, ccol} = Buffer.position(st.buf)

    colored =
      if ctx.color?, do: Highlighter.render_lines(Buffer.text(st.buf), ctx.theme), else: plain

    layouts = Enum.map(plain, &layout(&1, ctx.pw, st.cols))
    heights = Enum.map(layouts, &elem(&1, 0))
    {footer, footer_cursor} = footer(st, ctx, Enum.sum(heights))

    {top, bottom} =
      if full?,
        do: {0, length(heights) - 1},
        else: window(heights, crow, st.top, st.rows - length(footer))

    body =
      [colored, layouts]
      |> Enum.zip()
      |> Enum.with_index()
      |> Enum.slice(top..bottom//1)
      |> Enum.map(fn {{c, {_rows, pad?}}, i} ->
        [if(i == 0, do: ctx.prompt, else: ctx.cont), c, if(pad?, do: " ", else: "")]
      end)
      |> Enum.intersperse("\r\n")

    drawn = heights |> Enum.slice(top..bottom//1) |> Enum.sum()
    {line_row, col} = cursor_at(Enum.at(plain, crow), ccol, ctx.pw, st.cols)
    cursor_row = (heights |> Enum.slice(top, crow - top) |> Enum.sum()) + line_row
    last_row = drawn - 1 + length(footer)

    {target_row, target_col} =
      case footer_cursor do
        nil -> {cursor_row, col}
        {row, col} -> {drawn + row, col}
      end

    IO.write([
      cursor("A", st.row),
      "\r\e[J",
      body,
      Enum.map(footer, &["\r\n", &1]),
      cursor("A", last_row - target_row),
      "\r",
      cursor("C", target_col)
    ])

    %{st | row: target_row, top: top, bottom: bottom}
  end

  # The lines to draw, `{first, last}`: as many whole lines as fit in `room`
  # rows, always including the cursor's line `crow`, moving as little as possible
  # from the previous first line `top` (like scrolling in an editor). When all
  # the lines from some point to the end fit, the window ends at the last line.
  defp window(heights, crow, top, room) do
    room = max(room, 1)
    last_line = length(heights) - 1
    sums = heights |> Enum.scan(&(&1 + &2)) |> then(&List.to_tuple([0 | &1]))
    rows = fn first, last -> elem(sums, last + 1) - elem(sums, first) end

    top = top |> min(crow) |> max(0)
    top = Enum.find(top..crow//1, crow, &(rows.(&1, crow) <= room))
    top = Enum.find(0..top//1, top, &(rows.(&1, last_line) <= room))
    {top, Enum.find(last_line..crow//-1, crow, &(rows.(top, &1) <= room))}
  end

  # {terminal rows, padding?} of a line drawn after a prompt `pw` columns wide. A
  # line that ends exactly at the right edge gets a padding space, which moves
  # the terminal's cursor to the next row so ours has somewhere to be.
  defp layout(line, pw, cols) do
    {row, col} = line |> String.graphemes() |> advance(0, pw, cols)
    if col >= cols, do: {row + 2, true}, else: {row + 1, false}
  end

  # {row, column} of the cursor `ccol` graphemes into `line`.
  defp cursor_at(line, ccol, pw, cols) do
    {row, col} = line |> String.graphemes() |> Enum.take(ccol) |> advance(0, pw, cols)
    if col >= cols, do: {row + 1, 0}, else: {row, col}
  end

  # Places graphemes like the terminal does: a character that doesn't fit on the
  # row (a wide one in the last column, say) goes to the start of the next.
  defp advance([], row, col, _cols), do: {row, col}

  defp advance([g | rest], row, col, cols) do
    w = Width.grapheme(g)
    {row, col} = if w > 0 and col + w > cols, do: {row + 1, 0}, else: {row, col}
    advance(rest, row, col + w, cols)
  end

  # Lines under the input and, for the search line, where the cursor goes.
  defp footer(%{search: %{} = s} = st, ctx, _input_rows) do
    label = if s.failed?, do: "history search (no match): ", else: "history search: "
    text = Width.truncate(label <> s.query, st.cols - 1)
    room = st.cols - 1 - Width.of(text)

    hint =
      if s.query == "" and room > 10,
        do: Style.paint(Width.truncate("  Ctrl-R older, Ctrl-S newer, Enter keep, Esc cancel", room), ctx.theme[:info]),
        else: ""

    {[[text, hint]], {0, Width.of(text)}}
  end

  defp footer(%{footer: {:list, labels}} = st, ctx, input_rows) do
    # At least half the screen: the input then shows fewer of its lines for a while.
    room = Enum.max([st.rows - input_rows - 1, div(st.rows - 1, 2), 1])
    {list_lines(labels, st.cols, room, ctx), nil}
  end

  defp footer(_st, _ctx, _input_rows), do: {[], nil}

  # Labels in columns, at most `room` lines.
  defp list_lines(labels, cols, room, ctx) do
    width = (labels |> Enum.map(&Width.of/1) |> Enum.max()) + 2
    per_row = max(div(cols - 1, width), 1)

    lines =
      labels
      |> Enum.chunk_every(per_row)
      |> Enum.map(fn row ->
        row
        |> Enum.map_join(&(&1 <> String.duplicate(" ", max(width - Width.of(&1), 0))))
        |> String.trim_trailing()
        |> Width.truncate(cols - 1)
      end)

    if length(lines) <= room do
      lines
    else
      more = length(labels) - (room - 1) * per_row
      Enum.take(lines, room - 1) ++ [Style.paint("... #{more} more (type a few more letters)", ctx.theme[:info])]
    end
  end

  # After a resize: where is the cursor now? Most terminals re-wrap the lines,
  # so it is at the same place in the text, laid out at the new width.
  defp resize(st, ctx) do
    drain_winch()
    {rows, cols} = Terminal.refresh_size()
    {plain, crow, ccol} = Buffer.position(st.buf)
    heights = Enum.map(plain, &(&1 |> layout(ctx.pw, cols) |> elem(0)))

    row =
      if st.search do
        # on the search line, under the lines on screen
        heights |> Enum.slice(st.top..st.bottom//1) |> Enum.sum()
      else
        {line_row, _} = cursor_at(Enum.at(plain, crow), ccol, ctx.pw, cols)
        (heights |> Enum.slice(st.top, max(crow - st.top, 0)) |> Enum.sum()) + line_row
      end

    %{st | rows: rows, cols: cols, row: row}
  end

  defp drain_winch do
    receive do
      :eli_winch -> drain_winch()
    after
      30 -> :ok
    end
  end

  # Prints `text` above the input and redraws the input under it.
  defp print_above(st, ctx, text) do
    text = IO.iodata_to_binary(text)
    newline = if String.ends_with?(text, "\n"), do: "", else: "\n"
    IO.write([cursor("A", st.row), "\r\e[J", text, newline])
    render(%{st | row: 0}, ctx)
  end

  defp cursor(_dir, n) when n <= 0, do: ""
  defp cursor(dir, n), do: ["\e[", Integer.to_string(n), dir]
end
