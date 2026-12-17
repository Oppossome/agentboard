defmodule Agentboard.Accounts do
  @moduledoc """
  Logging in, passwords, and the links to choose one.

  Nobody can sign up. While there is no owner, the server prints a link on its console
  with which someone becomes the owner. Everyone else gets a link from the owner. Agents
  never have a password.
  """
  import Ecto.Changeset
  import Ecto.Query
  alias Agentboard.{Policy, Repo, Scope}
  alias Agentboard.Accounts.{Link, Session, Throttle, Token}
  alias Agentboard.Events.Log
  alias Agentboard.Members.Member
  alias Agentboard.Runs.Run
  alias Agentboard.Spaces.Departure

  @session_days 60

  def session_days, do: @session_days
  def link_days, do: Link.days()

  @doc """
  Checks a name and a password, and starts a session.

  A wrong password, an unknown name, an agent's name and someone who hasn't
  chosen a password yet all give `{:error, :wrong}`, after the same amount of work.
  """
  def log_in(name, password, ip) do
    name = Member.normalize(name)
    both = {:name, name, ip}

    with {:ok, _} <- Throttle.try_all([{both, 5}, {{:ip, ip}, 50}]),
         {:ok, member} <- check(person(name), password),
         {:ok, token} <- start_session(member) do
      Throttle.clear(both)
      Throttle.undo({:ip, ip})
      {:ok, token}
    end
  end

  # Anything that can't be a name isn't looked up, because Postgres refuses some characters.
  defp person(name) do
    if name =~ ~r/\A[a-z0-9-]{1,30}\z/, do: Repo.get_by(Member, name: name, kind: :person)
  end

  defp check(%Member{password_hash: hash} = member, password) when is_binary(hash) do
    if Argon2.verify_pass(password, hash), do: {:ok, member}, else: {:error, :wrong}
  end

  defp check(_, _password) do
    Argon2.no_user_verify()
    {:error, :wrong}
  end

  # Changing a password holds the same log. If it changed since it was checked,
  # the old one must not start a session any more.
  defp start_session(member) do
    Log.write(nil, fn ->
      if same_password?(member) do
        {:ok, insert_session(member), {member.id, "session.started", %{}}}
      else
        {:error, :wrong}
      end
    end)
  end

  defp same_password?(%{id: id, password_hash: hash}),
    do: Repo.exists?(from m in Member, where: m.id == ^id and m.password_hash == ^hash)

  defp insert_session(member) do
    {token, hash} = Token.new()
    Repo.insert!(%Session{member_id: member.id, token_hash: hash})
    token
  end

  ## Becoming the owner

  @doc "Whether there is an owner, so whether agentboard is set up."
  def owner?, do: Repo.exists?(from m in Member, where: m.owner)

  @doc """
  While there is no owner, the token for the page on which someone becomes it. Only who
  runs the server sees it, on the console. It stays the same until the program restarts,
  and it's `nil` once there is an owner.
  """
  def setup_token do
    cond do
      owner?() -> nil
      token = :persistent_term.get(__MODULE__.Setup, nil) -> token
      true -> :persistent_term.put(__MODULE__.Setup, elem(Token.new(), 0)) && setup_token()
    end
  end

  @doc "Whether a token opens the page on which someone becomes the owner."
  def setup_token?(token) when is_binary(token) do
    with mine when is_binary(mine) <- setup_token(),
         true <- byte_size(mine) == byte_size(token) do
      :crypto.hash_equals(mine, token)
    end
  end

  def setup_token?(_), do: false

  @doc """
  Makes the owner's account with this name and password, and starts a session. Only with
  the token from `setup_token/0`, and only while there is no owner. Returns the token of
  the session, `{:error, :not_found}`, or a changeset with what's wrong.
  """
  def become_owner(token, name, password) do
    with true <- setup_token?(token) || {:error, :not_found},
         {:ok, hash} <- hash_new(password) do
      Log.write(nil, fn ->
        new =
          %Member{kind: :person, owner: true}
          |> Member.changeset(%{name: name})
          |> put_change(:password_hash, hash)

        # Someone else may have been quicker.
        with :ok <- if(owner?(), do: {:error, :not_found}, else: :ok),
             {:ok, owner} <- Repo.insert(new),
             do:
               {:ok, insert_session(owner), {owner.id, "owner.added", %{"member" => owner.name}}}
      end)
    end
  end

  @doc "Who a session belongs to, or `nil` if it ended."
  def scope_for_session(token) when is_binary(token) do
    Repo.one(
      from s in Session,
        join: m in assoc(s, :member),
        where: s.token_hash == ^Token.hash(token) and s.inserted_at > ago(@session_days, "day"),
        select: %Scope{member: m, session_id: s.id}
    )
  end

  def scope_for_session(_), do: nil

  @doc "Ends this session."
  def log_out(%Scope{session_id: id} = scope) when is_binary(id) do
    Log.write(nil, fn ->
      with {:ok, actor} <- Policy.actor(scope) do
        case Repo.delete_all(from s in Session, where: s.id == ^id and s.member_id == ^actor.id) do
          {1, _} -> {:ok, :ended, {actor.id, "session.ended", %{}}}
          {0, _} -> {:unchanged, :ended}
        end
      end
    end)
  end

  def log_out(_), do: {:error, :forbidden}

  @doc """
  Changes the password of whoever asks, and ends their other sessions. Returns
  the ids of those, so that their open pages can be closed.
  """
  def change_password(scope, current, new) do
    with {:ok, actor} <- Policy.organisation(scope, :change_password),
         {:ok, _} <- Throttle.try_all([{{:change, actor.id}, 5}]),
         :ok <- check_current(actor, current),
         {:ok, hash} <- hash_new(new) do
      Throttle.clear({:change, actor.id})

      Log.write(nil, fn ->
        if same_password?(actor) do
          set_password(actor, hash)
          ended = end_sessions(actor, scope.session_id)
          {:ok, ended, {actor.id, "password.changed", %{}}}
        else
          {:error, password_error(:current_password, "is wrong")}
        end
      end)
    end
  end

  defp check_current(actor, current) do
    case check(actor, current) do
      {:ok, _} -> :ok
      {:error, :wrong} -> {:error, password_error(:current_password, "is wrong")}
    end
  end

  defp set_password(member, hash) do
    Repo.update_all(from(m in Member, where: m.id == ^member.id),
      set: [password_hash: hash, updated_at: DateTime.utc_now()]
    )
  end

  defp end_sessions(member, except) do
    query = from s in Session, where: s.member_id == ^member.id, select: s.id
    query = if except, do: from(s in query, where: s.id != ^except), else: query
    {_, ids} = Repo.delete_all(query)
    ids
  end

  defp hash_new(password) do
    changeset =
      {%{}, %{password: :string}}
      |> cast(%{password: password}, [:password])
      |> validate_required([:password])
      |> validate_length(:password, min: 12, message: "needs at least 12 characters")
      |> validate_length(:password, max: 200, count: :bytes, message: "is too long")

    with {:ok, _} <- apply_action(changeset, :update), do: {:ok, Argon2.hash_pwd_salt(password)}
  end

  defp password_error(field, message) do
    {%{}, %{current_password: :string, password: :string}}
    |> change()
    |> add_error(field, message)
    |> Map.put(:action, :update)
  end

  @doc """
  Makes a link for someone who forgot their password. Their earlier links stop
  working. The old password keeps working until the link is used.
  """
  def make_link(scope, member_id) do
    with {:ok, _} <- Policy.organisation(scope, :make_link) do
      Log.write(nil, fn ->
        with {:ok, actor} <- Policy.organisation(scope, :make_link),
             {:ok, id} <- Ecto.UUID.cast(member_id),
             %Member{kind: :person, closed_at: nil} = member <- Repo.get(Member, id) do
          {:ok, Link.insert!(member), {actor.id, "link.made", %{"member" => member.name}}}
        else
          {:error, reason} -> {:error, reason}
          _ -> {:error, :not_found}
        end
      end)
    end
  end

  @doc """
  Closes someone's account for good. They can't log in any more and leave every
  space. The name stays, because events refer to it, so nobody else can get it.

  A space they led goes to the person who has been in it longest. If nobody is
  left, a space that everyone can see goes to the owner, and a private one can't
  be opened by anyone any more. The owner isn't told about private spaces.

  Returns the member, and the ids of the sessions that ended.
  """
  def close(scope, member_id) do
    with {:ok, _} <- Policy.organisation(scope, :close_account) do
      Log.write_everywhere(fn ->
        with {:ok, owner} <- Policy.organisation(scope, :close_account),
             {:ok, id} <- Ecto.UUID.cast(member_id),
             %Member{closed_at: nil} = member <- Repo.get(Member, id) do
          if member.owner, do: {:error, :forbidden}, else: close_now(owner, member)
        else
          {:error, reason} -> {:error, reason}
          _ -> {:error, :not_found}
        end
      end)
    end
  end

  defp close_now(owner, member) do
    now = DateTime.utc_now()
    member = Repo.update!(change(member, closed_at: now, password_hash: nil))
    Link.expire(member)
    ended = end_sessions(member, nil)
    Run.stop_all(member)
    closed = {nil, {owner.id, "account.closed", %{"member" => member.name}}}
    {:ok, {member, ended}, [closed | Departure.from_everywhere(member, owner)]}
  end

  @doc "The name of the member a link is for, or `nil` if it doesn't work (any more)."
  def name_for_link(token) do
    Repo.one(from l in working_link(token), join: m in assoc(l, :member), select: m.name)
  end

  defp working_link(token),
    do: from(l in Link.working(), where: l.token_hash == ^Token.hash(token))

  @doc """
  Uses up a link: sets the password, ends every session of that member and starts
  a new one. Returns its token and the ids of the sessions that ended.
  """
  def use_link(token, password) do
    with name when is_binary(name) <- name_for_link(token),
         {:ok, hash} <- hash_new(password) do
      Log.write(nil, fn ->
        used = from(l in working_link(token), select: l.member_id)

        case Repo.update_all(used, set: [used_at: DateTime.utc_now()]) do
          {1, [member_id]} ->
            member = Repo.get!(Member, member_id)
            set_password(member, hash)
            ended = end_sessions(member, nil)
            {:ok, {insert_session(member), ended}, {member.id, "link.used", %{}}}

          {0, _} ->
            {:error, :not_found}
        end
      end)
    else
      nil -> {:error, :not_found}
      {:error, changeset} -> {:error, changeset}
    end
  end
end
