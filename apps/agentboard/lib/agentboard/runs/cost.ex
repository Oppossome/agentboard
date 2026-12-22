defmodule Agentboard.Runs.Cost do
  @moduledoc """
  One request to a model, in millionths of a dollar. `highest` is what it could cost. It
  counts as spent until the real cost is known, also when no answer ever came.
  """
  use Agentboard.Schema
  import Ecto.Query
  alias Agentboard.Members.Member
  alias Agentboard.Repo
  alias Agentboard.Spaces.Settings

  schema "run_costs" do
    field :highest, :integer
    field :cost, :integer
    field :at, :utc_datetime_usec
    field :member_id, :binary_id
    field :space_id, :binary_id
    belongs_to :run, Agentboard.Runs.Run
  end

  @doc "What was spent today, which starts at midnight UTC. `by` names a member or a space."
  def today(by) do
    total(from c in __MODULE__, where: ^by, where: c.at >= ^midnight())
  end

  @doc "What the agents of a role spent today together. They share one budget."
  def of_role(%{name: name}) do
    ids = from m in Member, where: m.kind == :agent and m.job == ^name, select: m.id
    total(from c in __MODULE__, where: c.member_id in subquery(ids) and c.at >= ^midnight())
  end

  @doc "Whether a space has money left for today."
  def afford?(space) do
    {settings, _} = Settings.newest(space)
    today(space_id: space.id) < settings.money * 1_000_000
  end

  @doc "When today started, in UTC."
  def midnight, do: DateTime.new!(Date.utc_today(), ~T[00:00:00.000000])

  @doc "All that these requests cost."
  def total(query),
    do:
      Repo.one(
        from c in query, select: type(coalesce(sum(coalesce(c.cost, c.highest)), 0), :integer)
      )
end
