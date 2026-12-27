defmodule Sosh.Universes do
  @moduledoc """
  The grid of universes. Each is a cell `{gx, gy}` of the grid (+x east,
  +y north) with its own Rust universe run by a `Sosh.Sim`. Flying off one
  side of a universe crosses into its neighbour on that side, if the grid
  has one there; if not, that side is closed.

  Which universes exist lives in Postgres (`Sosh.UniverseRecord`). A fresh
  database gets universe (0, 0), the plaza over the sea, and (1, 0) east of
  it, islands over wild land. `create/3` adds more.

  Far east of anywhere (`wild?/1`) are the wildernesses: universes of kind
  `"wild"`, apart from the grid, that come and go (`Sosh.Wilderness`).
  """
  import Ecto.Query, only: [from: 2]
  require Logger

  alias Sosh.{Repo, Sim, UniverseRecord}

  @sides [east: {1, 0}, west: {-1, 0}, north: {0, 1}, south: {0, -1}]
  @kinds ~w(sea land wild)
  @defaults [{{0, 0}, "sea"}, {{1, 0}, "land"}]

  def kinds, do: @kinds

  def get({gx, gy}), do: Repo.get_by(UniverseRecord, gx: gx, gy: gy)

  @wild 1_000_000

  @doc "Is `u` a wilderness, off the grid?"
  def wild?({gx, _}), do: gx >= @wild

  @doc "Somewhere for a new wilderness; it may be taken."
  def wild_spot, do: {@wild + :rand.uniform(1_000_000_000), 0}

  def exists?(u), do: get(u) != nil

  def list, do: Enum.map(Repo.all(UniverseRecord), &{&1.gx, &1.gy})

  @doc "Every universe and when it was last saved."
  def saved, do: Enum.map(Repo.all(UniverseRecord), &{{&1.gx, &1.gy}, &1.updated_at})

  @doc """
  Add universe `u` to the grid (a no-op if it's there). Neighbours that are
  running open the side facing it.
  """
  def create({gx, gy} = u, kind \\ "sea", seed \\ nil) when kind in @kinds do
    seed = seed || new_seed()

    Repo.insert!(%UniverseRecord{gx: gx, gy: gy, kind: kind, seed: seed},
      on_conflict: :nothing,
      conflict_target: [:gx, :gy]
    )

    for {_, n} <- neighbours(u), do: Sim.reopen(n)
    get(u)
  end

  def new_seed, do: :rand.uniform(4_611_686_018_427_387_903)

  @doc "The universe on `side` (:east, :west, :north or :south) of `u`."
  def beside({gx, gy}, side) do
    {dx, dy} = Keyword.fetch!(@sides, side)
    {gx + dx, gy + dy}
  end

  def neighbours(u), do: for({side, _} <- @sides, do: {side, beside(u, side)})

  @land 2
  @doc """
  How new universes' land is grown: 1 is round grassy islands
  (`terrain.rs`), 2 terraces, streams and woods (`isles.rs`). One people
  have built in stays as it was, as only the chunks they changed are saved
  and the rest is grown again each time.
  """
  def land, do: @land

  @doc """
  Note that `u` starts over on the newest land: its saved state and map go.
  For a universe nobody has touched (`Sosh.Sim` sees to those as it starts).
  """
  def regrown({gx, gy}) do
    Repo.update_all(
      from(r in UniverseRecord, where: r.gx == ^gx and r.gy == ^gy),
      set: [land: @land, state: nil, map: nil, map_at: nil]
    )

    :ok
  end

  @doc """
  Grow `u` again on the newest land, by hand, from a console. Everything in
  it goes for good: what's built, planted, stored in chests and flown there.
  People and their bags are untouched. Back up first.
  """
  def regrow!({gx, gy} = u) do
    if wild?(u), do: raise(ArgumentError, "a wilderness isn't regrown")
    Sim.stop(u)
    Repo.delete_all(from(c in Sosh.Chunk, where: c.gx == ^gx and c.gy == ^gy))
    regrown(u)
    Sim.ensure(u)
  end

  @doc "Which sides of `u` have a neighbour: `[east, west, north, south]`."
  def open(u), do: for({_, n} <- neighbours(u), do: not wild?(u) and exists?(n))

  def opposite(:east), do: :west
  def opposite(:west), do: :east
  def opposite(:north), do: :south
  def opposite(:south), do: :north

  def side(name) when is_binary(name),
    do: Enum.find(Keyword.keys(@sides), &(to_string(&1) == name))

  @doc ~S|The `"gx,gy"` in a universe's channel topics.|
  def key({gx, gy}), do: "#{gx},#{gy}"

  def parse(key) when is_binary(key) do
    with [a, b] <- String.split(key, ","),
         {gx, ""} <- Integer.parse(a),
         {gy, ""} <- Integer.parse(b) do
      {:ok, {gx, gy}}
    else
      _ -> :error
    end
  end

  @doc """
  Make sure the grid has its first universes and start every universe, so
  idle ones run their ambient systems.
  """
  def boot do
    if Application.get_env(:sosh, __MODULE__, [])[:boot] != false do
      if Enum.all?(list(), &wild?/1), do: Enum.each(@defaults, fn {u, kind} -> create(u, kind) end)
      # the ten seeded servers, each a universe
      Sosh.Servers.seed()
      us = Enum.reject(list(), &wild?/1)
      Enum.each(us, &Sim.ensure/1)
      Logger.info("universes: #{length(us)} running")
    end

    :ok
  end
end
