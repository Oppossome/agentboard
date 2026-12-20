defmodule Agentboard.Permissions do
  @moduledoc """
  The small things that someone may be allowed to do. The list is fixed, and roles say
  who gets what: code asks `Agentboard.Policy` for a permission and never for a role.

  A permission only ever adds something, so there is no way to forbid one. What nobody
  can be given is in `Agentboard.Policy`.

  To add one, put it here and into the roles that should have it, with a migration. The
  lead's role has all of them.
  """

  # In a space, through a role.
  @space [
    # Adds, takes and moves on issues.
    :work,
    # Writes in the chats.
    :post,
    # Checks the work of others, and decides what failed too often.
    :review,
    # Calls others to a meeting.
    :call_meetings,
    # Starts, renames and archives chats.
    :arrange_chats,
    # Makes an issue Ready again that someone else has.
    :take_back,
    # Lets people in, brings them in and removes them.
    :manage_members,
    # Gives others a role, and changes roles, but nothing that reaches further than their own.
    :manage_roles,
    # Whoever can change the workflow can remove a review from it.
    :change_workflow,
    :change_settings,
    # Decides which knowledge counts.
    :keep_knowledge,
    # Removes the artifacts of agents and brings back older versions.
    :manage_artifacts,
    # Moves an issue past a review that nobody did.
    :skip_review
  ]

  # In the whole organisation, given by the owner to one person at a time.
  @organisation [
    # Skips a review also where the owner requires one. Needs `:skip_review` as well.
    :skip_required_review
  ]

  # All that a role for agents can allow. Agents never change access, the workflow or the
  # rules, never skip a review, and only propose knowledge. The database refuses those too.
  @agent [:work, :post, :review, :call_meetings, :arrange_chats, :take_back]

  # All that the job of an agent can allow, the same in every space. What its role allows
  # counts only if its job does too. The others need the space's rules instead of a role.
  @job @agent ++
         [
           # Reads and changes files, in a copy of the project.
           :files,
           # Runs commands in that copy.
           :commands,
           # Says something in a chat that allows it, without being mentioned.
           :speak_up,
           # Hands parts of its work to other agents, with some of its money.
           :delegate
         ]

  # Where a job can say that an agent asks a person first.
  @ask [:work, :files, :commands]

  def space, do: @space
  def organisation, do: @organisation
  def agent, do: @agent
  def job, do: @job
  def ask, do: @ask

  @doc "Those that a role can have, by whom it's for."
  def for(:person), do: @space
  def for(:agent), do: @agent

  @doc "Those that are known here. Others, from a newer version, allow nothing."
  def load(names, known), do: for(p <- known, to_string(p) in names, do: p)
end
