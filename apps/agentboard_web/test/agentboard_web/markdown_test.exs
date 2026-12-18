defmodule AgentboardWeb.MarkdownTest do
  use ExUnit.Case, async: true

  alias AgentboardWeb.Markdown

  defp render(text, mentions \\ []), do: Markdown.to_html(text, mentions: mentions)

  test "shows bold, italic, inline code, code blocks, lists and quotes" do
    assert render("**bold** and *italic* and _also_") ==
             "<p><strong>bold</strong> and <em>italic</em> and <em>also</em></p>"

    assert render("`a < b`") == "<p><code>a &lt; b</code></p>"

    assert render("```elixir\nx = 1\n```") ==
             ~s(<pre><code class="language-elixir">x = 1</code></pre>)

    assert render("- one\n- two") ==
             "<ul>\n<li><p>one</p></li>\n<li><p>two</p></li>\n</ul>"

    assert render("3. three\n4. four") ==
             ~s(<ol start="3">\n<li><p>three</p></li>\n<li><p>four</p></li>\n</ol>)

    assert render("> quoted\n> lines") ==
             "<blockquote>\n<p>quoted<br>lines</p>\n</blockquote>"
  end

  test "bold and italic work around inline code and links" do
    assert render("**`mix test`**") == "<p><strong><code>mix test</code></strong></p>"
    assert render("*`mix test`*") == "<p><em><code>mix test</code></em></p>"
    assert render("__`mix test`__") == "<p><strong><code>mix test</code></strong></p>"
    assert render("_`mix test`_") == "<p><em><code>mix test</code></em></p>"

    assert render("**[docs](https://example.com)**") ==
             "<p><strong><a href=\"https://example.com\" target=\"_blank\" " <>
               "rel=\"noopener noreferrer\">docs</a></strong></p>"

    assert render("*[docs](https://example.com)*") ==
             "<p><em><a href=\"https://example.com\" target=\"_blank\" " <>
               "rel=\"noopener noreferrer\">docs</a></em></p>"

    assert render("Run **`mix format`** first") ==
             "<p>Run <strong><code>mix format</code></strong> first</p>"
  end

  test "links work only for http and https, and open without an opener" do
    assert render("[site](https://example.com/a?b=1&c=2)") ==
             "<p><a href=\"https://example.com/a?b=1&amp;c=2\" target=\"_blank\" " <>
               "rel=\"noopener noreferrer\">site</a></p>"

    assert render("see <http://example.com>") ==
             "<p>see <a href=\"http://example.com\" target=\"_blank\" " <>
               "rel=\"noopener noreferrer\">http://example.com</a></p>"

    assert render("[bad](javascript:alert(1))") ==
             "<p>[bad](javascript:alert(1))</p>"

    assert render("[bad](ftp://example.com/file)") ==
             "<p>[bad](ftp://example.com/file)</p>"

    assert render("[bad](mailto:someone@example.com)") ==
             "<p>[bad](mailto:someone@example.com)</p>"

    assert render("<javascript:alert(1)>") ==
             "<p>&lt;javascript:alert(1)&gt;</p>"
  end

  test "raw HTML and script tags show up as harmless text" do
    assert render("<b>raw</b>") == "<p>&lt;b&gt;raw&lt;/b&gt;</p>"

    assert render("<script>alert('x')</script>") ==
             "<p>&lt;script&gt;alert(&#39;x&#39;)&lt;/script&gt;</p>"

    refute render("<script>alert('x')</script>") =~ "<script"

    assert render("```\n<script>alert(1)</script>\n```") ==
             "<pre><code>&lt;script&gt;alert(1)&lt;/script&gt;</code></pre>"
  end

  test "image syntax shows up as text, not an image" do
    assert render("![alt](https://example.com/pic.png)") ==
             "<p>![alt](https://example.com/pic.png)</p>"

    assert render("![alt](https://example.com/pic.png \"title\")") ==
             ~s|<p>![alt](https://example.com/pic.png &quot;title&quot;)</p>|

    refute render("![alt](https://example.com/pic.png)") =~ "<img"
  end

  test "headings are not made into headings" do
    assert render("# not a heading") == "<p># not a heading</p>"
    refute render("# not a heading") =~ "<h1"
  end

  test "names of members who were told stand out, also inside markdown" do
    assert render("Hi @Dana and @mei", ["dana", "mei"]) ==
             "<p>Hi <b class=\"at\">@Dana</b> and <b class=\"at\">@mei</b></p>"

    assert render("**@dana** and *@mei*", ["dana", "mei"]) ==
             "<p><strong><b class=\"at\">@dana</b></strong> and " <>
               "<em><b class=\"at\">@mei</b></em></p>"

    assert render("- @dana\n\n> @mei", ["dana", "mei"]) ==
             "<ul>\n<li><p><b class=\"at\">@dana</b></p></li>\n</ul>\n" <>
               "<blockquote>\n<p><b class=\"at\">@mei</b></p>\n</blockquote>"

    assert render("[@dana](https://example.com)", ["dana"]) ==
             "<p><a href=\"https://example.com\" target=\"_blank\" " <>
               "rel=\"noopener noreferrer\"><b class=\"at\">@dana</b></a></p>"
  end

  test "names of members who were told do not stand out in code" do
    assert render("`@dana`", ["dana"]) == "<p><code>@dana</code></p>"
    assert render("```\n@dana\n```", ["dana"]) == "<pre><code>@dana</code></pre>"
  end

  test "issue numbers link to the board, except in code and links" do
    opts = [issues: [space: "space-1", prefix: "AB"]]

    assert Markdown.to_html("#1 and AB-2", opts) ==
             "<p><a class=\"link\" href=\"/spaces/space-1/board/1\">#1</a> and " <>
               "<a class=\"link\" href=\"/spaces/space-1/board/2\">AB-2</a></p>"

    assert Markdown.to_html("`#1` and `AB-2`", opts) ==
             "<p><code>#1</code> and <code>AB-2</code></p>"

    assert Markdown.to_html("[#1](https://example.com/#1)", opts) ==
             "<p><a href=\"https://example.com/#1\" target=\"_blank\" " <>
               "rel=\"noopener noreferrer\">#1</a></p>"
  end
end
