defmodule Agentboard.Notifications.Send do
  @moduledoc """
  Sends one notification to one browser, and tries again when its push service can't be
  reached. It reads the inbox once more just before that, so nobody is told about something
  that was answered in the meantime.
  """
  use Oban.Worker, queue: :push, max_attempts: 8
  import Ecto.Query
  alias Agentboard.Events.Log
  alias Agentboard.Notifications.{Browser, Choices, Keys, Look}
  alias Agentboard.Repo

  @impl true
  def perform(%{args: %{"browser" => id, "keys" => keys}}) do
    with %Browser{} = browser <- Repo.one(from b in Browser.live(), where: b.id == ^id),
         all = Look.items(browser.member_id),
         [_ | _] = items <- Enum.filter(all, &(&1.key in keys)) do
      %{
        browser: browser,
        choices: Repo.get!(Choices, browser.member_id),
        keys: Keys.get(),
        items: items,
        still: Enum.map(all, & &1.tag)
      }
      |> deliver()
      |> sent(browser)
    else
      _ -> :ok
    end
  end

  defp deliver(push), do: Application.fetch_env!(:agentboard, :notifier).deliver(push)

  defp sent(:ok, _), do: :ok
  defp sent({:later, seconds}, _), do: {:snooze, seconds}
  defp sent({:error, reason}, _), do: {:error, reason}
  defp sent({:refused, reason}, _), do: {:cancel, reason}

  # The browser is gone, or the person took the permission away there.
  defp sent(:gone, browser) do
    {:ok, _} =
      Log.write(nil, fn ->
        case Repo.delete_all(from b in Browser, where: b.id == ^browser.id) do
          {1, _} -> {:ok, nil, {nil, "notifications.off", %{}}}
          {0, _} -> {:unchanged, nil}
        end
      end)

    :ok
  end
end
