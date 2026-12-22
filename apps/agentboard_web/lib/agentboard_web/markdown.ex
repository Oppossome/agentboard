defmodule AgentboardWeb.Markdown do
  @moduledoc """
  The text of a chat message as HTML, from markdown, with `MDEx`.

  Headings, images, raw HTML and links that aren't http or https show as they were typed.
  Nothing of a message is ever put on a page as it is: all of that becomes text, which is
  escaped, and the only tags are those of markdown and the ones made here. So anyone's text is
  harmless on everyone's screen.

  A line break in the text is kept as one, because the message box needs Shift for it.
  """
  alias MDEx.{Heading, HtmlBlock, HtmlInline, Image, Link, LineBreak, Paragraph, Text}

  @http ~r/\Ahttps?:\/\//i

  @doc """
  The HTML for the text of a message, as a string.

  `:mentions` are the names of the members who were told. An `@name` of one of
  them stands out, except in code.

  `:issues` is `[space: id, prefix: prefix]`. Then `#123` and `PREFIX-123` link
  to the board of that space, except in code and in links.
  """
  @spec to_html(String.t(), keyword()) :: String.t()
  def to_html(text, opts \\ []) when is_binary(text) do
    text = String.replace(text, "\r\n", "\n")
    mentions = for(name <- List.wrap(opts[:mentions]), is_binary(name), do: name)

    ctx = %{
      lines: text |> String.split("\n") |> List.to_tuple(),
      mentions:
        if(mentions != [],
          do: ~r/(?<![\w@.\/-])@(?:#{Enum.map_join(mentions, "|", &Regex.escape/1)})(?!\w|-\w)/iu
        ),
      issues: issue_options(opts[:issues])
    }

    {:ok, document} = MDEx.parse_document(text)

    %{document | nodes: children(document.nodes, ctx)}
    |> MDEx.to_html!(render: [unsafe: true, hardbreaks: true])
    |> String.trim_trailing()
  end

  defp issue_options(nil), do: nil

  defp issue_options(opts) do
    prefix = Keyword.get(opts, :prefix)
    numbered = "(?<![\\w&\\/])#\\d+"

    prefixed =
      if is_binary(prefix) and prefix != "",
        do: "(?<![\\w\\/-])#{Regex.escape(prefix)}-\\d+\\b"

    source = Enum.reject([numbered, prefixed], &is_nil/1) |> Enum.join("|")
    %{space: Keyword.fetch!(opts, :space), pattern: Regex.compile!("(?:#{source})", "u")}
  end

  # Each node becomes a list of them. The tags made here are the only raw HTML.
  defp children(nodes, ctx), do: nodes |> join_text() |> Enum.flat_map(&node(&1, ctx))

  defp node(%Heading{setext: false, level: level, nodes: nodes}, ctx),
    do: [
      %Paragraph{
        nodes: [%Text{literal: String.duplicate("#", level) <> " "} | children(nodes, ctx)]
      }
    ]

  defp node(%Heading{nodes: nodes, sourcepos: %{end: {line, _}}}, ctx) do
    underline = %Text{literal: String.trim(elem(ctx.lines, line - 1))}
    [%Paragraph{nodes: children(nodes, ctx) ++ [%LineBreak{}, underline]}]
  end

  defp node(%HtmlBlock{literal: literal}, _ctx),
    do: [%Paragraph{nodes: literal |> String.trim_trailing() |> text_lines()}]

  defp node(%HtmlInline{literal: literal}, _ctx), do: [%Text{literal: literal}]
  defp node(%Image{} = image, ctx), do: typed(image, ctx)

  defp node(%Link{url: url} = link, ctx) do
    if Regex.match?(@http, url) do
      open = ~s(<a href="#{escape(url)}" target="_blank" rel="noopener noreferrer">)
      wrap(children(link.nodes, %{ctx | issues: nil}), open, "</a>")
    else
      typed(link, ctx)
    end
  end

  defp node(%Text{} = text, ctx) do
    [text]
    |> mark(ctx.mentions, fn _ -> {~s(<b class="at">), "</b>"} end)
    |> mark(ctx.issues && ctx.issues.pattern, fn found ->
      [number] = Regex.run(~r/\d+\z/, found)
      {~s(<a class="link" href="/spaces/#{escape(ctx.issues.space)}/board/#{number}">), "</a>"}
    end)
  end

  defp node(%{nodes: nodes} = node, ctx), do: [%{node | nodes: children(nodes, ctx)}]
  defp node(node, _ctx), do: [node]

  # Neighbouring text is one, so that a name or a number isn't split.
  defp join_text([%Text{literal: a} = text, %Text{literal: b} | rest]),
    do: join_text([%{text | literal: a <> b} | rest])

  defp join_text([node | rest]), do: [node | join_text(rest)]
  defp join_text([]), do: []

  # What the pattern finds in text is put between the tags that `tags` gives for it.
  defp mark(nodes, nil, _tags), do: nodes

  defp mark(nodes, pattern, tags) do
    Enum.flat_map(nodes, fn
      %Text{literal: text} ->
        pattern
        |> Regex.split(text, include_captures: true)
        |> Enum.chunk_every(2)
        |> Enum.flat_map(fn
          [before, found] ->
            {open, close} = tags.(found)
            [%Text{literal: before} | wrap([%Text{literal: found}], open, close)]

          [rest] ->
            [%Text{literal: rest}]
        end)

      other ->
        [other]
    end)
  end

  defp wrap(nodes, open, close),
    do: [%HtmlInline{literal: open} | nodes] ++ [%HtmlInline{literal: close}]

  # What was typed for a node, as text.
  defp typed(%{sourcepos: %{start: {l1, c1}, end: {l2, c2}}}, ctx) do
    [first | rest] =
      for(l <- l1..l2, do: elem(ctx.lines, l - 1))
      |> List.update_at(-1, &binary_part(&1, 0, min(c2, byte_size(&1))))

    from = min(c1 - 1, byte_size(first))
    text_lines(Enum.join([binary_part(first, from, byte_size(first) - from) | rest], "\n"))
  end

  defp text_lines(text),
    do:
      text
      |> String.split("\n")
      |> Enum.map(&%Text{literal: &1})
      |> Enum.intersperse(%LineBreak{})

  defp escape(text), do: text |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()
end
