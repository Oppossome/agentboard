defmodule AgentboardWeb.Happened do
  @moduledoc "What happened, in words. Activity and the history of an issue show the same lines."
  use AgentboardWeb, :html
  alias Agentboard.Permissions
  import AgentboardWeb.QuestionParts, only: [asks: 1]

  attr :id, :string, required: true
  attr :event, :map, required: true

  def happened(assigns) do
    {before, link, rest} = around(event_text(assigns.event), assigns.event.body["ref"])
    said = said(assigns.event)
    assigns = assign(assigns, before: before, link: link, rest: rest, said: said)

    ~H"""
    <div id={@id} class="item">
      <.face member={@event.actor} />
      <div>
        <div class="by">
          <b>{if @event.actor, do: @event.actor.name, else: gettext("agentboard")}</b>
          <.time id={"#{@id}-at"} at={@event.at} />
        </div>
        <p phx-no-format>{@before}<.link :if={@link} class="link" navigate={~p"/spaces/#{@event.space_id}/board/#{@event.body["number"]}"}>{@link}</.link>{@rest}</p>
        <p :if={@said} class="said">{@said}</p>
      </div>
    </div>
    """
  end

  # The name of the issue in the text becomes a link.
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

  defp said(%{kind: "issue.asked", body: body}), do: asks(question(body))
  defp said(%{kind: "issue.answered", body: body}), do: answer_text(body)

  defp said(%{kind: kind, body: %{"reason" => reason}})
       when kind in ["issue.review_skipped", "run.paused", "run.failed", "issue.review_given"],
       do: reason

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

  def event_text(%{kind: kind, body: body} = event) do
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
        gettext("Gave %{ref} to %{name}", ref: ref, name: body["member"])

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
        kind_text(ref, body)

      "issue.message" ->
        gettext("Wrote on %{ref}", ref: ref)

      "stage.entered" ->
        entered_text(ref, body)

      _ ->
        kind
    end
  end

  defp created_text(ref, %{"message" => nil}), do: gettext("Added %{ref}", ref: ref)
  defp created_text(ref, _), do: gettext("Made %{ref} from a message", ref: ref)

  defp handed_in_text(ref, nil), do: gettext("Handed in %{ref}", ref: ref)

  defp handed_in_text(ref, commit) do
    gettext("Handed in %{ref}, as commit %{commit}",
      ref: ref,
      commit: String.slice(commit, 0, 10)
    )
  end

  defp started_text(nil, body),
    do: gettext("Started to answer in %{chat}", chat: body["chat"])

  defp started_text(ref, %{"review" => true}), do: gettext("Started to check %{ref}", ref: ref)
  defp started_text(ref, _), do: gettext("Started to work on %{ref}", ref: ref)

  defp paused_text(nil), do: gettext("Couldn't answer")
  defp paused_text(ref), do: gettext("Paused %{ref}", ref: ref)

  defp tested_text(ref, %{"passed" => true}), do: gettext("The tests of %{ref} passed", ref: ref)
  defp tested_text(ref, _), do: gettext("The tests of %{ref} failed", ref: ref)

  defp merged_text(ref, commit) do
    gettext("Brought %{ref} into the project, as commit %{commit}",
      ref: ref,
      commit: String.slice(commit, 0, 10)
    )
  end

  defp answered_text(ref, %{"nobody" => true}),
    do:
      gettext("Nobody answered about %{ref} in time, so what the agent recommended counts",
        ref: ref
      )

  defp answered_text(ref, _), do: gettext("Answered the question about %{ref}", ref: ref)

  defp failed_text(nil, _), do: gettext("Couldn't answer")
  defp failed_text(ref, "tests"), do: gettext("Couldn't run the tests of %{ref}", ref: ref)
  defp failed_text(ref, "merge"), do: gettext("Couldn't merge %{ref}", ref: ref)
  defp failed_text(ref, "review"), do: gettext("Couldn't go on checking %{ref}", ref: ref)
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

  defp kind_text(ref, body) do
    gettext("Changed %{ref} from “%{old}” to “%{new}”",
      ref: ref,
      old: kind(body["old"]),
      new: kind(body["new"])
    )
  end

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

  defp change_text(%{"field" => "access", "old" => old, "new" => new}) do
    gettext("Changed who can join from “%{old}” to “%{new}”", old: access(old), new: access(new))
  end

  defp change_text(%{"field" => "skip_review", "new" => "true"}),
    do: gettext("Reviews can be skipped here, by those whose role allows it")

  defp change_text(%{"field" => "skip_review"}), do: gettext("Nobody can skip a review here now")

  defp change_text(%{"field" => "files", "new" => "true"}),
    do: gettext("Agents can change files here, in a copy of the project")

  defp change_text(%{"field" => "files"}), do: gettext("Agents can't change files here now")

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
  defp field_name("job"), do: gettext("the agent's job")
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
