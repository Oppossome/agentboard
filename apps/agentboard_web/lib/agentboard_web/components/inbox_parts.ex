defmodule AgentboardWeb.InboxParts do
  @moduledoc """
  What is in someone's inbox, in words and in the menu. A notification says the same as the
  inbox does, see `AgentboardWeb.Push`.
  """
  use AgentboardWeb, :html
  import AgentboardWeb.KnowledgeParts, only: [entry_path: 1]
  import AgentboardWeb.MeetingParts, only: [called: 1, meeting_path: 1]
  import AgentboardWeb.QuestionParts, only: [answer: 1, asked_about: 1, asks: 1, question_path: 1]

  # Each part of the menu, with what it shows.
  @parts ~w(all decisions meetings reviews mentions)
  def parts, do: @parts

  attr :inbox, :map, required: true
  attr :asked, :map, required: true
  attr :part, :string, required: true, doc: "what is open, or `notifications`"

  def inbox_menu(assigns) do
    assigns =
      assign(assigns,
        parts: for(part <- @parts, do: {part, assigns.inbox |> only(part) |> size()}),
        waiting: size(assigns.asked)
      )

    ~H"""
    <div class="mtop">
      <b>{gettext("Inbox")}</b>
      <span class="d">{gettext("From all your spaces")}</span>
    </div>
    <h4>{gettext("Needs you")}</h4>
    <.nav
      :for={{part, n} <- @parts}
      id={"menu-inbox-#{part}"}
      {to(if(part == "all", do: ~p"/", else: ~p"/?show=#{part}"), @part)}
      current={part == @part}
      num={n}
    >
      {part_name(part)}
    </.nav>
    <h4>{gettext("Waiting for others")}</h4>
    <.nav
      id="menu-inbox-asked"
      {to(~p"/?show=asked", @part)}
      current={@part == "asked"}
      num={@waiting}
    >
      {gettext("Asked by you")}
    </.nav>
    <h4>{gettext("Settings")}</h4>
    <.nav id="menu-notifications" navigate={~p"/notifications"} current={@part == "notifications"}>
      {gettext("Notifications")}
    </.nav>
    """
  end

  # Within the inbox the address changes without a new page.
  defp to(path, "notifications"), do: [navigate: path]
  defp to(path, _), do: [patch: path]

  @doc "How much there is in all lists together."
  def size(lists), do: lists |> Map.values() |> Enum.map(&length/1) |> Enum.sum()

  @doc "Where something from the inbox is shown, see `Agentboard.Inbox.items/1`."
  def item_path(%{kind: kind, about: about}) do
    case kind do
      kind when kind in [:question, :answer] -> question_path(about)
      :plan -> plan_path(about)
      :review -> ~p"/spaces/#{about.space_id}/board/#{about.number}"
      kind when kind in [:meeting, :minutes] -> meeting_path(about)
      :entry -> entry_path(about)
      :notice -> ~p"/spaces/#{about.issue.space_id}/board/#{about.issue.number}"
      :mention -> mention_path(about)
      :request -> ~p"/?show=reviews"
    end
  end

  @doc "The same thing in words, as `{what, more}`."
  def in_words(%{kind: kind, about: about, why: why}) do
    case kind do
      :question when why == :hold and about.meeting_id == nil ->
        {asks(about), gettext("%{name} can't go on without you", name: about.member.name)}

      :question ->
        {asks(about), asked_about(about)}

      :answer ->
        {gettext("%{answer} is the answer", answer: answer(about)), asks(about)}

      :plan ->
        {plan_title(about), proposes(about)}

      :review ->
        {"#{about.ref} #{about.title}", needs_check(about)}

      :entry ->
        {about.title, learned(about)}

      :meeting ->
        {gettext("Meeting now: %{title}", title: about.title), meeting_in(about)}

      :minutes ->
        {about.title, gettext("Minutes of a meeting in %{space}", space: about.space.name)}

      :notice ->
        {"#{about.issue.ref} #{about.issue.title}", notice(about)}

      :mention ->
        {about.message.body["text"], mentioned_in(about)}

      :request ->
        {asks_to_join(about), about.member.job}
    end
  end

  def asks_to_join(request),
    do: gettext("%{name} asks to join %{space}", name: request.member.name, space: request.space)

  def mentioned_in(mention) do
    gettext("Mention from %{name} in %{space}, %{chat}",
      name: mention.member.name,
      space: mention.space,
      chat: mention.chat.name
    )
  end

  def mention_path(%{chat: chat, message: message}),
    do: ~p"/spaces/#{chat.space_id}/chats/#{chat.id}?at=#{message.number}"

  def meeting_in(m),
    do: gettext("A meeting now in %{space}. %{called}", space: m.space.name, called: called(m))

  @doc "Why an issue waits for this person."
  def needs_check(%{reviewer_id: nil} = i),
    do: gettext("Nobody in %{space} can check %{ref}", ref: i.ref, space: i.space.name)

  def needs_check(%{waiting: :stuck} = i),
    do: gettext("%{ref} in %{space} failed too often", ref: i.ref, space: i.space.name)

  def needs_check(i),
    do: gettext("%{ref} in %{space} needs your check", ref: i.ref, space: i.space.name)

  def learned(entry) do
    gettext("%{name} proposes knowledge for %{space}",
      name: entry.by.name,
      space: entry.space.name
    )
  end

  def plan_title(%{issue: nil} = plan), do: Enum.map_join(plan.parts, ", ", & &1["title"])

  def plan_title(%{issue: issue}),
    do: gettext("Split %{ref} %{title}", ref: issue.ref, title: issue.title)

  def proposes(plan) do
    ngettext(
      "%{name} proposes 1 issue in %{space}",
      "%{name} proposes %{count} issues in %{space}",
      length(plan.parts),
      name: plan.member.name,
      space: plan.space.name
    )
  end

  @doc "What of an inbox a part of the menu shows. The rest is empty."
  def only(inbox, "all"), do: inbox

  def only(inbox, part) do
    Map.new(inbox, fn
      {:reviews, list} -> {:reviews, Enum.filter(list, &(review_part(&1) == part))}
      {key, list} -> {key, if(part(key) == part, do: list, else: [])}
    end)
  end

  def plan_path(%{issue: nil} = plan),
    do: ~p"/spaces/#{plan.space_id}/chats/#{plan.chat_id}?at=#{plan.message_number}"

  def plan_path(plan), do: ~p"/spaces/#{plan.space_id}/board/#{plan.issue.number}"

  defp part(kind) when kind in [:questions, :plans], do: "decisions"
  defp part(kind) when kind in [:requests, :knowledge], do: "reviews"
  defp part(:meetings), do: "meetings"
  defp part(:answers), do: "asked"
  defp part(_), do: "mentions"

  defp review_part(%{waiting: :stuck}), do: "decisions"
  defp review_part(%{reviewer_id: nil}), do: "decisions"
  defp review_part(_), do: "reviews"

  defp part_name("all"), do: gettext("All")
  defp part_name("decisions"), do: gettext("Decisions")
  defp part_name("meetings"), do: gettext("Meetings")
  defp part_name("reviews"), do: gettext("To review")
  defp part_name("mentions"), do: gettext("Mentions")

  def notice(%{kind: "given", body: body, issue: issue}),
    do: gettext("%{name} gave it to you in %{space}", name: body["by"], space: issue.space.name)

  def notice(%{kind: "released", body: body}),
    do: gettext("%{name} made it Ready again, so it isn't yours any more", name: body["by"])

  def notice(%{kind: "free"}),
    do: gettext("It doesn't wait for anything any more, so you have it now")

  def notice(%{kind: "yours", issue: issue}),
    do: gettext("It's your turn with it in %{space}", space: issue.space.name)

  def notice(%{kind: "no_agents", body: body}) do
    why = AgentboardWeb.PeopleParts.why_not(body["role"], body["why"])
    gettext("No agent can take it. %{why}", why: why)
  end

  def notice(%{kind: "dropped", body: body}),
    do:
      gettext("%{name} decided that nobody does it: %{reason}",
        name: body["by"],
        reason: body["reason"]
      )

  def notice(%{kind: "plan_failed", body: body}),
    do: gettext("There is no plan for it. %{reason}", reason: body["reason"])

  def notice(%{kind: "expired"}),
    do: gettext("Your time ran out, so it's Ready again. What you wrote is still there.")

  def notice(%{kind: "told", body: %{"on" => "wait", "stage" => stage}}),
    do: gettext("It has been in %{stage} for 4 hours", stage: stage)

  def notice(%{kind: "told", body: %{"on" => "enter", "stage" => stage}}),
    do: gettext("It arrived in %{stage}", stage: stage)

  def notice(%{kind: "told", body: %{"on" => "pass", "stage" => stage}}),
    do: gettext("It passed %{stage}", stage: stage)

  def notice(%{kind: "told", body: %{"on" => "fail", "stage" => stage}}),
    do: gettext("It failed %{stage}", stage: stage)
end
