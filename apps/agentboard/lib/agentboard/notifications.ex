defmodule Agentboard.Notifications do
  @moduledoc """
  Hearing about what needs you when agentboard is closed. A person turns it on in each browser,
  and chooses once what is worth a notification, see `Agentboard.Notifications.Choices`.

  What is sent comes from the inbox, see `Agentboard.Notifications.Look`. A notification can get
  lost, so the inbox stays the place that has everything. Agents don't get any.
  """
  import Ecto.Changeset, only: [change: 1]
  import Ecto.Query
  alias Agentboard.Events.Log
  alias Agentboard.Notifications.{Browser, Choices, Keys, Look}
  alias Agentboard.{Policy, Repo}

  @doc """
  What someone chose, and where it's on: `choices`, `browsers` with the addresses of all that
  are on, and `key`, which a browser needs to turn it on.
  """
  def get(scope) do
    with {:ok, actor} <- Policy.organisation(scope, :be_notified) do
      {public, _} = Keys.get()

      {:ok,
       %{
         choices: choices(actor),
         browsers:
           Repo.all(from b in Browser.live(), where: b.member_id == ^actor.id, select: b.endpoint),
         key: Base.url_encode64(public, padding: false)
       }}
    end
  end

  defp choices(actor), do: Repo.get(Choices, actor.id) || %Choices{member_id: actor.id}

  @doc """
  Turns notifications on in the browser that asks. `attrs` has what that says about itself:
  `endpoint`, `p256dh`, `auth` and its time `zone`. It stays on until they log out there.

  What is in the inbox already is not sent.
  """
  def turn_on(scope, attrs) do
    with {:ok, _} <- Policy.organisation(scope, :be_notified),
         true <- scope.session_id != nil || {:error, :forbidden},
         {:ok, browser} <- Browser.new(attrs) do
      Log.write(nil, fn ->
        with {:ok, actor} <- Policy.organisation(scope, :be_notified) do
          first? = not Repo.exists?(from b in Browser.live(), where: b.member_id == ^actor.id)
          saved = choices(actor)

          Repo.insert_or_update!(
            if first?, do: in_zone(saved, attrs["zone"]), else: change(saved)
          )

          # A browser has one address, whoever is logged in there.
          Repo.insert!(%{browser | member_id: actor.id, session_id: scope.session_id},
            on_conflict: {:replace, [:member_id, :session_id, :public, :secret]},
            conflict_target: :endpoint
          )

          if first?, do: Look.catch_up(actor.id)
          {:ok, :on, {actor.id, "notifications.on", %{}}}
        end
      end)
    end
  end

  # The hours count in the time of wherever they turned it on first. They can change that.
  defp in_zone(choices, zone) do
    case Choices.changeset(choices, %{"zone" => zone}) do
      %{valid?: true} = changeset -> changeset
      _ -> change(choices)
    end
  end

  @doc "Turns them off in one browser of whoever asks."
  def turn_off(scope, endpoint) when is_binary(endpoint) do
    with {:ok, _} <- Policy.organisation(scope, :be_notified) do
      Log.write(nil, fn ->
        with {:ok, actor} <- Policy.organisation(scope, :be_notified) do
          mine = from b in Browser, where: b.member_id == ^actor.id and b.endpoint == ^endpoint

          case Repo.delete_all(mine) do
            {1, _} -> {:ok, :off, {actor.id, "notifications.off", %{}}}
            {0, _} -> {:unchanged, :off}
          end
        end
      end)
    end
  end

  @doc "Changes some of the choices. Returns all of them."
  def change(scope, attrs) do
    with {:ok, _} <- Policy.organisation(scope, :be_notified) do
      Log.write(nil, fn ->
        with {:ok, actor} <- Policy.organisation(scope, :be_notified),
             {:ok, new} <- save(actor, attrs) do
          # What waited for the end of the quiet hours may not have to any more.
          Look.at_member(actor.id)
          {:ok, new, {actor.id, "notifications.changed", %{}}}
        end
      end)
    end
  end

  defp save(actor, attrs),
    do: actor |> choices() |> Choices.changeset(attrs) |> Repo.insert_or_update()
end
