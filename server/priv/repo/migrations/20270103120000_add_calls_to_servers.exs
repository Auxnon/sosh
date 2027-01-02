defmodule Sosh.Repo.Migrations.AddCallsToServers do
  use Ecto.Migration

  # whether a server has calls: its owner's to turn off (Sosh.Calls)
  def change do
    alter table(:servers) do
      add :calls, :boolean, null: false, default: true
    end
  end
end
