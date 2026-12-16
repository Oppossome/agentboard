defmodule AgentboardWeb.ColorsTest do
  use ExUnit.Case, async: true

  @mockup Path.expand("../../../../docs/mockup/app.css", __DIR__)
  @app Path.expand("../../assets/css/colors.css", __DIR__)

  test "light and dark colours are the mock-up's" do
    [light, dark] = root_blocks(@mockup)

    assert light["--accent"] && dark["--accent"]
    assert root_blocks(@app) == [light, dark]
  end

  # What each `:root` block sets, in the order of the file: light, then dark.
  defp root_blocks(path) do
    for [_, body] <- Regex.scan(~r/:root[^{]*\{([^}]*)\}/, File.read!(path)) do
      for [_, name, value] <- Regex.scan(~r/([\w-]+):\s*([^;]+);/, body),
          into: %{},
          do: {name, value}
    end
  end
end
