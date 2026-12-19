defmodule Agentboard.Notifications.Choices do
  @moduledoc """
  What a person wants to hear about, and when. The same in all their browsers:

    * `hold` - someone can't go on without them
    * `meet` - a meeting they're invited to starts
    * `mention` - someone mentions them
    * `rest` - anything else in their inbox
    * `quiet_from` and `quiet_to` - what arrives between them waits. The time is the one in
      `zone`, and they can have midnight between them
    * `through` - what holds someone up comes also then
    * `show` - whether a notification says what it's about
  """
  use Ecto.Schema
  import Ecto.Changeset
  alias Agentboard.Repo

  @type t :: %__MODULE__{}
  @on_off [:hold, :meet, :mention, :rest, :through, :show]

  @primary_key {:member_id, :binary_id, autogenerate: false}
  schema "notification_choices" do
    field :hold, :boolean, default: true
    field :meet, :boolean, default: true
    field :mention, :boolean, default: false
    field :rest, :boolean, default: false
    field :through, :boolean, default: true
    field :show, :boolean, default: false
    field :quiet_from, :time
    field :quiet_to, :time
    field :zone, :string, default: "UTC"
  end

  def changeset(choices, attrs) do
    choices
    |> cast(attrs, [:quiet_from, :quiet_to, :zone | @on_off])
    |> validate_required([:zone | @on_off])
    |> validate_change(:zone, fn :zone, zone ->
      if zone?(zone), do: [], else: [zone: "isn't known"]
    end)
    |> then(fn changeset ->
      case {get_field(changeset, :quiet_from), get_field(changeset, :quiet_to)} do
        {nil, nil} -> changeset
        {from, to} when from == nil or to == nil or from == to -> no_hours(changeset)
        _ -> changeset
      end
    end)
  end

  defp no_hours(changeset),
    do: add_error(changeset, :quiet_to, "needs a beginning and another end")

  # Postgres knows all time zones, and when their clocks change. So we don't have to.
  defp zone?(zone) do
    String.valid?(zone) and not String.contains?(zone, <<0>>) and
      Repo.query!("SELECT 1 FROM pg_timezone_names WHERE name = $1", [zone]).num_rows == 1
  end

  @doc "When the quiet hours end, if it's quiet at this moment. Otherwise `nil`."
  def quiet_until(choices, now \\ DateTime.utc_now())
  def quiet_until(%{quiet_from: nil}, _now), do: nil

  def quiet_until(%{quiet_from: from, quiet_to: to, zone: zone}, now) do
    %{rows: [[until]]} =
      Repo.query!(
        """
        SELECT CASE
          WHEN $2::time < $3::time AND here::time >= $2 AND here::time < $3
            THEN (here::date + $3::time) AT TIME ZONE $4
          WHEN $2::time > $3::time AND here::time < $3
            THEN (here::date + $3::time) AT TIME ZONE $4
          WHEN $2::time > $3::time AND here::time >= $2
            THEN (here::date + 1 + $3::time) AT TIME ZONE $4
        END
        FROM (SELECT $1::timestamptz AT TIME ZONE $4::text AS here) AS clock
        """,
        [now, from, to, zone]
      )

    until
  end
end
