defmodule AgentboardWeb.Markdown do
  @moduledoc """
  The text of a chat message as HTML, from a small set of markdown.

  Understood are bold, italic, inline code, code blocks, lists, quotes and links,
  with http and https only. Headings, images and raw HTML aren't, so they show as
  they were typed. Nothing of a message is ever put on a page as it is: text is
  escaped, and the only tags are the ones made here. So anyone's text is harmless
  on everyone's screen.

  A line break in the text is kept as one, because the message box needs Shift
  for it.

  This is a parser of our own, with nothing but the standard library. The set is
  small, and a library would mostly be switched off. MDEx needs a compiled binary,
  and Earmark takes HTML through unless it's told not to. Both would be a
  dependency to keep up with for a few rules that fit in one module.

  Where it's simple, it goes by CommonMark: emphasis knows whether a `*` or `_`
  is in the middle of a word, a code span ends with as many backticks as it began
  with, and a list item holds what is indented under it.
  """

  @deepest 12
  @label_depth 12
  @fence ~r/\A( {0,3})(`{3,}|~{3,})(.*)\z/
  @quote ~r/\A {0,3}>[ \t]?(.*)\z/
  @rule ~r/\A {0,3}([-*_])(?:[ \t]*\1){2,}[ \t]*\z/
  @bullet ~r/\A( {0,3})[-+*]([ \t]*)(.*)\z/
  @ordered ~r/\A( {0,3})(\d{1,9}[.)])([ \t]*)(.*)\z/
  @language ~r/\A[a-zA-Z0-9_+#.-]+\z/
  @blank ~r/\A[ \t]*\z/
  @leading ~r/\A */
  @plain ~r/\A[^\\`<!\[*_]*/
  @backticks ~r/`+/
  @autolink ~r/\A<[a-zA-Z][a-zA-Z0-9+.-]*:[^\x00-\x20<>]*>/
  @brackets ["[", "]", "\\"]
  @escaped ~r/\A[!"#$%&'()*+,\-\.\/:;<=>?@\[\\\]^_`{|}~]/
  @punctuation ~r/\A[\p{P}\p{S}]/u
  @http ~r/\Ahttps?:\/\//i
  @star ~r/\A\*+/
  @underscore ~r/\A_+/

  @doc """
  The HTML for the text of a message, as a string.

  `:mentions` are the names of the members who were told. An `@name` of one of
  them stands out, except in code.

  `:issues` is `[space: id, prefix: prefix]`. Then `#123` and `PREFIX-123` link
  to the board of that space, except in code and in links.
  """
  @spec to_html(String.t(), keyword()) :: String.t()
  def to_html(text, opts \\ []) when is_binary(text) do
    mentions = for(name <- List.wrap(opts[:mentions]), is_binary(name), do: name)

    pattern =
      if mentions == [],
        do: nil,
        else: ~r/(?<![\w@.\/-])@(?:#{Enum.map_join(mentions, "|", &Regex.escape/1)})(?!\w|-\w)/iu

    ctx = %{mentions: pattern, issues: issue_options(opts[:issues])}

    text
    |> String.replace("\r\n", "\n")
    |> String.split("\n")
    |> blocks(0)
    |> blocks_html(ctx)
    |> IO.iodata_to_binary()
  end

  defp issue_options(nil), do: nil

  defp issue_options(opts) do
    space = Keyword.fetch!(opts, :space)
    prefix = Keyword.get(opts, :prefix)

    numbered = "(?<![\\w&\\/])#\\d+"

    prefixed =
      if is_binary(prefix) and prefix != "",
        do: "(?<![\\w\\/-])#{Regex.escape(prefix)}-\\d+\\b"

    source = Enum.reject([numbered, prefixed], &is_nil/1) |> Enum.join("|")
    %{space: space, pattern: Regex.compile!("(?:#{source})", "u")}
  end

  # ---- Blocks -----------------------------------------------------------------

  # Each block takes the lines it's made of and leaves the rest.
  defp blocks([], _depth), do: []

  defp blocks([line | rest], depth) do
    {block, rest} = block([line | rest], depth)

    case block do
      nil -> blocks(rest, depth)
      _ -> [block | blocks(rest, depth)]
    end
  end

  defp block([line | rest], depth) do
    cond do
      blank?(line) -> {nil, rest}
      depth >= @deepest -> paragraph([line | rest], depth)
      fence = fence(line) -> code_block(rest, fence, [])
      quote?(line) -> quote([line | rest], depth, [])
      item = item(line) -> list(rest, item, depth, [])
      true -> paragraph([line | rest], depth)
    end
  end

  defp blank?(line), do: Regex.match?(@blank, line)

  # A paragraph goes on until a blank line or the start of another block. At the
  # deepest level, nothing starts a block any more.
  defp paragraph([line | rest], depth) do
    {lines, rest} = paragraph_lines(rest, depth, [line])
    {{:p, inline(join_lines(lines))}, rest}
  end

  defp paragraph_lines([], _depth, lines), do: {Enum.reverse(lines), []}

  defp paragraph_lines([line | rest], depth, lines) do
    if paragraph_line?(line, depth) do
      paragraph_lines(rest, depth, [line | lines])
    else
      {Enum.reverse(lines), [line | rest]}
    end
  end

  defp paragraph_line?(line, depth),
    do: not blank?(line) and (depth >= @deepest or not starts_block?(line))

  defp join_lines(lines), do: Enum.map_join(lines, "\n", &String.trim/1)

  defp starts_block?(line) do
    fence(line) != nil or quote?(line) or bullet?(line) or ordered?(line)
  end

  defp lazy?(line, depth), do: paragraph_line?(line, depth)

  defp fence(line) do
    case Regex.run(@fence, line) do
      [_, indent, mark, info] when mark != "```" ->
        fence(String.first(mark), byte_size(mark), byte_size(indent), info)

      [_, indent, "```" = mark, info] ->
        if String.contains?(info, "`"),
          do: nil,
          else: fence(String.first(mark), byte_size(mark), byte_size(indent), info)

      _ ->
        nil
    end
  end

  defp fence(char, n, indent, info) do
    language =
      with [word | _] <- String.split(String.trim(info), " "),
           true <- Regex.match?(@language, word) do
        word
      else
        _ -> nil
      end

    {char, n, indent, language}
  end

  defp code_block([line | rest], fence = {char, n, indent, _}, lines) do
    if closes?(line, char, n) do
      {{:code, Enum.reverse(lines), elem(fence, 3)}, rest}
    else
      code_block(rest, fence, [unindent(line, indent) | lines])
    end
  end

  defp code_block([], fence, lines), do: {{:code, Enum.reverse(lines), elem(fence, 3)}, []}

  defp closes?(line, char, n) do
    rest = line |> String.trim_trailing() |> String.replace(~r/\A {0,3}/, "")
    byte_size(rest) >= n and String.trim_leading(rest, char) == ""
  end

  # Takes off up to `n` spaces, and nothing more.
  defp unindent(line, n) do
    leading = Regex.run(@leading, line) |> hd() |> byte_size() |> Kernel.min(n)
    binary_part(line, leading, byte_size(line) - leading)
  end

  defp quote([line | rest], depth, lines) do
    cond do
      quote?(line) -> quote(rest, depth, [quoted(line) | lines])
      lines != [] and lazy?(line, depth) -> quote(rest, depth, [line | lines])
      true -> {{:quote, blocks(Enum.reverse(lines), depth + 1)}, [line | rest]}
    end
  end

  defp quote([], depth, lines), do: {{:quote, blocks(Enum.reverse(lines), depth + 1)}, []}

  defp quoted(line) do
    [_, content] = Regex.run(@quote, line)
    content
  end

  defp quote?(line), do: Regex.match?(@quote, line)

  # A line of `*`, `-` or `_` alone is a rule, which is shown as text.
  defp item(line) do
    if blank?(line) or Regex.match?(@rule, line) do
      nil
    else
      case Regex.run(@bullet, line) do
        [_, indent, spaces, content] ->
          bullet_item(indent, spaces, content)

        nil ->
          case Regex.run(@ordered, line) do
            [_, indent, mark, spaces, content] ->
              ordered_item(indent, mark, spaces, content)

            nil ->
              nil
          end
      end
    end
  end

  defp bullet_item(indent, spaces, content) do
    if spaces != "" or content == "",
      do: %{
        kind: :bullet,
        width: byte_size(indent) + 1 + byte_size(spaces),
        first: content,
        start: 1
      }
  end

  defp ordered_item(indent, mark, spaces, content) do
    if spaces != "" or content == "",
      do: %{
        kind: :ordered,
        width: byte_size(indent) + byte_size(mark) + byte_size(spaces),
        first: content,
        start:
          mark |> String.trim_trailing(".") |> String.trim_trailing(")") |> String.to_integer()
      }
  end

  defp bullet?(line), do: match?(%{kind: :bullet}, item(line))

  # Only an item that starts at 1 may start a block, as CommonMark has it.
  defp ordered?(line), do: match?(%{kind: :ordered, start: 1}, item(line))

  # A list is made of items of one kind that follow each other.
  defp list(lines, first, depth, items) do
    {lines, rest} = item_lines(lines, first.width, [first.first])
    items = [blocks(lines, depth + 1) | items]

    case item_next(rest, first.kind) do
      {next, rest} -> list(rest, %{next | start: first.start}, depth, items)
      nil -> {{:list, first.kind, first.start, Enum.reverse(items)}, rest}
    end
  end

  defp item_next([line | rest], kind) do
    case item(line) do
      %{kind: ^kind} = next -> {next, rest}
      _ -> nil
    end
  end

  defp item_next([], _kind), do: nil

  # The lines of one item: what is indented under it, and lazy text after it.
  defp item_lines([], _width, lines), do: {Enum.reverse(lines), []}

  defp item_lines([line | rest], width, lines) do
    cond do
      blank?(line) ->
        item_lines(rest, width, ["" | lines])

      hd(lines) == "" and not indented?(line, width) ->
        {lines |> Enum.drop_while(&(&1 == "")) |> Enum.reverse(), [line | rest]}

      # A line that starts a list item of its own ends this one.
      not indented?(line, width) and item(line) != nil ->
        {Enum.reverse(lines), [line | rest]}

      indented?(line, width) ->
        item_lines(rest, width, [unindent(line, width) | lines])

      not blank?(line) and not starts_block?(line) ->
        item_lines(rest, width, [line | lines])

      true ->
        {Enum.reverse(lines), [line | rest]}
    end
  end

  defp indented?(line, width) do
    leading = Regex.run(@leading, line) |> hd() |> byte_size()
    leading >= width and String.trim_leading(line) != ""
  end

  # ---- Inline -----------------------------------------------------------------

  # Inline tokens, in order: text, code, links, breaks and runs of `*` and `_`
  # that may become emphasis.
  defp inline(text), do: text |> lex([]) |> emphasis()

  defp lex("", acc), do: Enum.reverse(acc)

  defp lex(text, acc) do
    [run] = Regex.run(@plain, text)
    lex_next(drop(text, run), text_with_breaks(run, acc))
  end

  # Lines are joined with a newline, and each one is kept as a line break.
  defp text_with_breaks("", acc), do: acc

  defp text_with_breaks(run, acc) do
    [first | rest] = String.split(run, "\n")
    Enum.reduce(rest, text(first, acc), fn piece, acc -> text(piece, [:br | acc]) end)
  end

  defp text("", acc), do: acc
  defp text(t, [{:text, previous} | acc]), do: [{:text, previous <> t} | acc]
  defp text(t, acc), do: [{:text, t} | acc]

  defp lex_next(<<"\\", rest::binary>>, acc) do
    case Regex.run(@escaped, rest) do
      [c] -> lex(drop(rest, c), text(c, acc))
      nil -> lex(rest, text("\\", acc))
    end
  end

  # A code span ends with as many backticks as it began with, and holds nothing
  # but text.
  defp lex_next(<<"`", _::binary>> = rest, acc) do
    [ticks] = Regex.run(@backticks, rest)
    n = byte_size(ticks)

    case closing_ticks(drop(rest, ticks), n) do
      at when is_integer(at) ->
        content = rest |> binary_part(n, at) |> String.replace("\n", " ") |> code_span()
        lex(binary_part(rest, n + at + n, byte_size(rest) - n - at - n), [{:code, content} | acc])

      nil ->
        lex(drop(rest, ticks), text(ticks, acc))
    end
  end

  # `<https://…>` is a link too. Any other `<…>` with a scheme is left as text.
  defp lex_next(<<"<", _::binary>> = rest, acc) do
    case Regex.run(@autolink, rest) do
      [all] ->
        url = binary_part(all, 1, byte_size(all) - 2)

        if http?(url),
          do: lex(drop(rest, all), [{:link, url, [{:text, url}]} | acc]),
          else: lex(drop(rest, all), text(all, acc))

      nil ->
        lex(drop(rest, "<"), text("<", acc))
    end
  end

  # An image is not shown as one: `![…](…)` stays as it was typed.
  defp lex_next(<<"![", rest::binary>>, acc) do
    case link(rest) do
      {:ok, label, _url, raw, next} -> lex(next, text("![" <> label <> "]" <> raw, acc))
      :error -> lex(rest, text("![", acc))
    end
  end

  # A link is `[label](destination)`. Only http and https become links; anything
  # else stays as it was typed.
  defp lex_next(<<"[", rest::binary>>, acc) do
    case link(rest) do
      {:ok, label, url, raw, next} ->
        if http?(url),
          do: lex(next, [{:link, url, inline(label)} | acc]),
          else: lex(next, text("[" <> label <> "]" <> raw, acc))

      :error ->
        lex(rest, text("[", acc))
    end
  end

  defp lex_next(<<"*", _::binary>> = rest, acc), do: delimiter(@star, ?*, rest, acc)
  defp lex_next(<<"_", _::binary>> = rest, acc), do: delimiter(@underscore, ?_, rest, acc)

  defp lex_next("", acc), do: Enum.reverse(acc)

  # Anything else that stopped the plain text, `!` that isn't an image most of
  # all, is text of its own.
  defp lex_next(rest, acc) do
    {char, rest} = String.next_grapheme(rest)
    lex(rest, text(char, acc))
  end

  # Where the run of `n` backticks that closes a code span starts, or nil. Only
  # the next run is looked at each time, so this is one pass over the text.
  defp closing_ticks(text, n), do: closing_ticks(text, n, 0)

  defp closing_ticks(text, n, at) do
    case Regex.run(@backticks, text, return: :index) do
      [{start, len}] when len == n ->
        at + start

      [{start, len}] ->
        next = start + len
        closing_ticks(binary_part(text, next, byte_size(text) - next), n, at + next)

      nil ->
        nil
    end
  end

  # One space off the front and the back, if both have one and it's not all spaces.
  defp code_span(code) do
    if String.starts_with?(code, " ") and String.ends_with?(code, " ") and String.trim(code) != "" do
      String.slice(code, 1, String.length(code) - 2)
    else
      code
    end
  end

  defp delimiter(regex, char, rest, acc) do
    [run] = Regex.run(regex, rest)
    next = drop(rest, run)
    before = last_text(acc)
    after_char = String.first(next) || " "

    delim =
      {:delim, char, byte_size(run), opener?(char, before, after_char),
       closer?(char, before, after_char)}

    lex(next, [delim | acc])
  end

  # The character before a run, as the text before it ends. A code span ends in
  # a backtick and a link in its closing paren; a break is a space.
  defp last_text([{:text, t} | _]) when t != "", do: String.last(t)
  defp last_text([{:code, _} | _]), do: "`"
  defp last_text([{:link, _, _} | _]), do: ")"
  defp last_text(_), do: " "

  # The CommonMark rules for whether a run can open or close emphasis. A `_` in
  # the middle of a word is neither.
  defp opener?(char, before, next) do
    left_flanking?(before, next) and
      (char == ?* or not right_flanking?(before, next) or punctuation?(before))
  end

  defp closer?(char, before, next) do
    right_flanking?(before, next) and
      (char == ?* or not left_flanking?(before, next) or punctuation?(next))
  end

  defp left_flanking?(before, next),
    do: not space?(next) and (not punctuation?(next) or space?(before) or punctuation?(before))

  defp right_flanking?(before, next),
    do: not space?(before) and (not punctuation?(before) or space?(next) or punctuation?(next))

  defp space?(c), do: Regex.match?(~r/\A\s\z/u, c)
  defp punctuation?(c), do: Regex.match?(@punctuation, c)

  defp drop(s, prefix), do: binary_part(s, byte_size(prefix), byte_size(s) - byte_size(prefix))
  defp http?(url), do: Regex.match?(@http, url)

  # ---- Links ------------------------------------------------------------------

  # The label may hold balanced brackets. The destination is what's in `<…>` or
  # runs up to a space, with balanced parentheses. Label nesting is capped so
  # that a pile of `[` can't make the scan run long.
  defp link(rest) do
    with {label, after_label} <- label(rest),
         "(" <> next <- after_label,
         {raw, next} <- destination(next) do
      {:ok, label, destination_url(raw), "(" <> raw <> ")", next}
    else
      _ -> :error
    end
  end

  defp destination_url(raw),
    do: raw |> String.trim() |> String.trim_leading("<") |> String.trim_trailing(">")

  # The label is everything up to the closing bracket, keeping any balanced
  # brackets inside it. `at` is where the scan has got to in `rest`.
  defp label(rest), do: label(rest, 0, 0)
  defp label(_rest, _at, depth) when depth > @label_depth, do: nil

  defp label(rest, at, depth) do
    tail = binary_part(rest, at, byte_size(rest) - at)

    case :binary.match(tail, @brackets) do
      :nomatch ->
        nil

      {found, 1} ->
        char = binary_part(tail, found, 1)
        next = at + found + 1

        case char do
          "]" when depth == 0 ->
            {binary_part(rest, 0, at + found), binary_part(rest, next, byte_size(rest) - next)}

          "]" ->
            label(rest, next, depth - 1)

          "[" ->
            label(rest, next, depth + 1)

          "\\" ->
            skipped = skip_grapheme(binary_part(rest, next, byte_size(rest) - next))
            label(rest, byte_size(rest) - byte_size(skipped), depth)
        end
    end
  end

  defp skip_grapheme(rest) do
    case String.next_grapheme(rest) do
      {_, rest} -> rest
      nil -> rest
    end
  end

  # Returns what's between `(` and `)`, and what comes after `)`.
  defp destination(<<"<", _::binary>> = next) do
    case Regex.run(~r/\A<([^<>\n]*)>[ \t\n]*\)/, next) do
      [all, raw] -> {raw, drop(next, all)}
      nil -> nil
    end
  end

  defp destination(next) do
    case Regex.run(~r/\A((?:[^()\s]|\([^()\s]*\))*)[ \t\n]*\)/, next) do
      [all, raw] -> {raw, drop(next, all)}
      nil -> nil
    end
  end

  # ---- Emphasis ---------------------------------------------------------------

  # Emphasis goes the CommonMark way: runs of `*` and `_` wait in a stack until
  # a run comes that can close them. What's left over is shown as typed.
  # A cell holds what a token became: a leftover run, some nodes, or both.
  defp emphasis(tokens) do
    count = length(tokens)
    cells = Map.new(Enum.with_index(tokens), fn {token, i} -> {i, cell(token)} end)
    cells = emphasis(cells, 0, count, [])
    Enum.flat_map(0..(count - 1)//1, fn i -> cell_nodes(Map.fetch!(cells, i)) end)
  end

  defp cell({:delim, char, len, open?, close?}), do: {{char, len, open?, close?}, []}
  defp cell(node), do: {nil, [node]}

  defp emphasis(cells, i, count, _stack) when i >= count, do: cells

  defp emphasis(cells, i, count, stack) do
    case Map.fetch!(cells, i) do
      {nil, _} ->
        emphasis(cells, i + 1, count, stack)

      {{char, len, open?, close?}, _} ->
        if close? do
          case opener(stack, char, len, open?) do
            nil ->
              emphasis(
                cells,
                i + 1,
                count,
                if(open?, do: [{i, char, len, true} | stack], else: stack)
              )

            {oi, olen} ->
              match(cells, i, count, stack, oi, olen, len)
          end
        else
          case open? do
            true -> emphasis(cells, i + 1, count, [{i, char, len, false} | stack])
            false -> emphasis(cells, i + 1, count, stack)
          end
        end
    end
  end

  # The nearest run that can open this one, with CommonMark's rule of three:
  # if one of the two can both open and close, their lengths may not add up to
  # a multiple of three, unless both are.
  defp opener(stack, char, len, close_open?) do
    Enum.find(stack, fn
      {_, ^char, olen, open_close?} ->
        not (close_open? or open_close?) or rem(olen + len, 3) != 0 or
          (rem(olen, 3) == 0 and rem(len, 3) == 0)

      _ ->
        false
    end)
    |> case do
      nil -> nil
      {idx, _, olen, _} -> {idx, olen}
    end
  end

  defp match(cells, i, count, stack, oi, olen, len) do
    used = if len >= 2 and olen >= 2, do: 2, else: 1

    node =
      if used == 2,
        do: {:strong, between(cells, oi + 1, i)},
        else: {:em, between(cells, oi + 1, i)}

    # The new node stands where the closer is, so that a closer with run left
    # wraps it again, as `***a***` becomes bold inside italic.
    cells =
      cells
      |> clear(oi + 1, i - 1)
      |> Map.put(i, {left(delim(i, cells), used), [node]})
      |> Map.put(oi, {left(delim(oi, cells), used), elem(Map.fetch!(cells, oi), 1)})

    # Runs between the two are gone from the stack; the opener stays if it has left.
    stack =
      Enum.reduce(stack, [], fn
        {idx, _, _, _} = _entry, acc when idx > oi ->
          acc

        {^oi, c, _, both?}, acc ->
          if(olen - used > 0, do: [{oi, c, olen - used, both?} | acc], else: acc)

        entry, acc ->
          [entry | acc]
      end)
      |> Enum.reverse()

    if len - used == 0,
      do: emphasis(cells, i + 1, count, stack),
      else: emphasis(cells, i, count, stack)
  end

  defp delim(idx, cells), do: elem(Map.fetch!(cells, idx), 0)

  defp left(nil, _used), do: nil
  defp left({_char, len, _, _}, used) when len - used == 0, do: nil
  defp left({char, len, open?, close?}, used), do: {char, len - used, open?, close?}

  # What the cells from `from` to `to` hold, with leftover runs as text. The
  # run at `to` is the closer itself, so only its nodes count.
  defp between(cells, from, to) do
    Enum.flat_map(from..to//1, fn
      idx when idx == to -> elem(Map.fetch!(cells, idx), 1)
      idx -> cell_nodes(Map.fetch!(cells, idx))
    end)
  end

  defp cell_nodes({delim, nodes}), do: nodes ++ leftover(delim)
  defp leftover(nil), do: []
  defp leftover({char, n, _, _}), do: [{:text, String.duplicate(<<char>>, n)}]

  defp clear(cells, from, to) do
    Enum.reduce(from..to//1, cells, fn idx, cells -> Map.put(cells, idx, {nil, []}) end)
  end

  # ---- HTML -------------------------------------------------------------------

  # Blocks are separated by a newline, which a page doesn't show.
  defp blocks_html(blocks, ctx) do
    Enum.map_intersperse(blocks, "\n", &block_html(&1, ctx))
  end

  defp block_html({:p, nodes}, ctx), do: ["<p>", inline_html(nodes, ctx), "</p>"]

  defp block_html({:code, lines, language}, _ctx) do
    ["<pre><code", language_class(language), ">", escape(Enum.join(lines, "\n")), "</code></pre>"]
  end

  defp block_html({:quote, blocks}, ctx) do
    ["<blockquote>\n", blocks_html(blocks, ctx), "\n</blockquote>"]
  end

  defp block_html({:list, kind, start, items}, ctx) do
    {open, close} =
      if kind == :bullet,
        do: {"<ul>", "</ul>"},
        else: {["<ol", list_start(start), ">"], "</ol>"}

    [
      open,
      "\n",
      Enum.map_intersperse(items, "\n", fn blocks ->
        ["<li>", blocks_html(blocks, ctx), "</li>"]
      end),
      "\n",
      close
    ]
  end

  defp list_start(1), do: []
  defp list_start(n), do: [" start=\"", Integer.to_string(n), "\""]

  defp language_class(nil), do: []
  defp language_class(word), do: [" class=\"language-", word, "\""]

  defp inline_html(nodes, ctx), do: inline_html(nodes, ctx, false)

  defp inline_html(nodes, ctx, in_link) do
    Enum.map(nodes, fn
      {:text, text} ->
        text_html(text, ctx, in_link)

      {:code, code} ->
        ["<code>", escape(code), "</code>"]

      :br ->
        "<br>"

      {:link, url, label} ->
        label_html = inline_html(label, ctx, true)

        if in_link,
          do: ["[", label_html, "](", escape(url), ")"],
          else: link(url, label_html)

      {:em, children} ->
        ["<em>", inline_html(children, ctx, in_link), "</em>"]

      {:strong, children} ->
        ["<strong>", inline_html(children, ctx, in_link), "</strong>"]
    end)
  end

  # Links open in a new tab, without letting the new page see this one.
  defp link(url, label) do
    [
      "<a href=\"",
      escape(url),
      "\" target=\"_blank\" rel=\"noopener noreferrer\">",
      label,
      "</a>"
    ]
  end

  defp text_html(text, ctx, in_link) do
    text
    |> mention_parts(ctx.mentions)
    |> Enum.map(fn
      {:mention, name} -> ["<b class=\"at\">", escape(name), "</b>"]
      {:text, piece} -> if in_link, do: escape(piece), else: issues_html(piece, ctx.issues)
    end)
  end

  # An `@name` of a member who was told stands out. It's escaped like all text.
  defp mention_parts(text, nil), do: [{:text, text}]

  defp mention_parts(text, pattern) do
    pattern
    |> Regex.split(text, include_captures: true)
    |> Enum.with_index()
    |> Enum.map(fn
      {name, at} when rem(at, 2) == 1 -> {:mention, name}
      {piece, _} -> {:text, piece}
    end)
  end

  # Issue numbers link to the board. The space is trusted; the text is escaped.
  defp issues_html(text, nil), do: escape(text)

  defp issues_html(text, %{space: space, pattern: pattern}) do
    pattern
    |> Regex.split(text, include_captures: true)
    |> Enum.with_index()
    |> Enum.map(fn
      {full, at} when rem(at, 2) == 1 ->
        number = Regex.run(~r/\d+\z/u, full) |> hd()

        [
          "<a class=\"link\" href=\"/spaces/",
          escape(space),
          "/board/",
          number,
          "\">",
          escape(full),
          "</a>"
        ]

      {piece, _} ->
        escape(piece)
    end)
  end

  @escapes [{"&", "&amp;"}, {"<", "&lt;"}, {">", "&gt;"}, {"\"", "&quot;"}, {"'", "&#39;"}]

  defp escape(text) do
    Enum.reduce(@escapes, text, fn {from, to}, text -> String.replace(text, from, to) end)
  end
end
