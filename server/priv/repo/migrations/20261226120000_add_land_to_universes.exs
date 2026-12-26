defmodule Sosh.Repo.Migrations.AddLandToUniverses do
  use Ecto.Migration

  # The universes there are were grown the first way (Sosh.Universes.land/0).
  def change do
    alter table(:universes) do
      add :land, :integer, null: false, default: 1
    end
  end
end
