defmodule Sosh.UniverseRecord do
  @moduledoc """
  A universe of the grid: where it is, what lies below its islands, the
  seed they grow from and its saved state. See `Sosh.Universes`.
  """
  use Ecto.Schema

  @primary_key false
  schema "universes" do
    field :gx, :integer, primary_key: true
    field :gy, :integer, primary_key: true
    field :kind, :string, default: "sea"
    field :seed, :integer
    # which way its land is grown from the seed (`Sosh.Universes.land/0`)
    field :land, :integer, default: 2
    # Sosh.Universe.save/2's JSON: crops, furniture, ships, the world tick
    field :state, :binary
    # its map, a PNG (Sosh.Maps), and when it was drawn
    field :map, :binary
    field :map_at, :utc_datetime

    timestamps(type: :utc_datetime)
  end
end
