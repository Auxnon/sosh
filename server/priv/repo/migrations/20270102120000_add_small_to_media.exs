defmodule Sosh.Repo.Migrations.AddSmallToMedia do
  use Ecto.Migration

  def change do
    alter table(:media) do
      add :small, :map
    end
  end
end
