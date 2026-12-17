defmodule Agentboard.Runs.Run do
  @moduledoc """
  One stretch of work by an agent: on an issue that it has, or to answer a message. It is:

    * `:running`
    * `:finished` - it handed in, gave the issue back or answered
    * `:stopped` - someone took the issue away
    * `:paused` - the money for today is spent
    * `:failed` - something went wrong, see `reason`
    * `:lost` - the runner was gone, so another run goes on from there
  """
  use Agentboard.Schema
  import Ecto.Query
  alias Agentboard.Repo
  alias Agentboard.Runs.Runner

  @type t :: %__MODULE__{}

  schema "runs" do
    field :model, :string
    field :runner, :string

    field :state, Ecto.Enum, values: [:running, :finished, :stopped, :paused, :failed, :lost]

    field :reason, :string
    field :message_number, :integer
    field :ended_at, :utc_datetime_usec
    belongs_to :member, Agentboard.Members.Member
    belongs_to :space, Agentboard.Spaces.Space
    belongs_to :issue, Agentboard.Issues.Issue
    belongs_to :claim, Agentboard.Issues.Claim
    belongs_to :chat, Agentboard.Chats.Chat
    timestamps(updated_at: false)
  end

  @doc "The runs that go on. Not those of a runner that's gone, even if nobody ended them yet."
  def going_on do
    there = from r in Runner, where: r.seen_at > ^Runner.limit(), select: r.name
    from r in __MODULE__, where: r.state == :running and r.runner in subquery(there)
  end

  def running?(id, member_id) do
    Repo.exists?(
      from r in __MODULE__,
        where: r.id == ^id and r.member_id == ^member_id and r.state == :running
    )
  end

  @doc "Ends a run, if it hasn't ended yet. Says whether it did."
  def finish(id, state, reason \\ nil)
  def finish(nil, _state, _reason), do: false

  def finish(id, state, reason),
    do: finish_all(from(r in __MODULE__, where: r.id == ^id), state, reason) == 1

  @doc "Ends the run on an issue that its agent doesn't have any more."
  def stop(issue),
    do: finish_all(from(r in __MODULE__, where: r.issue_id == ^issue.id), :stopped, nil)

  @doc "Ends whatever an agent is doing, because its account is closed."
  def stop_all(member),
    do: finish_all(from(r in __MODULE__, where: r.member_id == ^member.id), :stopped, nil)

  defp finish_all(query, state, reason) do
    {count, _} =
      Repo.update_all(from(r in query, where: r.state == :running),
        set: [state: state, reason: reason, ended_at: DateTime.utc_now()]
      )

    count
  end
end
