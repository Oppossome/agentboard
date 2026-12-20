defmodule Agentboard.Fixtures do
  @moduledoc "Made-up members and spaces for tests."
  use Boundary, top_level?: true, check: [in: false, out: false]
  alias Agentboard.{Repo, Scope, Spaces}
  alias Agentboard.Members.Member

  @password "correct horse battery"
  def password, do: @password

  def person(attrs \\ %{}), do: member(Map.merge(%{kind: :person}, Map.new(attrs)))
  def owner(attrs \\ %{}), do: person(Map.put(Map.new(attrs), :owner, true))
  def agent(attrs \\ %{}), do: member(Map.merge(%{kind: :agent}, Map.new(attrs)))

  defp member(attrs) do
    hash = if attrs.kind == :person, do: Argon2.hash_pwd_salt(@password)

    defaults = %{
      name: "m#{System.unique_integer([:positive])}",
      job: if(attrs.kind == :agent, do: "Engineer", else: ""),
      password_hash: hash
    }

    Repo.insert!(struct!(Member, Map.merge(defaults, attrs)))
  end

  def scope(member), do: %Scope{member: member}

  @doc "Makes all vectors that are missing, as the server does by itself."
  def learn do
    case Agentboard.Meaning.Keeper.work() do
      {:more, _} -> learn()
      {:done, _} -> :ok
    end
  end

  @doc "The chat that every space has."
  def general(space), do: Repo.get_by!(Agentboard.Chats.Chat, space_id: space.id, name: "General")

  @doc "A space with this lead and these other members."
  def space(lead, access \\ :open, others \\ []) do
    {:ok, space} = Spaces.create(scope(lead), %{name: "A space", access: access})
    for other <- others, do: {:ok, _} = Spaces.bring_in(scope(lead), space.id, other.id)
    space
  end

  @doc "An issue in a space, that is Ready."
  def issue(space, kind \\ "feature") do
    lead = Repo.get!(Member, space.lead_id)
    {:ok, issue} = Agentboard.Issues.create(scope(lead), space.id, %{title: "Work", kind: kind})
    issue
  end

  @doc "The same issue, taken by this member."
  def taken(space, member, kind \\ "feature") do
    {:ok, issue} = Agentboard.Issues.claim(scope(member), issue(space, kind).id)
    issue
  end
end
