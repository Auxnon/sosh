defmodule Sosh.LandTest do
  use SoshWeb.ChannelCase, async: false
  import Ecto.Query, only: [from: 2]
  alias Sosh.{Repo, Sim, UniverseRecord, Universes}

  setup do
    Sim.stop_all()
    on_exit(&Sim.stop_all/0)
  end

  defp old(u), do: from(r in UniverseRecord, where: r.gx == ^elem(u, 0) and r.gy == ^elem(u, 1))

  defp surface(u), do: for(x <- -20..20, y <- -20..20, z <- -12..9, do: Sim.block(u, {x, y, z}))

  test "land nobody touched is grown again the newer way; what's been built on stays" do
    [a, b] = for gx <- [70, 80], do: {gx, 3}

    for u <- [a, b] do
      assert Universes.create(u, "land", 11).land == Universes.land()
      Repo.update_all(old(u), set: [land: 1])
    end

    # someone's put a block down in b
    {:ok, _} = Sim.ensure(a)
    assert Universes.get(a).land == Universes.land()

    Sosh.World.store(b, [{{0, 0, 0}, :binary.copy(<<4>>, 4096)}])
    {:ok, _} = Sim.ensure(b)
    assert Universes.get(b).land == 1
    before = surface(b)
    Sim.stop(b)
    {:ok, _} = Sim.ensure(b)
    assert surface(b) == before

    # until it's asked for
    Universes.regrow!(b)
    assert Universes.get(b).land == Universes.land()
    assert surface(b) != before
  end
end
