defmodule Agentboard.Runs.Run do
  @moduledoc """
  One stretch of work, started by a runner. `kind` says what it is:

    * `:work` - an agent works on an issue that it has
    * `:answer` - an agent answers a message
    * `:review` - an agent checks the work of someone else
    * `:tests` - the tests of the space run on what was handed in
    * `:merge` - what was handed in goes into the project
    * `:plan` - an agent splits an issue into parts, for a person to approve
    * `:advise` - an agent answers a question of someone else
    * `:turn` - an agent speaks in a meeting
    * `:listen` - an agent reads what people said in a chat, and may say something

  Tests and merges are no agent's work, so they have no member and no model. It is:

    * `:running`
    * `:finished` - it handed in, gave the issue back, answered or asked something
    * `:stopped` - someone took the issue away, or it moved
    * `:paused` - the money for today is spent
    * `:failed` - something went wrong, see `reason`
    * `:lost` - the runner was gone, so another run goes on from there
  """
  use Agentboard.Schema

  # What an agent also does while it works, because others wait for it or it's quickly done.
  @beside [:answer, :advise, :turn, :listen]
  import Ecto.Query
  alias Agentboard.Repo
  alias Agentboard.Runs.Runner

  @type t :: %__MODULE__{}

  schema "runs" do
    field :model, :string
    field :runner, :string

    field :kind, Ecto.Enum,
      values: [:work, :answer, :review, :tests, :merge, :plan, :advise, :turn, :listen],
      default: :work

    field :turn, :integer

    field :state, Ecto.Enum, values: [:running, :finished, :stopped, :paused, :failed, :lost]

    field :reason, :string
    field :message_number, :integer
    field :ended_at, :utc_datetime_usec
    belongs_to :member, Agentboard.Members.Member
    belongs_to :space, Agentboard.Spaces.Space
    belongs_to :issue, Agentboard.Issues.Issue
    belongs_to :claim, Agentboard.Issues.Claim
    belongs_to :chat, Agentboard.Chats.Chat
    belongs_to :question, Agentboard.Issues.Question
    belongs_to :meeting, Agentboard.Meetings.Meeting
    timestamps(updated_at: false)
  end

  @doc "The runs that go on. Not those of a runner that's gone, even if nobody ended them yet."
  def going_on do
    there = from r in Runner, where: r.seen_at > ^Runner.limit(), select: r.name
    from r in __MODULE__, where: r.state == :running and r.runner in subquery(there)
  end

  @doc "The runs that count as work, for the limit of a role."
  def at_work, do: from(r in __MODULE__, where: r.state == :running and r.kind not in @beside)

  @doc "What an agent can do beside the one thing it works on."
  def beside, do: @beside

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

  @doc """
  Ends the runs of agents on an issue whose words have changed. They start again with the new
  ones, in the same copy. Not the run `but` of whoever changed them.
  """
  def restart(issue, but) do
    query = from r in __MODULE__, where: r.issue_id == ^issue.id and not is_nil(r.member_id)
    query = if but, do: from(r in query, where: r.id != ^but), else: query
    finish_all(query, :stopped, nil)
  end

  @doc "Ends whoever checks, tests, merges or plans an issue, because it moved or someone else was asked."
  def stop_checks(issue) do
    finish_all(
      from(r in __MODULE__,
        where: r.issue_id == ^issue.id and r.kind in [:review, :tests, :merge, :plan]
      ),
      :stopped,
      nil
    )
  end

  @doc "Ends the run that makes a plan, because nobody waits for it any more."
  def stop_plan(plan) do
    finish_all(
      from(r in __MODULE__, where: r.issue_id == ^plan.issue_id and r.kind == :plan),
      :stopped,
      nil
    )
  end

  @doc "Ends the run that answers a question, because someone else does or nobody has to."
  def stop_advice(question),
    do: finish_all(from(r in __MODULE__, where: r.question_id == ^question.id), :stopped, nil)

  @doc "Ends the run of whoever has the turn in a meeting, because that is over."
  def stop_turn(meeting),
    do: finish_all(from(r in __MODULE__, where: r.meeting_id == ^meeting.id), :stopped, nil)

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
