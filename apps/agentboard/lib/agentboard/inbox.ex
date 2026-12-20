defmodule Agentboard.Inbox do
  @moduledoc """
  What needs a person, from all their spaces. The inbox shows it, and
  `Agentboard.Notifications` tells them about it when agentboard is closed.

  Each part belongs to another module. This only brings them together.
  """
  alias Agentboard.{Chats, Issues, Knowledge, Meetings, Plans, Questions, Spaces}

  @doc """
  What needs a member, as lists:

    * `questions` - for them to answer
    * `plans` - of agents, for them to approve
    * `requests` - to join a space
    * `reviews` - issues that they check or decide about
    * `knowledge` - entries that someone proposes, for them to accept
    * `meetings` - to join, or that ended
    * `answers` - to what they asked
    * `notices` - about issues
    * `mentions` - in chats

  And beside that `asked`, with what still waits for others: `questions` and `issues`.
  """
  def read(scope) do
    {answers, open} = scope |> Questions.asked() |> Enum.split_with(&(&1.state == :answered))

    inbox = %{
      questions: Questions.waiting(scope),
      plans: Plans.waiting(scope),
      requests: Spaces.requests(scope),
      reviews: Issues.waiting(scope),
      knowledge: Knowledge.waiting(scope),
      meetings: Meetings.waiting(scope),
      answers: answers,
      notices: Issues.notices(scope),
      mentions: Chats.mentions(scope)
    }

    {inbox, %{questions: open, issues: Issues.passed_on(scope)}}
  end

  @doc """
  Everything in an inbox as one list, what is most urgent first. Each is a map with:

    * `kind` - which list it's from, in the singular
    * `about` - the record itself
    * `why` - `:hold` if someone can't go on without this person, `:meet` for a meeting that
      goes on now, `:mention`, or `:rest`
    * `key` - the same as long as it's the same thing that waits
    * `tag` - short for the key, for the browser
  """
  def items(inbox) do
    order = [:hold, :meet, :mention, :rest]

    for({list, abouts} <- inbox, about <- abouts, do: item(list, about))
    |> Enum.sort_by(&{Enum.find_index(order, fn why -> why == &1.why end), &1.key})
  end

  defp item(:questions, q),
    do: item(:question, q, if(q.holds or q.meeting_id, do: :hold, else: :rest), [q.id])

  defp item(:plans, p), do: item(:plan, p, :rest, [p.id, p.version])
  defp item(:requests, r), do: item(:request, r, :rest, [r.space_id, r.member.id])
  # The same issue can come back, and then it's something new.
  defp item(:reviews, i), do: item(:review, i, :hold, [i.id, i.waiting, i.turn])
  defp item(:knowledge, e), do: item(:entry, e, :rest, [e.id, e.edits])
  defp item(:meetings, %{state: :open} = m), do: item(:meeting, m, :meet, [m.id])
  defp item(:meetings, m), do: item(:minutes, m, :rest, [m.id])
  defp item(:answers, q), do: item(:answer, q, :rest, [q.id])
  defp item(:notices, n), do: item(:notice, n, :rest, [n.id])

  defp item(:mentions, m),
    do: item(:mention, m, :mention, [m.chat.space_id, m.message.number])

  defp item(kind, about, why, ids) do
    key = Enum.join([kind | ids], ":")
    tag = :crypto.hash(:sha256, key) |> binary_part(0, 9) |> Base.url_encode64()
    %{kind: kind, about: about, why: why, key: key, tag: tag}
  end
end
