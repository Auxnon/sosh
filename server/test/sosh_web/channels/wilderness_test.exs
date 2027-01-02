defmodule SoshWeb.WildernessTest do
  use SoshWeb.ChannelCase

  alias Sosh.{Lobby, Players, Sim, Universe, Universes, Wilderness}

  # `name` at (x, y, z) in universe `u`: {room socket, actions socket}
  defp enter(name, u, at \\ nil) do
    key = Universes.key(u)
    {:ok, socket} = connect(SoshWeb.UserSocket, %{})
    if Players.get(name).universe != u, do: Players.move(name, u)
    {:ok, _, room} = subscribe_and_join(socket, SoshWeb.RoomChannel, "room:#{key}", %{"name" => name})
    {:ok, reply, actions} = subscribe_and_join(socket, SoshWeb.ActionChannel, "actions:#{key}", %{"name" => name})
    if at, do: Lobby.update(room.assigns.user_id, %{at: at, t: Lobby.now()})
    {room, actions, reply}
  end

  defp go({room, actions, _}) do
    Process.unlink(room.channel_pid)
    Process.unlink(actions.channel_pid)
    close(actions)
    close(room)
  end

  # Somewhere in (1, 0) with nothing under it.
  defp gap do
    {:ok, _} = Sim.ensure({1, 0})

    Enum.find_value(-40..40, fn x ->
      at = {x, 40, 0}
      if Enum.all?(-32..8, &(Sim.block({1, 0}, {x, 40, &1}) in [0, nil])), do: Tuple.to_list(at)
    end)
  end

  defp fall(name) do
    at = gap()
    s = enter(name, {1, 0}, at)
    ref = push(elem(s, 1), "fall_action", %{"at" => at, "from" => at})
    assert_reply ref, :ok, %{universe: [gx, gy]}
    go(s)
    {gx, gy}
  end

  test "falling needs nothing underneath, and no sea" do
    {_, actions, _} = enter("ada", {0, 0})
    ref = push(actions, "fall_action", %{"at" => [40, 40, 0]})
    assert_reply ref, :error, %{reason: "sea_below"}

    {room, actions, _} = enter("ada", {1, 0})
    [x, y, z] = Lobby.get(room.assigns.user_id).at
    ref = push(actions, "fall_action", %{"at" => [x, y, z]})
    assert_reply ref, :error, %{reason: "on_the_ground"}
    # nor can they say they're somewhere they aren't
    [gx, gy, gz] = gap()
    Lobby.update(room.assigns.user_id, %{at: [gx + 20, gy - 20, gz]})
    ref = push(actions, "fall_action", %{"at" => [gx, gy, gz]})
    assert_reply ref, :error, %{reason: "out_of_reach"}
    assert Players.get("ada").universe == {1, 0}
  end

  test "landing in a forest, and going home on the balloon with everything" do
    wild = fall("ada")
    assert Universes.wild?(wild)
    assert Players.get("ada").universe == wild
    {room, actions, snap} = enter("ada", wild)
    assert snap.kind == "wild"
    assert snap.wild.due_ms == 360_000
    assert [%{hp: 100}] = snap.wild.health
    assert snap.ships == [] and snap.cows == []
    assert snap.open == [false, false, false, false]
    assert [_, _, 1.0] = Lobby.get(room.assigns.user_id).at
    [x, y, z] = snap.wild.balloon

    # its land is there to be had, round them and no further
    ref = push(actions, "get_chunks", %{"keys" => [[1, 1, 0], [90, 0, 0]]})
    assert_reply ref, :ok, %{chunks: [%{key: [1, 1, 0]}]}

    {:ok, bag} = Players.update_bag("ada", &Universe.bag_give(&1, "fang", 4))

    # what's found stays found till it's out
    assert Sosh.Me.wallet(actions.assigns.account, {:deposit, 0}) == {:error, :in_the_wilderness}

    Lobby.update(room.assigns.user_id, %{at: [x + 40, y, z]})
    ref = push(actions, "escape_action", %{})
    assert_reply ref, :error, %{reason: "too_far_from_the_balloon"}
    Lobby.update(room.assigns.user_id, %{at: [x, y, z]})
    ref = push(actions, "escape_action", %{})
    assert_reply ref, :ok, %{universe: [1, 0]}
    p = Players.get("ada")
    assert p.universe == {1, 0} and p.bag == bag and p.wild == nil
  end

  test "dying costs what was found, but not the first slots" do
    before = Players.bag("ada")
    wild = fall("ada")
    {room, actions, _} = enter("ada", wild)
    user = room.assigns.user_id
    {:ok, _} = Players.update_bag("ada", &Universe.bag_give(&1, "hide", 4))
    {:ok, _} = Players.update_bag("ada", &Universe.bag_give(&1, "fang", 2))
    fang = Enum.find_index(Players.bag("ada"), &match?({"fang", 2}, &1))
    {:ok, _} = Players.change_bag("ada", &Universe.bag_arrange(&1, fang, 0))
    assert fang >= 3

    # nobody lasts long once the great beast is here
    now = System.os_time(:millisecond)
    Enum.each([0, 360_100], &Sim.tick(wild, now + &1))
    assert_broadcast "beast", %{due_ms: nil}

    Enum.find(1..600, fn k ->
      Sim.tick(wild, now + 360_100 + k * 100)
      Players.get("ada").wild == nil
    end)

    assert_broadcast "health", %{user_id: ^user, hurt: true}
    assert_broadcast "fell", %{user_id: ^user, name: "ada", to: [1, 0], lost: lost}
    assert ["hide", 4] in lost
    p = Players.get("ada")
    assert p.universe == {1, 0}
    assert {"fang", 2} in p.bag
    refute Enum.any?(p.bag, &match?({"hide", _}, &1))
    for {i, n} <- before, do: assert({i, n} in p.bag)

    ref = push(actions, "escape_action", %{})
    assert_reply ref, :error, _
  end

  test "a golem that follows comes along, both ways" do
    {room, actions, _} = enter("ada", {1, 0})
    [x, y, z] = Enum.map(Lobby.get(room.assigns.user_id).at, &round/1)
    {:ok, _} = Players.update_bag("ada", &Universe.bag_give(&1, "golem_stone", 1))
    ref = push(actions, "place_action", %{"position" => [x, y, z], "item" => "golem_stone"})
    assert_reply ref, :ok, _
    assert [%{golem: "golem_stone", owner: "ada"}] = Sim.snapshot({1, 0}).helpers

    at = gap()
    Lobby.update(room.assigns.user_id, %{at: at, t: Lobby.now()})
    ref = push(actions, "fall_action", %{"at" => at, "from" => at})
    assert_reply ref, :ok, %{universe: [gx, gy]}
    wild = {gx, gy}

    # there before the old universe has noticed they've gone, as a client is
    there = enter("ada", wild)
    golems = fn u -> for %{golem: g} <- Sim.snapshot(u).helpers, do: g end
    assert golems.(wild) == []
    go({room, actions, nil})
    assert golems.({1, 0}) == []
    assert golems.(wild) == ["golem_stone"]
    assert Players.get("ada").golems == []

    # and home, the old universe let go of first
    {wroom, wactions, snap} = there
    Lobby.update(wroom.assigns.user_id, %{at: snap.wild.balloon})
    ref = push(wactions, "escape_action", %{})
    assert_reply ref, :ok, %{universe: [1, 0]}
    go(there)
    assert [_] = Players.get("ada").golems
    enter("ada", {1, 0})
    assert golems.({1, 0}) == ["golem_stone"]
    assert Players.get("ada").golems == []
  end

  test "striking and eating" do
    wild = fall("ada")
    {_, actions, _} = enter("ada", wild)
    ref = push(actions, "strike_action", %{"foe" => 9999})
    assert_reply ref, :error, %{reason: "nothing_there"}
    ref = push(actions, "catch_action", %{"foe" => 9999})
    assert_reply ref, :error, %{reason: "nothing_there"}
    ref = push(actions, "eat_action", %{"item" => "wood"})
    assert_reply ref, :error, %{reason: "not_food"}
    ref = push(actions, "eat_action", %{"item" => "carrot"})
    assert_reply ref, :error, %{reason: "not_hungry"}
  end

  test "falling soon after someone from the same place lands with them" do
    Wilderness.rig([0.9, 0.9])
    a = fall("ada")
    assert fall("bob") == a
  end

  test "one in ten lands among strangers" do
    Wilderness.rig([0.9, 0.9])
    a = fall("ada")
    _here = enter("ada", a)
    # from elsewhere, or too long after
    :sys.replace_state(Wilderness, &%{&1 | recent: %{}})
    Wilderness.rig([0.05])
    assert fall("bob") == a
    :sys.replace_state(Wilderness, &%{&1 | recent: %{}})
    Wilderness.rig([0.5, 0.9])
    assert fall("eve") != a
  end

  test "an empty one stands a day, then is gone half the time" do
    Wilderness.rig([0.9, 0.9])
    a = fall("ada")
    {:ok, _, _, _} = Players.leave_wild("ada", :alive)
    settled = fn -> :sys.replace_state(Wilderness, &%{&1 | recent: %{}}) end
    day = 24 * 60 * 60 * 1000
    settled.()
    Wilderness.emptied(a)
    :sys.get_state(Wilderness)
    # (the registry takes a moment to notice)
    assert Enum.any?(1..100, fn _ -> not Sim.running?(a) or Process.sleep(5) == nil end)
    # not before its day is up, and then only one time in two
    Wilderness.rig([0.7])
    Wilderness.sweep(Lobby.now() + day - 60_000)
    assert Universes.exists?(a)
    Wilderness.sweep(Lobby.now() + day + 1000)
    assert Universes.exists?(a)
    Wilderness.rig([0.9, 0.1])
    assert fall("bob") == a

    # bob's gone when it goes: he never got out
    {:ok, _} = Players.update_bag("bob", &Universe.bag_give(&1, "hide", 4))
    settled.()
    Wilderness.emptied(a)
    Wilderness.rig([0.3])
    Wilderness.sweep(Lobby.now() + day + 1000)
    refute Universes.exists?(a)
    refute Sim.running?(a)
    assert Wilderness.still_in("bob") == nil
    p = Players.get("bob")
    assert p.universe == {1, 0}
    refute Enum.any?(p.bag, &match?({"hide", _}, &1))
  end

  test "coming back to it after a drop, and it isn't saved but for changes" do
    wild = fall("ada")
    s = {_, actions, _} = enter("ada", wild)
    Process.unlink(actions.channel_pid)
    go(s)
    assert Wilderness.still_in("ada") == wild
    :ok = Sim.save(wild)
    Sim.stop(wild)
    {_, _, snap} = enter("ada", wild)
    assert snap.kind == "wild"
    assert Sosh.Maps.get(wild) == nil
  end
end
