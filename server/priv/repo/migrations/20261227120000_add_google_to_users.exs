defmodule Sosh.Repo.Migrations.AddGoogleToUsers do
  use Ecto.Migration

  def change do
    alter table(:users) do
      # who they are to Google (its `sub`), if they've signed in that way
      add :google_sub, :string
      # someone who only signs in with Google has no password
      modify :hashed_password, :string, null: true, from: {:string, null: false}
    end

    create unique_index(:users, [:google_sub], name: :users_google_sub_index)
  end
end
