defmodule Agentboard.FakeSender do
  @moduledoc "Stands in for the push services. Tells the test what would be sent."
  use Boundary, top_level?: true, check: [in: false, out: false]
  @behaviour Agentboard.Notifications.Sender

  @impl true
  def deliver(push) do
    send(self(), {:push, push.browser.endpoint, Enum.map(push.items, & &1.kind), push})
    Process.get(:push_answer, :ok)
  end
end
