defmodule Sosh.Repo.Migrations.AddWildToPlayers do
  use Ecto.Migration

  def change do
    alter table(:players) do
      # in the wilderness: where they fell from, and the bag they fell with
      add :wild, :map
    end
  end
end
