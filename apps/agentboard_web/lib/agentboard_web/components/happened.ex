defmodule AgentboardWeb.Happened do
  @moduledoc "What happened, in words. Activity and the history of an issue show the same lines."
  use AgentboardWeb, :html
  alias Agentboard.Permissions
  alias AgentboardWeb.{PeopleParts, RunParts}
  import AgentboardWeb.QuestionParts, only: [asks: 1]

  attr :id, :string, required: true
  attr :event, :map, required: true

  def happened(assigns) do
    {name, to} = about(assigns.event)
    {before, link, rest} = around(event_text(assigns.event), name)
    said = said(assigns.event)
    assigns = assign(assigns, before: before, link: link, to: to, rest: rest, said: said)

    ~H"""
    <div id={@id} class="item">
      <.face member={@event.actor} />
      <div>
        <div class="by">
          <b>{if @event.actor, do: @event.actor.name, else: gettext("agentboard")}</b>
          <.time id={"#{@id}-at"} at={@event.at} />
        </div>
        <p phx-no-format>{@before}<.link :if={@link} class="link" navigate={@to}>{@link}</.link>{@rest}</p>
        <p :if={@said} class="said">{@said}</p>
      </div>
    </div>
    """
  end

  # What an event is about, as it's called in the text, and where that is.
  defp about(%{body: %{"meeting" => id, "title" => title}} = event),
    do: {title, ~p"/spaces/#{event.space_id}/meetings/#{id}"}

  defp about(%{body: %{"artifact" => id, "title" => title}} = event),
    do: {title, ~p"/spaces/#{event.space_id}/artifacts/#{id}"}

  defp about(%{body: %{"entry" => id, "title" => title}} = event),
    do: {title, ~p"/spaces/#{event.space_id}/knowledge/#{id}"}

  defp about(%{kind: "question." <> _, body: %{"chat" => id, "name" => name}} = event),
    do: {name, ~p"/spaces/#{event.space_id}/chats/#{id}?at=#{event.body["message"]}"}

  defp about(%{body: body} = event),
    do: {body["ref"], ~p"/spaces/#{event.space_id}/board/#{body["number"] || 0}"}

  # That name in the text becomes a link.
  defp around(text, nil), do: {text, nil, ""}

  defp around(text, ref) do
    case String.split(text, ref, parts: 2) do
      [before, rest] -> {before, ref, rest}
      _ -> {text, nil, ""}
    end
  end

  defp said(%{kind: "issue.message", body: %{"text" => text}}), do: text

  defp said(%{kind: kind, body: %{"problems" => [_ | _] = list}})
       when kind in ["issue.failed", "issue.not_merged"],
       do: Enum.join(list, "\n")

  defp said(%{kind: kind, body: body}) when kind in ["issue.asked", "question.asked"],
    do: asks(question(body))

  defp said(%{kind: kind, body: body}) when kind in ["issue.answered", "question.answered"],
    do: answer_text(body)

  defp said(%{kind: "meeting.settled", body: %{"item" => item, "result" => result}}),
    do: "#{item}\n#{result}"

  defp said(%{kind: "meeting.ended", body: %{"results" => results}}) do
    Enum.map_join(results, "\n", &"#{&1["text"]} #{&1["result"] || gettext("Not settled")}")
  end

  defp said(%{kind: kind, body: %{"reason" => reason}})
       when kind in [
              "issue.review_skipped",
              "run.paused",
              "run.failed",
              "issue.review_given",
              "issue.question_given",
              "question.given",
              "issue.dropped",
              "plan.declined",
              "plan.sent_back",
              "plan.failed"
            ],
       do: reason

  defp said(%{kind: "issue.passed_on", body: %{"why" => why}}), do: why
  defp said(%{kind: "artifact.edited", body: %{"note" => note}}) when note != "", do: note

  defp said(%{kind: "knowledge." <> _, body: %{"question" => question}}), do: question

  defp said(%{kind: "issue.ticked", body: %{"item" => item}}), do: item

  # What it said before, because what it says now is above.
  defp said(%{kind: "issue.changed", body: %{"field" => field, "old" => old}})
       when field in ["text", "checklist"] and old != "",
       do: old

  defp said(_), do: nil

  # Events have the words of agentboard's own questions in English.
  defp question(%{"kind" => kind, "question" => text}) do
    kind = Enum.find([:command, :files, :work], :question, &("#{&1}" == kind))
    %{kind: kind, text: text}
  end

  defp answer_text(%{"kind" => "question", "answer" => answer}), do: answer
  defp answer_text(%{"answer" => "once"}), do: gettext("Allow it once")
  defp answer_text(%{"answer" => "always"}), do: gettext("Always allow it here")
  defp answer_text(%{"answer" => "yes"}), do: gettext("Yes")
  defp answer_text(_), do: gettext("No")

  defp event_text(%{kind: kind, body: body} = event) do
    ref = body["ref"]

    case kind do
      "space.created" ->
        gettext("Started this space")

      "member.joined" ->
        gettext("Joined")

      "member.asked" ->
        gettext("Asked to join")

      "member.let_in" ->
        gettext("Let in %{name}", name: body["member"])

      "member.brought_in" ->
        gettext("Brought in %{name}", name: body["member"])

      "member.removed" ->
        gettext("Removed %{name}", name: body["member"])

      "member.left" ->
        gettext("Left")

      "lead.changed" ->
        gettext("Made %{name} the lead", name: body["new"])

      "role.changed" ->
        role_text(body)

      "role.added" ->
        gettext("Added the role %{role}", role: role(body["name"]))

      "role.renamed" ->
        renamed_text(body)

      "role.deleted" ->
        gettext("Deleted the role %{role}", role: role(body["name"]))

      "role.allowed" ->
        allowed_text(body)

      "role.denied" ->
        denied_text(body)

      "member.account_closed" ->
        closed_text(body)

      "chat.created" ->
        gettext("Started the chat %{chat}", chat: body["name"])

      "chat.archived" ->
        gettext("Archived the chat %{chat}", chat: body["name"])

      "chat.brought_back" ->
        gettext("Brought back the chat %{chat}", chat: body["name"])

      "chat.changed" ->
        Enum.map_join(body["changes"], ". ", &chat_text(body["name"], &1))

      "settings.changed" ->
        Enum.map_join(body["changes"], ". ", &change_text/1)

      "workflow.changed" ->
        workflow_text(body)

      "issue.created" ->
        created_text(ref, body)

      "issue.claimed" ->
        gettext("Took %{ref}", ref: ref)

      "issue.given" ->
        given_text(ref, body)

      "issue.split" ->
        gettext("Split %{ref} into %{list}", ref: ref, list: Enum.join(body["issues"], ", "))

      "issue.split_off" ->
        gettext("Split off sub-issues of %{ref}: %{list}",
          ref: ref,
          list: Enum.join(body["issues"], ", ")
        )

      "issue.passed_on" ->
        gettext("Passed %{ref} to an agent with the role %{role}", ref: ref, role: body["role"])

      "issue.passed_back" ->
        gettext("%{ref} went back to %{name}, who passed it on", ref: ref, name: body["member"])

      # Before milestone 14, from here to issue.for_role.
      "issue.handed_over" ->
        handed_over_text(ref, body["parts"])

      "issue.handed_back" ->
        gettext("%{ref} went back to %{name}, who handed it over", ref: ref, name: body["member"])

      "issue.for_role" ->
        gettext("Wants an agent with the role %{role} for %{ref}", ref: ref, role: body["role"])

      "issue.passed_to" ->
        gettext("%{name} goes on with %{ref}", ref: ref, name: body["member"])

      "issue.no_agents" ->
        gettext("No agent takes %{ref}: %{why}",
          ref: ref,
          why: PeopleParts.why_not(body["role"], body["why"])
        )

      "agents.let_in" ->
        gettext("Let agents with the role %{role} work here", role: body["role"])

      "agents.removed" ->
        gettext("Lets no agents with the role %{role} work here any more", role: body["role"])

      "agents.limited" ->
        limited_text(body["role"], body["new"])

      "agent.came" ->
        gettext("%{name} is here now, as %{role}", name: body["member"], role: body["role"])

      "note." <> what ->
        note_text(what, body["role"])

      "issue.planned_for" ->
        gettext("%{name} gets %{ref} once it doesn't wait any more",
          ref: ref,
          name: body["member"]
        )

      "issue.after" ->
        gettext("%{ref} comes after %{other}", ref: ref, other: body["other"])

      "issue.not_after" ->
        gettext("%{ref} doesn't come after %{other} any more", ref: ref, other: body["other"])

      "issue.ticked" ->
        ticked_text(ref, body["done"])

      "issue.dropped" ->
        gettext("Decided that nobody does %{ref}", ref: ref)

      "issue.parts_done" ->
        gettext("All parts of %{ref} are finished", ref: ref)

      "plan." <> what ->
        plan_text(what, ref, body)

      "epic." <> what ->
        epic_text(what, body["epic"])

      "issue.released" ->
        released_text(ref, body["member"], event.actor)

      "claim.renewed" ->
        gettext("Is still working on %{ref}", ref: ref)

      "claim.expired" ->
        gettext("Ran out of time with %{ref}", ref: ref)

      "issue.handed_in" ->
        handed_in_text(ref, body["commit"])

      "run.started" ->
        started_text(ref, body)

      "run.stopped" ->
        gettext("Stopped what %{name} was doing", name: body["member"])

      "issue.tested" ->
        tested_text(ref, body)

      "issue.merged" ->
        merged_text(ref, body["merged"])

      "issue.not_merged" ->
        gettext("%{ref} doesn't fit into the project any more", ref: ref)

      "issue.asked" ->
        gettext("Asked %{name} about %{ref}", name: body["asked"], ref: ref)

      "issue.answered" ->
        answered_text(ref, body)

      "issue.question_given" ->
        gettext("%{name} answers the question about %{ref}", name: body["asked"], ref: ref)

      "question.asked" ->
        gettext("Asked %{name} something in %{place}", name: body["asked"], place: place(body))

      "question.answered" ->
        gettext("Answered a question in %{place}", place: place(body))

      "question.given" ->
        gettext("%{name} answers the question in %{place}",
          name: body["asked"],
          place: place(body)
        )

      "meeting." <> what ->
        meeting_text(what, ref, body)

      "knowledge." <> what ->
        knowledge_text(what, body)

      "folder." <> what ->
        folder_text(what, body)

      "artifact." <> what ->
        artifact_text(what, body)

      "run.paused" ->
        paused_text(ref)

      "run.failed" ->
        failed_text(ref, body["run"])

      "issue.passed" ->
        checked(gettext("Approved %{ref}", ref: ref), body)

      "issue.review_skipped" ->
        skipped_text(ref, body)

      "issue.failed" ->
        checked(gettext("Found problems in %{ref}", ref: ref), body)

      "issue.stuck" ->
        stuck_text(ref, body)

      "issue.decided" ->
        decided_text(ref, body["answer"])

      "issue.review_given" ->
        asked_text(ref, body["asked"])

      "issue.changed" ->
        changed_text(ref, body)

      "issue.message" ->
        gettext("Wrote on %{ref}", ref: ref)

      "stage.entered" ->
        entered_text(ref, body)

      _ ->
        kind
    end
  end

  defp limited_text(role, nil),
    do: gettext("As many agents with the role %{role} can work here as anywhere", role: role)

  defp limited_text(role, 0), do: gettext("Paused the role %{role} here", role: role)

  defp limited_text(role, n),
    do: gettext("At most %{n} agents with the role %{role} work here at once", n: n, role: role)

  defp note_text("learned", role),
    do: gettext("Learned something, for all agents with the role %{role}", role: role)

  defp note_text("taught", role),
    do: gettext("Taught agents with the role %{role} something", role: role)

  defp note_text("corrected", role),
    do: gettext("Corrected a note of the role %{role}", role: role)

  defp note_text("restored", role),
    do: gettext("Brought back the earlier words of a note of the role %{role}", role: role)

  defp note_text(_, role), do: gettext("Let the role %{role} forget a note", role: role)

  # A meeting, or the chat of a message.
  defp place(body), do: body["title"] || body["name"]

  defp meeting_text("called", ref, %{"title" => title, "with" => names}) do
    names = Enum.join(names, ", ")

    if ref,
      do:
        gettext("Called the meeting %{title} about %{ref}, with %{names}",
          title: title,
          ref: ref,
          names: names
        ),
      else: gettext("Called the meeting %{title}, with %{names}", title: title, names: names)
  end

  defp meeting_text("joined", _, %{"title" => title, "answer" => "joined"}),
    do: gettext("Joined the meeting %{title}", title: title)

  defp meeting_text("joined", _, %{"title" => title}),
    do: gettext("Reads the minutes of the meeting %{title}", title: title)

  defp meeting_text("settled", _, %{"title" => title, "by" => nil}),
    do: gettext("All agents agreed in the meeting %{title}", title: title)

  defp meeting_text("settled", _, %{"title" => title}),
    do: gettext("Settled something in the meeting %{title}", title: title)

  defp meeting_text(_, _, %{"title" => title}),
    do: gettext("The meeting %{title} is over", title: title)

  defp knowledge_text("proposed", %{"title" => title}),
    do: gettext("Proposed the knowledge %{title}", title: title)

  defp knowledge_text("written", %{"title" => title}),
    do: gettext("Wrote down the knowledge %{title}", title: title)

  defp knowledge_text("changed", %{"title" => title}),
    do: gettext("Changed the knowledge %{title}", title: title)

  defp knowledge_text("accepted", %{"title" => title}),
    do: gettext("Accepted the knowledge %{title}", title: title)

  defp knowledge_text("rejected", %{"title" => title}),
    do: gettext("Rejected the knowledge %{title}", title: title)

  defp knowledge_text("outdated", %{"title" => title}),
    do: gettext("Said that the knowledge %{title} isn't true any more", title: title)

  defp knowledge_text("moved", %{"title" => title, "folder" => nil}),
    do: gettext("Took the knowledge %{title} out of its folder", title: title)

  defp knowledge_text("moved", %{"title" => title, "folder" => folder}),
    do: gettext("Put the knowledge %{title} in %{folder}", title: title, folder: path(folder))

  defp knowledge_text("missed", _), do: gettext("Looked for knowledge that isn't there:")

  defp knowledge_text(_, _), do: gettext("Decided that nobody has to write this down:")

  defp folder_text("created", body),
    do: gettext("Made the folder %{folder}", folder: path(body["path"]))

  defp folder_text("renamed", body) do
    gettext("Renamed the folder %{old} to %{new}",
      old: path(body["old"]),
      new: path(body["path"])
    )
  end

  defp folder_text(_, body),
    do: gettext("Deleted the folder %{folder}", folder: path(body["path"]))

  defp path(path), do: AgentboardWeb.KnowledgeParts.folder_path(path)

  defp artifact_text("published", %{"title" => title}),
    do: gettext("Published the artifact %{title}", title: title)

  defp artifact_text("edited", body) do
    gettext("Changed the artifact %{title}, now version %{version}",
      title: body["title"],
      version: body["version"]
    )
  end

  defp artifact_text("went_back", body) do
    gettext("Went back to version %{version} of the artifact %{title}",
      title: body["title"],
      version: body["to"]
    )
  end

  defp artifact_text("removed", %{"title" => title}),
    do: gettext("Removed the artifact %{title}", title: title)

  defp artifact_text(_, %{"title" => title}),
    do: gettext("Brought back the artifact %{title}", title: title)

  defp given_text(ref, %{"waited" => true, "member" => name}),
    do: gettext("%{ref} doesn't wait any more, and %{name} has it now", ref: ref, name: name)

  defp given_text(ref, body),
    do: gettext("Gave %{ref} to %{name}", ref: ref, name: body["member"])

  defp handed_over_text(ref, parts) do
    list =
      Enum.map_join(parts, ", ", fn part ->
        gettext("%{ref} to %{name} with %{amount}",
          ref: part["ref"],
          name: part["member"],
          amount: RunParts.dollars(part["budget"])
        )
      end)

    gettext("Handed over parts of %{ref}: %{list}", ref: ref, list: list)
  end

  defp ticked_text(ref, true), do: gettext("Ticked something on %{ref}", ref: ref)
  defp ticked_text(ref, _), do: gettext("Took a tick away on %{ref}", ref: ref)

  defp plan_text("asked", ref, body),
    do: gettext("Asked %{name} to split %{ref}", name: body["asked"], ref: ref)

  defp plan_text("proposed", nil, body) do
    ngettext(
      "Proposed 1 issue in %{chat}",
      "Proposed %{count} issues in %{chat}",
      body["count"],
      chat: body["chat"]
    )
  end

  defp plan_text("proposed", ref, body),
    do:
      gettext("Proposed to split %{ref} into %{n} parts, and %{name} decides",
        ref: ref,
        n: body["count"],
        name: body["asked"]
      )

  defp plan_text("changed", nil, body),
    do: gettext("Changed the proposed issues in %{chat}", chat: body["chat"])

  defp plan_text("changed", ref, _), do: gettext("Changed the plan for %{ref}", ref: ref)

  defp plan_text("approved", nil, body),
    do: gettext("Approved the proposed issues in %{chat}", chat: body["chat"])

  defp plan_text("approved", ref, _), do: gettext("Approved the plan for %{ref}", ref: ref)

  defp plan_text("declined", nil, body),
    do: gettext("Declined the proposed issues in %{chat}", chat: body["chat"])

  defp plan_text("declined", ref, _), do: gettext("Declined the plan for %{ref}", ref: ref)

  defp plan_text("sent_back", ref, _),
    do: gettext("Asked for another plan for %{ref}", ref: ref)

  defp plan_text(_, ref, _), do: gettext("There is no plan for %{ref}", ref: ref)

  defp epic_text("created", name), do: gettext("Started the epic %{epic}", epic: name)
  defp epic_text("changed", name), do: gettext("Changed the epic %{epic}", epic: name)
  defp epic_text("finished", name), do: gettext("Finished the epic %{epic}", epic: name)
  defp epic_text(_, name), do: gettext("The epic %{epic} goes on", epic: name)

  defp created_text(ref, %{"parent" => parent}),
    do: gettext("Added %{ref}, a part of %{parent}", ref: ref, parent: parent)

  defp created_text(ref, %{"message" => nil}), do: gettext("Added %{ref}", ref: ref)
  defp created_text(ref, _), do: gettext("Made %{ref} from a message", ref: ref)

  defp handed_in_text(ref, nil), do: gettext("Handed in %{ref}", ref: ref)

  defp handed_in_text(ref, commit) do
    gettext("Handed in %{ref}, as commit %{commit}",
      ref: ref,
      commit: RunParts.short_commit(commit)
    )
  end

  defp started_text(nil, body),
    do: gettext("Started to answer in %{chat}", chat: body["chat"])

  defp started_text(ref, %{"review" => true}), do: gettext("Started to check %{ref}", ref: ref)
  defp started_text(ref, %{"plan" => true}), do: gettext("Started to plan %{ref}", ref: ref)
  defp started_text(ref, _), do: gettext("Started to work on %{ref}", ref: ref)

  defp paused_text(nil), do: gettext("Couldn't answer")
  defp paused_text(ref), do: gettext("Paused %{ref}", ref: ref)

  defp tested_text(ref, %{"passed" => true}), do: gettext("The tests of %{ref} passed", ref: ref)
  defp tested_text(ref, _), do: gettext("The tests of %{ref} failed", ref: ref)

  defp merged_text(ref, commit) do
    gettext("Brought %{ref} into the project, as commit %{commit}",
      ref: ref,
      commit: RunParts.short_commit(commit)
    )
  end

  defp answered_text(ref, %{"nobody" => true}),
    do:
      gettext("Nobody answered about %{ref} in time, so what the agent recommended counts",
        ref: ref
      )

  defp answered_text(ref, _), do: gettext("Answered the question about %{ref}", ref: ref)

  defp failed_text(_, "advise"), do: gettext("Couldn't answer a question")
  defp failed_text(_, "turn"), do: gettext("Couldn't speak in a meeting")
  defp failed_text(nil, _), do: gettext("Couldn't answer")
  defp failed_text(ref, "tests"), do: gettext("Couldn't run the tests of %{ref}", ref: ref)
  defp failed_text(ref, "merge"), do: gettext("Couldn't merge %{ref}", ref: ref)
  defp failed_text(ref, "review"), do: gettext("Couldn't go on checking %{ref}", ref: ref)
  defp failed_text(ref, "plan"), do: gettext("Couldn't go on planning %{ref}", ref: ref)
  defp failed_text(ref, _), do: gettext("Couldn't go on with %{ref}", ref: ref)

  defp released_text(ref, name, %{name: actor}) when name not in [nil, actor],
    do: gettext("Took %{ref} back from %{name}", ref: ref, name: name)

  defp released_text(ref, _, _), do: gettext("Gave %{ref} back", ref: ref)

  defp role_text(body) do
    gettext("Changed the role of %{name} from %{old} to %{new}",
      name: body["member"],
      old: role(body["old"]),
      new: role(body["new"])
    )
  end

  defp renamed_text(body) do
    gettext("Renamed the role %{old} to %{new}", old: role(body["old"]), new: role(body["new"]))
  end

  defp allowed_text(body) do
    gettext("Allowed everyone with the role %{role}: %{permission}",
      role: role(body["name"]),
      permission: what(body["permission"])
    )
  end

  defp denied_text(body) do
    gettext("No longer allows everyone with the role %{role}: %{permission}",
      role: role(body["name"]),
      permission: what(body["permission"])
    )
  end

  # An event can name a permission that is gone by now.
  defp what(name) do
    case Permissions.load([name], Permissions.space()) do
      [permission] -> permission(permission)
      [] -> name
    end
  end

  defp skipped_text(ref, body) do
    text = checked(gettext("Skipped the review of %{ref}", ref: ref), body)

    if body["required"],
      do: gettext("%{text}. The owner requires one, and allowed them to", text: text),
      else: text
  end

  defp checked(text, body) do
    gettext("%{text} in %{stage}, version %{version}",
      text: text,
      stage: body["stage"],
      version: body["version"]
    )
  end

  defp stuck_text(ref, body) do
    gettext("%{ref} failed %{stage} too often, so %{name} decides what happens",
      ref: ref,
      stage: body["stage"],
      name: body["asked"] || gettext("someone")
    )
  end

  defp decided_text(ref, "once_more"), do: gettext("Let %{ref} be tried once more", ref: ref)
  defp decided_text(ref, _), do: gettext("Decided that someone else takes %{ref}", ref: ref)

  defp asked_text(ref, nil), do: gettext("Nobody is left to check %{ref}", ref: ref)
  defp asked_text(ref, name), do: gettext("%{name} checks %{ref} now", ref: ref, name: name)

  defp changed_text(ref, %{"field" => "text"}),
    do: gettext("Changed the description of %{ref}. Before it was:", ref: ref)

  defp changed_text(ref, %{"field" => "checklist"}),
    do: gettext("Changed the checklist of %{ref}. Before it was:", ref: ref)

  defp changed_text(ref, %{"field" => "epic", "new" => nil, "old" => old}),
    do: gettext("Took %{ref} out of the epic %{epic}", ref: ref, epic: old)

  defp changed_text(ref, %{"field" => "epic", "new" => new}),
    do: gettext("Put %{ref} in the epic %{epic}", ref: ref, epic: new)

  defp changed_text(ref, %{"field" => field} = body) do
    words =
      case field do
        "kind" -> &kind/1
        "priority" -> &priority/1
        _ -> & &1
      end

    gettext("Changed %{ref} from “%{old}” to “%{new}”",
      ref: ref,
      old: words.(body["old"]),
      new: words.(body["new"])
    )
  end

  defp entered_text(ref, %{"dropped" => true}),
    do: gettext("%{ref} is finished, without being done", ref: ref)

  defp entered_text(ref, %{"split" => true}),
    do: gettext("%{ref} is finished, because a plan took its place", ref: ref)

  defp entered_text(ref, %{"type" => "done"}), do: gettext("%{ref} is done", ref: ref)

  defp entered_text(ref, %{"type" => "check", "asked" => name} = body) when name != nil do
    why =
      case body["why"] do
        "automation" -> gettext("because an automation sends this kind of work to a person")
        _ -> nil
      end

    text =
      gettext("%{ref} is in %{stage}, and %{name} checks it",
        ref: ref,
        stage: body["name"],
        name: name
      )

    if why, do: "#{text}, #{why}", else: text
  end

  defp entered_text(ref, %{"tests" => true} = body),
    do: gettext("%{ref} is in %{stage}, and the tests run first", ref: ref, stage: body["name"])

  defp entered_text(ref, %{"type" => "check"} = body) do
    gettext("%{ref} is in %{stage}. Nobody here can check it yet", ref: ref, stage: body["name"])
  end

  defp entered_text(ref, body),
    do: gettext("%{ref} is in %{stage}", ref: ref, stage: body["name"])

  defp closed_text(%{"new_lead" => nil} = body),
    do: gettext("Closed the account of %{name}", name: body["member"])

  defp closed_text(body) do
    gettext("Closed the account of %{name}. %{lead} leads this space now",
      name: body["member"],
      lead: body["new_lead"]
    )
  end

  defp chat_text(_name, %{"field" => "name", "old" => old, "new" => new}),
    do: gettext("Renamed the chat %{old} to %{new}", old: old, new: new)

  defp chat_text(name, %{"field" => "purpose", "new" => new}),
    do: gettext("Changed what the chat %{chat} is for: %{purpose}", chat: name, purpose: new)

  defp chat_text(name, %{"field" => "speak_up", "new" => new}) do
    if to_string(new) == "true",
      do: gettext("Agents may speak up in the chat %{chat}", chat: name),
      else: gettext("Agents only answer in the chat %{chat} when mentioned", chat: name)
  end

  defp change_text(%{"field" => "speak", "new" => "0"}),
    do: gettext("Agents don't speak up here any more")

  defp change_text(%{"field" => "speak", "new" => new}) do
    ngettext(
      "An agent can speak up once a day",
      "An agent can speak up %{count} times a day",
      String.to_integer(new)
    )
  end

  defp change_text(%{"field" => "deep", "new" => "0"}),
    do: gettext("Agents don't hand work over here any more")

  defp change_text(%{"field" => "deep", "new" => new}) do
    ngettext(
      "Sub-issues can't have sub-issues of their own here",
      "Sub-issues can go %{count} levels deep here",
      String.to_integer(new)
    )
  end

  defp change_text(%{"field" => "access", "old" => old, "new" => new}) do
    gettext("Changed who can join from “%{old}” to “%{new}”", old: access(old), new: access(new))
  end

  defp change_text(%{"field" => "skip_review", "new" => "true"}),
    do: gettext("Reviews can be skipped here, by those whose role allows it")

  defp change_text(%{"field" => "skip_review"}), do: gettext("Nobody can skip a review here now")

  defp change_text(%{"field" => "files", "new" => "true"}),
    do: gettext("Agents can change files here, in a copy of the project")

  defp change_text(%{"field" => "files"}), do: gettext("Agents can't change files here now")

  defp change_text(%{"field" => "scripts", "new" => "true"}),
    do: gettext("Artifacts can run scripts here")

  defp change_text(%{"field" => "scripts"}), do: gettext("Artifacts can't run scripts here now")

  defp change_text(%{"field" => "commands", "new" => new}) do
    case new do
      "any" -> gettext("Agents can run any command here")
      "list" -> gettext("Agents can only run the commands on the list")
      _ -> gettext("Agents can't run commands here now")
    end
  end

  defp change_text(%{"field" => "command_list", "old" => old, "new" => new}) do
    added = for c <- new -- old, do: gettext("Added the command %{command}", command: c)
    gone = for c <- old -- new, do: gettext("Removed the command %{command}", command: c)
    Enum.join(added ++ gone, ". ")
  end

  defp change_text(%{"field" => "money", "old" => old, "new" => new}) do
    gettext("Agents here can spend $%{new} a day together, and not $%{old}", old: old, new: new)
  end

  defp change_text(%{"field" => "tests", "new" => ""}), do: gettext("No tests run here now")

  defp change_text(%{"field" => "tests", "new" => new}),
    do: gettext("The tests run with %{command}", command: new)

  defp change_text(%{"field" => "touch", "new" => new}),
    do: gettext("Files that touch logins are now: %{list}", list: Enum.join(new, ", "))

  defp change_text(%{"field" => "answer_hours", "new" => "0"}),
    do: gettext("Every question of an agent waits for an answer")

  defp change_text(%{"field" => "answer_hours", "new" => new}) do
    ngettext(
      "Small questions wait 1 hour for an answer",
      "Small questions wait %{count} hours for an answer",
      String.to_integer(new)
    )
  end

  defp change_text(%{"field" => field}), do: gettext("Changed %{setting}", setting: field)

  defp workflow_text(body) do
    changes = Enum.map_join(body["changes"], ". ", &stage_text/1)

    if body["required"],
      do: gettext("Requires a person's check here. %{changes}", changes: changes),
      else: gettext("Changed the workflow. %{changes}", changes: changes)
  end

  defp stage_text(%{"added" => name}), do: gettext("Added the stage %{stage}", stage: name)
  defp stage_text(%{"removed" => name}), do: gettext("Removed the stage %{stage}", stage: name)
  defp stage_text(%{"field" => "order"}), do: gettext("The stages have another order")

  defp stage_text(%{"field" => "automations", "old" => same, "new" => same}),
    do: gettext("Changed the automations")

  defp stage_text(%{"field" => "automations", "old" => old, "new" => new}),
    do: gettext("From %{old} to %{new} automations", old: old, new: new)

  defp stage_text(%{"field" => "text", "stage" => stage}),
    do: gettext("What to do in %{stage}", stage: stage)

  defp stage_text(%{"field" => field, "stage" => stage, "old" => old, "new" => new}) do
    gettext("%{stage}: %{what} from “%{old}” to “%{new}”",
      stage: stage,
      what: field_name(field),
      old: value(old),
      new: value(new)
    )
  end

  defp field_name("name"), do: gettext("its name")
  defp field_name("who"), do: gettext("who does it")
  defp field_name("job"), do: gettext("which agent role does it")
  defp field_name("pass"), do: gettext("where it goes next")
  defp field_name("fail"), do: gettext("where it goes back to")
  defp field_name("limit"), do: gettext("how often it can fail")
  defp field_name("tests"), do: gettext("whether the tests run first")

  defp value(none) when none in [nil, ""], do: gettext("nothing")
  defp value(true), do: gettext("yes")
  defp value(false), do: gettext("no")
  defp value("anyone"), do: gettext("whoever takes it")
  defp value("person"), do: gettext("a person")
  defp value("agent"), do: gettext("an agent")
  defp value(value), do: to_string(value)
end
