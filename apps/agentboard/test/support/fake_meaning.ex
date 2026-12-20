defmodule Agentboard.FakeMeaning do
  @moduledoc """
  Plays the model for searching by meaning. Texts are close if they share words, or words of
  one line here. Tests can turn it off with `Process.put/2` in the process that asks, or for
  all with the configuration.
  """
  use Boundary, top_level?: true, check: [in: false, out: false]
  @behaviour Agentboard.Meaning.Model

  @alike [
    ~w(fail fails failed broken breaks crash),
    ~w(together parallel simultaneously once),
    ~w(limit limited refuses throttled),
    ~w(github repository repositories)
  ]

  @impl true
  def ready?, do: not Application.get_env(:agentboard, :fake_meaning_off, false)

  @impl true
  def name, do: "fake"

  @impl true
  def vectors(texts), do: {:ok, Enum.map(texts, &vector/1)}

  defp vector(text) do
    counts =
      Regex.scan(~r/\p{L}{4,}/u, String.downcase(text))
      |> Enum.map(fn [word] -> Enum.find_value(@alike, word, &(word in &1 && hd(&1))) end)
      |> Enum.uniq()
      |> Enum.frequencies_by(&:erlang.phash2(&1, 383))

    # A vector of zeros has no direction.
    all = for i <- 0..383, do: if(i == 383, do: 0.01, else: counts[i] || 0)
    size = :math.sqrt(Enum.sum(Enum.map(all, &(&1 * &1))))
    Enum.map(all, &(&1 / size))
  end
end
