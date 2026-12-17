defmodule Agentboard.RelayTest do
  use ExUnit.Case, async: true
  alias Agentboard.Relay

  # As the other program sends it.
  defp comes(from, topic, message) do
    sent = :erlang.term_to_binary({from, topic, message})
    # An atom that this program has never met.
    sent = String.replace(sent, "known_word_1", Enum.join(["known", "word", "2"], "_"))
    note = {:notification, self(), make_ref(), "agentboard", Base.encode64(sent)}
    assert {:noreply, nil} = Relay.handle_info(note, nil)
  end

  test "what another program says reaches whoever listens here, also with new words" do
    Phoenix.PubSub.subscribe(Agentboard.PubSub, "relay-test")
    comes("another", "relay-test", {:known_word_1, 7})
    assert_receive {:agentboard, {word, 7}}
    assert Atom.to_string(word) == "known_word_" <> "2"
  end

  test "what this program said itself isn't said twice" do
    Phoenix.PubSub.subscribe(Agentboard.PubSub, "relay-test")
    comes(:persistent_term.get(Relay), "relay-test", {:known_word_1, 7})
    refute_receive {:agentboard, _}, 50
  end
end
