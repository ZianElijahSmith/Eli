defmodule Eli.Editor do
  @moduledoc """
  The interactive input line.

  Reads keys from the terminal, edits a multi-line `Eli.Buffer`, and redraws it
  (syntax highlighted) after every batch of keys.

  Enter submits when the input is a complete expression and otherwise starts a
  new, auto-indented line. Up/Down move through the lines of a multi-line input
  first and only then through history, so a multi-line program from history can
  be walked line by line.
  """

  alias Eli.{Buffer, Highlighter, Keys, Terminal}

  @doc """
  Reads one input. `ctx` keys:

    * `:tty`         - the file from `Eli.Terminal.open/0`
    * `:cols`        - terminal width
    * `:history`     - entries, newest first
    * `:prompt`, `:cont` - prompt iodata for the first / continuation lines
    * `:pw`          - visible width of both prompts
    * `:theme`       - compiled colours (`Eli.Style.compile/1`)
    * `:color?`      - highlight and colour the input
    * `:incomplete?` - `fn text -> boolean` (should Enter add a line?)

  Returns `{:ok, text}`, `:interrupt` (Ctrl-C) or `:eof` (Ctrl-D on empty input).
  """
  def read(ctx), do: run(ctx, ctx.cols)

  defp run(ctx, cols) do
    # If the previous output did not end in a newline, start the prompt on a fresh
    # line instead of overwriting it (the same trick zsh uses).
    mark = if ctx.color?, do: "\e[7m%\e[0m", else: "%"
    IO.write([mark, String.duplicate(" ", max(cols - 1, 0)), "\r \r"])

    st = %{
      buf: Buffer.new(),
      hist: ctx.history,
      idx: 0,
      draft: "",
      prefix: "",
      row: 0,
      cols: cols,
      pending: Process.delete(:eli_typeahead) || ""
    }

    loop(st, ctx)
  end

  defp loop(st, ctx) do
    case Keys.next(st.pending) do
      {:ok, key, rest} ->
        case handle(key, %{st | pending: rest}, ctx) do
          {:cont, st} -> loop(st, ctx)
          {:done, result, st} -> finish(result, st, ctx)
        end

      other when other in [:empty, :incomplete] ->
        # draw only when we are caught up, not in the middle of a key or a paste
        st = if other == :empty, do: render(st, ctx), else: st

        case Terminal.read(ctx.tty) do
          {:ok, data} -> loop(%{st | pending: st.pending <> data}, ctx)
          _ -> finish(:eof, st, ctx)
        end
    end
  end

  # -- finishing -------------------------------------------------------------------

  defp finish({:submit, text}, st, ctx) do
    render(%{st | buf: Buffer.to_end(st.buf)}, ctx)
    IO.write("\r\n")
    if st.pending != "", do: Process.put(:eli_typeahead, st.pending)
    {:ok, text}
  end

  defp finish(:interrupt, st, ctx) do
    render(%{st | buf: Buffer.to_end(st.buf)}, ctx)
    IO.write("^C\r\n")
    :interrupt
  end

  defp finish(:eof, _st, _ctx) do
    IO.write("\r\n")
    :eof
  end

  # -- key handling ----------------------------------------------------------------

  defp handle({:char, c}, st, _ctx),
    do: {:cont, edit(st, &(&1 |> Buffer.insert(c) |> Buffer.dedent()))}

  defp handle({:paste, text}, st, _ctx), do: {:cont, edit(st, &Buffer.insert(&1, text))}

  defp handle(:enter, st, ctx) do
    text = Buffer.text(st.buf)

    if text != "" and ctx.incomplete?.(text),
      do: {:cont, edit(st, &Buffer.newline/1)},
      else: {:done, {:submit, text}, st}
  end

  defp handle(:newline, st, _ctx), do: {:cont, edit(st, &Buffer.newline/1)}
  defp handle(:tab, st, _ctx), do: {:cont, edit(st, &Buffer.insert(&1, "  "))}
  defp handle(:backspace, st, _ctx), do: {:cont, edit(st, &Buffer.backspace/1)}
  defp handle(:delete, st, _ctx), do: {:cont, edit(st, &Buffer.delete/1)}
  defp handle(:left, st, _ctx), do: {:cont, edit(st, &Buffer.left/1)}
  defp handle(:right, st, _ctx), do: {:cont, edit(st, &Buffer.right/1)}
  defp handle(:word_left, st, _ctx), do: {:cont, edit(st, &Buffer.word_left/1)}
  defp handle(:word_right, st, _ctx), do: {:cont, edit(st, &Buffer.word_right/1)}
  defp handle(:home, st, _ctx), do: {:cont, edit(st, &Buffer.home/1)}
  defp handle(:end, st, _ctx), do: {:cont, edit(st, &Buffer.end_of_line/1)}
  defp handle(:kill_eol, st, _ctx), do: {:cont, edit(st, &Buffer.kill_eol/1)}
  defp handle(:kill_bol, st, _ctx), do: {:cont, edit(st, &Buffer.kill_bol/1)}
  defp handle(:kill_word, st, _ctx), do: {:cont, edit(st, &Buffer.kill_word/1)}
  defp handle(:page_up, st, _ctx), do: {:cont, history_older(st)}
  defp handle(:page_down, st, _ctx), do: {:cont, history_newer(st)}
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

  defp handle(_other, st, _ctx), do: {:cont, st}

  defp edit(st, fun), do: %{st | buf: fun.(st.buf)}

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

  # Redraws the whole input region. Each logical line takes
  # div(prompt + length, cols) + 1 terminal rows (a line that exactly fills a row
  # gets one padding space so the cursor has somewhere to be).
  defp render(st, ctx) do
    {plain, row, col} = Buffer.position(st.buf)

    colored =
      if ctx.color?, do: Highlighter.render_lines(Buffer.text(st.buf), ctx.theme), else: plain

    cols = st.cols
    pw = ctx.pw

    rows = Enum.map(plain, &(div(pw + String.length(&1), cols) + 1))

    body =
      colored
      |> Enum.zip(plain)
      |> Enum.with_index()
      |> Enum.map(fn {{c, p}, i} ->
        len = pw + String.length(p)
        pad = if len > 0 and rem(len, cols) == 0, do: " ", else: ""
        [if(i == 0, do: ctx.prompt, else: ctx.cont), c, pad]
      end)
      |> Enum.intersperse("\r\n")

    abs_col = pw + col
    target_row = rows |> Enum.take(row) |> Enum.sum() |> Kernel.+(div(abs_col, cols))
    last_row = Enum.sum(rows) - 1

    IO.write([
      cursor("A", st.row),
      "\r\e[J",
      body,
      cursor("A", last_row - target_row),
      "\r",
      cursor("C", rem(abs_col, cols))
    ])

    %{st | row: target_row}
  end

  defp cursor(_dir, n) when n <= 0, do: ""
  defp cursor(dir, n), do: ["\e[", Integer.to_string(n), dir]
end
