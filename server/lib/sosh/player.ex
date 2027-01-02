defmodule Sosh.Player do
  @moduledoc "A player, by name: their bag and where they were. See `Sosh.Players`."
  use Ecto.Schema

  @primary_key {:name, :string, autogenerate: false}
  schema "players" do
    field :gx, :integer, default: 0
    field :gy, :integer, default: 0
    # feet, in their universe; nil puts them on its home island
    field :at, {:array, :float}
    # %{"slots" => [[item, count] | []]}
    field :bag, :map, default: %{}
    # marbles, not in the bag (`Sosh.Players.deposit/2`)
    field :wallet, :integer, default: 0

    # recipes in progress: %{name => %{"step" => n, "at" => unix seconds}}
    field :crafting, :map, default: %{}
    # station kinds in range right now, set by the universe's sim
    field :stations, {:array, :string}, default: []

    # in the wilderness (`Sosh.Wilderness`), where they fell from and the
    # bag they had: %{"from" => [gx, gy], "at" => [x, y, z] | nil, "bag" => slots}
    field :wild, :map

    # golems between two universes with them, as JSON (`Sosh.Sim.keeper/4`)
    field :golems, {:array, :string}, default: []

    timestamps(type: :utc_datetime)
  end
end
