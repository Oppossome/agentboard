defmodule Agentboard do
  @moduledoc """
  The rules and the database. It knows nothing about the web.

  Other apps may only use this module and the ones listed in `exports`. The
  `boundary` compiler checks that. `Agentboard.Repo` stays out of the list, so
  nothing can read or write without going through a function in this app, and
  each of those asks `Agentboard.Policy` first.

  Functions take the `Agentboard.Scope` of whoever asks. They answer
  `{:error, :not_found}` for something that member can't know about, the same as
  for something that doesn't exist, and `{:error, :forbidden}` for something they
  can see but not do. Lists leave out what the member can't see.
  """
  use Boundary,
    deps: [],
    exports: [
      Accounts,
      AgentRoles,
      Artifacts,
      Chats,
      Chats.Chat,
      Epics,
      Events,
      Events.Event,
      Handovers,
      Inbox,
      Install,
      Issues,
      Issues.Change,
      Issues.Epic,
      Issues.Issue,
      Issues.Plan,
      Issues.Question,
      Knowledge,
      Knowledge.Entry,
      Knowledge.Folder,
      Meaning.Keeper,
      Meaning.Model,
      Meetings,
      Meetings.Meeting,
      Members,
      Members.AgentRole,
      Members.Member,
      Notes,
      Notes.Note,
      Notifications,
      Notifications.Sender,
      Permissions,
      Plans,
      Questions,
      Runs,
      Runs.Run,
      Runs.Secrets,
      Scope,
      Spaces,
      Spaces.Role,
      Spaces.Space,
      Workflow,
      Workflow.Automation,
      Workflows
    ],
    check: [aliases: true]
end
