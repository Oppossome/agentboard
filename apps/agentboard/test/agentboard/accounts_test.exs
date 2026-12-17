defmodule Agentboard.AccountsTest do
  use Agentboard.DataCase
  import Agentboard.Fixtures
  alias Agentboard.{Accounts, Install, Members, Scope}
  alias Agentboard.Members.Member

  @ip "192.0.2.1"
  @new "a brand new password"

  defp log_in!(member) do
    {:ok, token} = Accounts.log_in(member.name, password(), @ip)
    {token, Accounts.scope_for_session(token)}
  end

  # As if the waiting time is over.
  defp wait_over, do: Repo.update_all("throttles", set: [blocked_until: nil])

  describe "log_in" do
    test "starts a session, however the name is written" do
      %{id: id} = person(name: "sam")
      assert {:ok, token} = Accounts.log_in(" Sam ", password(), @ip)
      assert %Scope{member: %{id: ^id}} = Accounts.scope_for_session(token)
      refute Accounts.scope_for_session("something else")
    end

    test "gives one answer for everything that is wrong" do
      person(name: "sam")
      agent(name: "coder-1")
      person(name: "no-password-yet", password_hash: nil)

      for name <- ["sam", "nobody", "coder-1", "no-password-yet", "", "a\0b", "ünknown"],
          do: assert({:error, :wrong} = Accounts.log_in(name, "wrong", @ip))
    end

    test "slows down repeated tries, the same for known and unknown names" do
      person(name: "sam")

      for name <- ["sam", "nobody"] do
        for _ <- 1..5, do: assert({:error, :wrong} = Accounts.log_in(name, "wrong", @ip))
        assert {:error, {:wait, 5}} = Accounts.log_in(name, "wrong", @ip)
        wait_over()
        assert {:error, :wrong} = Accounts.log_in(name, "wrong", @ip)
        assert {:error, {:wait, 10}} = Accounts.log_in(name, "wrong", @ip)
      end

      # The right password waits too, but someone elsewhere isn't locked out.
      assert {:error, :wrong} = Accounts.log_in("sam", "wrong", @ip)
      assert {:error, {:wait, _}} = Accounts.log_in("sam", password(), @ip)
      assert {:ok, _} = Accounts.log_in("sam", password(), "192.0.2.2")
    end

    test "slows down one address that tries many names" do
      for n <- 1..50, do: Accounts.log_in("name-#{n}", "wrong", @ip)
      assert {:error, {:wait, _}} = Accounts.log_in("another", "wrong", @ip)
    end

    test "forgets the tries after the right password" do
      sam = person(name: "sam")
      for _ <- 1..4, do: Accounts.log_in("sam", "wrong", @ip)
      log_in!(sam)
      for _ <- 1..4, do: assert({:error, :wrong} = Accounts.log_in("sam", "wrong", @ip))
    end

    test "a session ends after logging out, or after a while" do
      sam = person()
      {token, scope} = log_in!(sam)
      assert {:ok, _} = Accounts.log_out(scope)
      refute Accounts.scope_for_session(token)

      {token, _} = log_in!(sam)
      old = DateTime.add(DateTime.utc_now(), -Accounts.session_days() - 1, :day)
      Repo.update_all("sessions", set: [inserted_at: old])
      refute Accounts.scope_for_session(token)
    end
  end

  describe "change_password" do
    test "ends every other session" do
      sam = person()
      {here, scope} = log_in!(sam)
      {there, other} = log_in!(sam)
      {someone, _} = log_in!(person())

      assert {:ok, [ended]} = Accounts.change_password(scope, password(), @new)
      assert ended == other.session_id
      assert Accounts.scope_for_session(here)
      refute Accounts.scope_for_session(there)
      assert Accounts.scope_for_session(someone)

      assert {:error, :wrong} = Accounts.log_in(sam.name, password(), @ip)
      assert {:ok, _} = Accounts.log_in(sam.name, @new, @ip)
    end

    test "needs the current password and a long enough new one" do
      scope = scope(person())
      assert {:error, changeset} = Accounts.change_password(scope, "wrong", @new)
      assert %{current_password: ["is wrong"]} = errors_on(changeset)
      assert {:error, changeset} = Accounts.change_password(scope, password(), "short")
      assert %{password: [_]} = errors_on(changeset)
    end

    test "can't be used to guess the password" do
      scope = scope(person())
      for _ <- 1..5, do: Accounts.change_password(scope, "wrong", @new)
      assert {:error, {:wait, _}} = Accounts.change_password(scope, password(), @new)
    end
  end

  describe "links" do
    setup do
      owner = owner()
      {:ok, {member, token}} = Members.add_person(scope(owner), %{name: "dana", job: "Writer"})
      %{owner: owner, member: member, token: token}
    end

    test "work once", %{token: token} do
      assert "dana" = Accounts.name_for_link(token)
      assert {:ok, {session, []}} = Accounts.use_link(token, @new)
      assert %{member: %{name: "dana"}} = Accounts.scope_for_session(session)

      refute Accounts.name_for_link(token)
      assert {:error, :not_found} = Accounts.use_link(token, @new)
      assert {:ok, _} = Accounts.log_in("dana", @new, @ip)
    end

    test "aren't used up by a password that is too short", %{token: token} do
      assert {:error, %Ecto.Changeset{}} = Accounts.use_link(token, "short")
      assert {:ok, _} = Accounts.use_link(token, @new)
    end

    test "end every session when a password was forgotten", context do
      {:ok, {session, _}} = Accounts.use_link(context.token, @new)
      {:ok, link} = Accounts.make_link(scope(context.owner), context.member.id)
      assert Accounts.scope_for_session(session)

      assert {:ok, {_, [_]}} = Accounts.use_link(link, "yet another password")
      refute Accounts.scope_for_session(session)
    end

    test "stop working when there is a newer one, or after a while", context do
      {:ok, newer} = Accounts.make_link(scope(context.owner), context.member.id)
      assert {:error, :not_found} = Accounts.use_link(context.token, @new)
      Repo.update_all("account_links", set: [expires_at: DateTime.utc_now()])
      assert {:error, :not_found} = Accounts.use_link(newer, @new)
    end

    test "aren't made for agents", %{owner: owner} do
      assert {:error, :not_found} = Accounts.make_link(scope(owner), agent().id)
    end
  end

  test "the database refuses an agent with a password" do
    assert_raise Ecto.ConstraintError, ~r/agents_have_no_password/, fn ->
      Repo.insert!(%Member{kind: :agent, name: "sly", password_hash: "x"})
    end
  end

  test "names are unique, also between people and agents" do
    owner = scope(owner())
    assert {:ok, %{kind: :agent}} = Members.add_agent(owner, %{name: "Coder-1"})
    assert {:error, changeset} = Members.add_person(owner, %{name: "coder-1"})
    assert %{name: ["is already taken"]} = errors_on(changeset)
    assert {:error, _} = Members.add_person(owner, %{name: "two words"})
  end

  test "a form can't make someone the owner" do
    {:ok, {member, _}} =
      Members.add_person(scope(owner()), %{"name" => "eve", "owner" => "true", "kind" => "agent"})

    assert %{owner: false, kind: :person} = member
  end

  describe "becoming the owner" do
    test "takes the token from the console, once" do
      token = Accounts.setup_token()
      assert token == Accounts.setup_token()
      refute Accounts.setup_token?("nonsense")
      refute Accounts.setup_token?(nil)
      assert {:error, :not_found} = Accounts.become_owner("nonsense", "sam", @new)
      assert {:error, %Ecto.Changeset{}} = Accounts.become_owner(token, "sam", "short")
      assert {:error, %Ecto.Changeset{}} = Accounts.become_owner(token, "Not a name!", @new)
      refute Accounts.owner?()

      assert {:ok, session} = Accounts.become_owner(token, "Sam", @new)

      assert %{member: %{name: "sam", owner: true, kind: :person}} =
               Accounts.scope_for_session(session)

      assert {:ok, _} = Accounts.log_in("sam", @new, @ip)
      # Nobody else.
      refute Accounts.setup_token()
      refute Accounts.setup_token?(token)
      assert {:error, :not_found} = Accounts.become_owner(token, "eve", @new)
    end

    test "not where there is an owner already" do
      owner()
      refute Accounts.setup_token()
    end

    test "the owner can get a new link on the command line" do
      assert {:error, :no_owner} = Install.owner_link()
      owner(name: "sam")
      assert {:ok, first} = Install.owner_link()
      assert {:ok, again} = Install.owner_link()
      refute Accounts.name_for_link(first)
      assert "sam" = Accounts.name_for_link(again)
    end
  end
end
