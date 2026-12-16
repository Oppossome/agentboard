defmodule Agentboard.Repo.Migrations.CloseAccounts do
  use Ecto.Migration

  def change do
    # The member stays, because events and messages name them.
    alter table(:members), do: add(:closed_at, :utc_datetime_usec)

    create constraint(:members, :closed_means_locked,
             check: "closed_at IS NULL OR (password_hash IS NULL AND NOT owner)"
           )
  end
end
