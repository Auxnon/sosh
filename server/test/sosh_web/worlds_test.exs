defmodule Sosh.WorldsTest do
  # starts universes: not async
  use SoshWeb.ConnCase

  alias Sosh.{Accounts, Players, RateLimit, Servers, Sim, Universes}

  setup do
    Players.reset()
    RateLimit.reset()
    Sim.stop_all()
    Servers.seed()
    on_exit(&Sim.stop_all/0)
  end

  defp someone(handle) do
    {:ok, u} = Accounts.register(%{"email" => "#{handle}@example.com", "handle" => handle, "password" => "a long passphrase"})
    u
  end

  defp make(u, attrs) do
    build_conn()
    |> put_req_header("authorization", "Bearer " <> Accounts.new_session(u))
    |> post("/api/servers", attrs)
  end

  test "a world of your own is on the grid, beside one that's there, and yours" do
    ada = someone("ada")
    before = MapSet.new(Universes.list())

    assert %{"server" => %{"id" => id, "name" => "Ada's rest", "universe" => [x, y], "policy" => "friends"}} =
             ada |> make(%{name: " Ada's rest ", policy: "friends", kind: "land"}) |> json_response(200)

    refute {x, y} in before
    assert Enum.any?(Universes.neighbours({x, y}), fn {_, n} -> n in before end)
    assert Universes.get({x, y}).kind == "land"
    assert Sim.running?({x, y})
    assert Servers.role(Servers.get(id), ada.id) == "owner"
    assert %{status: "member", role: "owner"} = Enum.find(Servers.list(ada), &(&1.id == id))

    # the way there is open from next door
    {_, n} = Enum.find(Universes.neighbours({x, y}), fn {_, n} -> n in before end)
    assert Enum.zip(Keyword.values(Universes.neighbours(n)), Universes.open(n)) |> Enum.member?({{x, y}, true})
  end

  test "names are checked, and there's a limit" do
    ada = someone("ada")
    assert %{"errors" => %{"name" => _}} = ada |> make(%{name: "x", policy: "open"}) |> json_response(422)
    spots = for i <- 1..3, do: ada |> make(%{name: "world #{i}", policy: "open"}) |> json_response(200) |> get_in(["server", "universe"])
    assert length(Enum.uniq(spots)) == 3
    assert %{"error" => "too_many_worlds"} = ada |> make(%{name: "one more", policy: "open"}) |> json_response(409)
  end

  test "flying in joins you where you'd be let straight in, and only there" do
    [ada, bob] = Enum.map(["ada", "bob"], &someone/1)
    {:ok, open} = Servers.create(ada, %{"name" => "open one", "policy" => "open"})
    {:ok, shut} = Servers.create(ada, %{"name" => "shut one", "policy" => "approval"})

    assert Servers.land({open.gx, open.gy}, bob.id)
    assert Servers.role(open, bob.id) == "member"

    refute Servers.land({shut.gx, shut.gy}, bob.id)
    # nor does it ask on their behalf
    assert Servers.membership(shut.id, bob.id) == nil

    :ok = Servers.ban(ada, open.id, "bob")
    refute Servers.land({open.gx, open.gy}, bob.id)
  end
end
