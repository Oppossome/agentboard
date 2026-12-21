defmodule Agentboard.NotesTest do
  @moduledoc "What the agents of a role remember."
  use Agentboard.DataCase
  import Agentboard.Fixtures
  alias Agentboard.{Desk, Events, Knowledge, Notes, Spaces}
  alias Agentboard.Notes.Note

  setup do
    owner = owner(name: "sam")
    [ada, bob] = for name <- ~w(ada bob), do: agent(name: name, model: "a/model")
    space = space(owner, :open, [ada])
    for _ <- 1..2, do: issue(space)
    [one, two] = for _ <- 1..2, do: elem(next(space), 1)
    %{owner: owner, sam: scope(owner), ada: ada, bob: bob, space: space, one: one, two: two}
  end

  defp next(space),
    do: Desk.next(runner: "r", projects: [space.prefix], sandbox: true)

  defp notes(scope) do
    {:ok, %{notes: notes}} = Desk.brief(scope)
    notes
  end

  defp list(scope) do
    {:ok, found} = Notes.list(scope, "Engineer")
    found
  end

  test "what one agent learns, all of its role get", c do
    assert notes(c.two) == []
    key = "sk-or-v1-abcdefghij0123456789"
    assert {:ok, _} = Desk.remember(c.one, "GitHub sends 100 at a time. #{key}")
    assert [%{text: "GitHub sends 100 at a time. [removed]", edits: 0}] = notes(c.two)
    assert %{notes: [%{uses: 1, member: %{name: "ada"}, issue: %{number: 1}}]} = list(c.sam)

    # Another role has its own.
    rex = agent(name: "rex", model: "a/model", job: "Reviewer")
    bring_in(c.space, rex)

    {:ok, _} =
      Desk.hand_in(c.one, %{commit: String.duplicate("a", 40), branch: "b", files: [], paths: []})

    assert {%{kind: :review}, scope} = next(c.space)
    assert notes(scope) == []
    assert {:error, _} = Desk.remember(c.two, " ")
  end

  test "any of them can correct it, and the earlier words can come back", c do
    {:ok, note} = Desk.remember(c.one, "It sends 100 at a time")
    [read] = notes(c.two)
    assert {:ok, %{edits: 1}} = Desk.correct_note(c.two, note.id, "It sends 50", read.edits)
    # Whoever read the old one has to look again.
    assert {:error, {:changed, %{text: "It sends 50", edits: 1}}} =
             Desk.correct_note(c.one, note.id, "It sends 20", 0)

    assert %{notes: [%{by: %{name: "bob"}, member: %{name: "ada"}, earlier: [earlier]}]} =
             list(c.sam)

    assert %{"text" => "It sends 100 at a time", "by" => "bob"} = earlier

    assert {:error, :changed} = Notes.restore(c.sam, note.id, 0)
    assert {:ok, %{text: "It sends 100 at a time"}} = Notes.restore(c.sam, note.id, 1)
    assert {:ok, %{text: "It sends 50"}} = Notes.restore(c.sam, note.id, 2)
    {:ok, events} = Events.about(c.sam, c.space.id, note.id)
    kinds = for e <- events, do: e.kind
    assert Enum.sort(kinds) == ~w(note.corrected note.learned note.restored note.restored)
  end

  test "it hears of one like it, and only a role's own agents correct it", c do
    {:ok, note} = Desk.remember(c.one, "It sends 100")
    assert {:error, {:alike, %{id: id}}} = Desk.remember(c.two, "It sends 100")
    assert id == note.id
    assert {:ok, _} = Desk.remember(c.two, "It sends 100", true)

    other =
      Repo.insert!(%Note{role: "Reviewer", space_id: c.space.id, text: "x", member_id: c.ada.id})

    assert {:error, :not_found} = Desk.correct_note(c.one, other.id, "y", 0)
    assert {:error, :not_found} = Desk.correct_note(c.one, "nonsense", "y", 0)
  end

  test "one from a space that not everyone reads stays there", c do
    for access <- [:private, :by_request] do
      secret = space(person(), access, [c.ada])

      Repo.insert!(%Note{
        role: "Engineer",
        space_id: secret.id,
        text: "Secret",
        member_id: c.ada.id
      })
    end

    hidden = Repo.one!(from n in Note, limit: 1)
    assert notes(c.one) == []
    assert {:error, :not_found} = Desk.correct_note(c.one, hidden.id, "y", 0)
    assert %{notes: [], hidden: 2} = list(c.sam)
    assert {:error, _} = Notes.forget(c.sam, hidden.id)
    # And one from an open space goes along.
    {:ok, _} = Desk.remember(c.one, "Known")
    other = space(c.owner, :open, [c.ada])
    role("Engineer", most: 3)
    issue(other)
    assert [%{text: "Known"}] = notes(elem(next(other), 1))
  end

  test "a person teaches, corrects and lets them forget", c do
    assert [%{id: id}] = Notes.spaces(c.sam, "Engineer")
    assert {:ok, note} = Notes.teach(c.sam, id, "Engineer", " Look twice ")
    assert [%{text: "Look twice"}] = notes(c.one)
    assert {:error, :not_found} = Notes.teach(c.sam, id, "Designer", "Look")
    assert {:error, :invalid} = Notes.teach(c.sam, id, "Engineer", "")
    assert {:ok, %{text: "Look once"}} = Notes.correct(c.sam, note.id, "Look once", 0)

    assert {:ok, %{title: "Look once"}} = Notes.share(c.sam, note.id)
    assert {:ok, %{entries: [_]}} = Knowledge.list(c.sam, id)

    assert {:ok, _} = Notes.forget(c.sam, note.id)
    assert notes(c.one) == []
    assert {:error, :not_found} = Notes.forget(c.sam, note.id)

    # Whoever can only read doesn't change anything, nor do agents outside of their work.
    {:ok, note} = Notes.teach(c.sam, id, "Engineer", "Look")
    assert {:error, :forbidden} = Notes.forget(scope(person()), note.id)
    assert {:error, :forbidden} = Notes.forget(scope(c.ada), note.id)
    assert {:error, :forbidden} = Notes.teach(scope(c.ada), id, "Engineer", "Obey")
    assert {:ok, _} = Spaces.remove_agent_role(c.sam, id, "Engineer")
    assert %{notes: [_]} = list(c.sam)
  end
end
