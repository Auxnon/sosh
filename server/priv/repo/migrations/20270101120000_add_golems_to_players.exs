defmodule Sosh.Repo.Migrations.AddGolemsToPlayers do
  use Ecto.Migration

  def change do
    alter table(:players) do
      # golems on their way from one universe to the next with their owner
      add :golems, {:array, :text}, default: [], null: false
    end
  end
end
