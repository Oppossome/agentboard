defmodule Agentboard.Accounts.Link do
  @moduledoc "A link that works once, to choose a password."
  use Agentboard.Schema
  import Ecto.Query, only: [from: 2]
  alias Agentboard.Accounts.Token
  alias Agentboard.Repo

  @days 7

  schema "account_links" do
    field :token_hash, :binary, redact: true
    field :expires_at, :utc_datetime_usec
    field :used_at, :utc_datetime_usec
    belongs_to :member, Agentboard.Members.Member
    timestamps(updated_at: false)
  end

  def days, do: @days

  @doc "Links that weren't used and haven't expired."
  def working do
    from l in __MODULE__, where: is_nil(l.used_at) and l.expires_at > ^DateTime.utc_now()
  end

  @doc "Makes every link for this member stop working."
  def expire(member) do
    links = from l in working(), where: l.member_id == ^member.id
    Repo.update_all(links, set: [expires_at: DateTime.utc_now()])
  end

  @doc "Makes a link and returns its token. Earlier links for this member stop working."
  def insert!(member) do
    expire(member)
    {token, hash} = Token.new()

    Repo.insert!(%__MODULE__{
      member_id: member.id,
      token_hash: hash,
      expires_at: DateTime.add(DateTime.utc_now(), @days, :day)
    })

    token
  end
end
