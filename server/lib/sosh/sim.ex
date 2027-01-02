defmodule Sosh.Sim do
  @moduledoc """
  Runs one universe of the grid (`Sosh.Universes`) in a `Sosh.Universe`
  (Rust): its blocks, crops, cows and sheep, furniture (and blueprints
  left from before recipes), crafting, airships, helpers and what everyone
  holds. One process per universe, registered
  under `{gx, gy}`; every call names the universe.

  **Awake and asleep.** While anyone is in the universe it ticks every
  `tick_ms` with the players' positions as `Sosh.Lobby` predicts them, and
  broadcasts what changed on `actions:gx,gy`. Once it has been empty for
  `sleep_after_ms` it saves and sleeps: only ambient systems run, every
  `idle_ms` (empty ships fly home, helpers and cows go home). Growth doesn't
  run at all while asleep; the first tick after waking catches up on every
  world tick slept through.

  **Frames.** Cells are in the world or on an airship: `on` is 0 for the
  world, else the ship's id, and the cell is in that ship's own frame (it
  turns and flies with it). Players on a ship report where on it they
  stand (`Sosh.Lobby.frame/2`).

  Broadcasts:

    * `helper` a golem woke or changed `%{id, name, x, y, z, heading, golem,
      owner, hp, max, follow, slots}`; `helper_gone` `%{id, fell}`
    * `cows`, `sheep`, `helpers` `%{rows: [[id, x, y, z, heading]]}` - what moved
    * `wool` `%{id, woolly}` - a sheep was shorn, or its wool grew back
    * `ships` `%{rows: [[id, x, y, z, heading, vx, vy, vz, spin]]}` - ships
      that moved, and how fast they're going (spin: radians a second)
    * `ship` - a ship arrived or changed pilots: `%{id, x, y, z, heading, v,
      pilot, blocks: [[x, y, z, block]]}`, blocks in its frame
    * `ship_block` `%{ship, position, block}` - a block of a ship's changed
    * `moo` `%{ids: [id]}` - cows that were just shoved or lifted
    * `crop` `%{position, stage}` - a crop grew (3 is ripe; nil: gone)
    * `block_changed` `%{position, block, block_type}`
    * `carry` `%{user_id, block, cow, furniture, player, pinned}` - what
      someone holds now, and whether it pins them (too heavy alone)
    * `encumbered` `%{user_id, pinned, on, at}` - someone is stuck where
      they stand (`on`, `at` their feet in that frame) under furniture too
      heavy for them alone, or free again (`pinned` false, `on` and `at`
      nil). Their moves aren't taken meanwhile (`Sosh.Lobby.move/2`)
    * `furniture` - a piece changed: `%{id, kind, on, origin, rot, lifted,
      carriers, helpers, slots, sign}` (`sign` nil, or what a sign says:
      `Sosh.Signs`); `furniture_gone` `%{id}`
    * `site` - an old blueprint arrived (by airship): `%{id, kind, on,
      origin, rot, have, need: []}`; `site_gone` `%{id}`, broken
    * `travel` `%{ship, users, to: [gx, gy]}` - a ship flew into the
      neighbouring universe with them aboard: it's gone from here (with
      everything on it), and they're in that one now

  In a wilderness (kind `"wild"`, see `Sosh.Wilderness`; the snapshot's
  `wild` has its animals, everyone's health, when the beast is due and
  where the balloon home is) also:

    * `foes` `%{rows: [[id, x, y, z, heading]]}` - animals that moved
    * `foe` `%{id, kind, x, y, z, heading, hp, max}` - one appeared or was hurt
    * `foe_strike` `%{id}` - one draws back; the blow lands a moment later
    * `foe_gone` `%{id, dead}`
    * `health` `%{user_id, hp, hurt}` - someone was hurt, or mended
    * `beast` `%{due_ms}` - the great beast is due in so long; nil: it's here
    * `fell` `%{user_id, name, to: [gx, gy], lost: [[item, count]]}` - someone
      died: they're back in universe `to` without what they found

  Bags belong to `Sosh.Players`; calls that change one take the player's
  name, save the new bag and reply with it as JSON wants it.

  **Stations.** Each tick the universe works out which station kinds
  each player is in reach of; when that changes it's recorded on the
  player (`Sosh.Players.set_stations/3`, which tells their clients), and
  again on the first tick after they (re)join, so a player back from a
  moment away has the right ones. Crafting goes by that record.

  What the universe keeps (`Sosh.Universe.save/2`, plus its changed chunks
  through `Sosh.World`) is saved on going to sleep, every `save_ms` while
  awake and on shutdown. Cows and sheep aren't kept: they respawn on every
  start.
  """
  use GenServer
  require Logger

  import Ecto.Query, only: [from: 2]

  alias Sosh.{Crop, Lobby, Maps, Players, Repo, Universe, UniverseRecord, Universes, World}

  @ripe 3

  def ripe, do: @ripe

  def child_spec(u), do: %{id: {__MODULE__, u}, start: {__MODULE__, :start_link, [u]}}

  def start_link(u), do: GenServer.start_link(__MODULE__, u, name: via(u))

  defp via(u), do: {:via, Registry, {Sosh.Sims, u}}

  defp call(u, msg), do: GenServer.call(via(u), msg)

  @doc "Start universe `u`'s process if it isn't running. `{:ok, pid}`."
  def ensure(u) do
    case Registry.lookup(Sosh.Sims, u) do
      [{pid, _}] ->
        {:ok, pid}

      [] ->
        if Universes.exists?(u) do
          case DynamicSupervisor.start_child(Sosh.SimSup, {__MODULE__, u}) do
            {:error, {:already_started, pid}} -> {:ok, pid}
            other -> other
          end
        else
          {:error, :no_such_universe}
        end
    end
  end

  def running?(u), do: Registry.lookup(Sosh.Sims, u) != []

  @doc "Stop every universe. For tests."
  def stop_all do
    for {_, pid, _, _} <- DynamicSupervisor.which_children(Sosh.SimSup),
        do: DynamicSupervisor.terminate_child(Sosh.SimSup, pid)

    # the registry forgets them a moment after they exit
    unregistered(100)
  end

  defp unregistered(0), do: :ok

  defp unregistered(n) do
    if Registry.count(Sosh.Sims) > 0 do
      Process.sleep(5)
      unregistered(n - 1)
    else
      :ok
    end
  end

  @doc "Stop universe `u`'s process, if it's running."
  def stop(u) do
    case Registry.lookup(Sosh.Sims, u) do
      [{pid, _}] ->
        done = DynamicSupervisor.terminate_child(Sosh.SimSup, pid)
        forgotten(u, pid)
        done

      [] ->
        :ok
    end
  end

  # The registry drops a dead process a moment after it's gone; until then
  # `ensure/1` would answer with it.
  defp forgotten(u, pid) do
    if match?([{^pid, _}], Registry.lookup(Sosh.Sims, u)) do
      Process.sleep(1)
      forgotten(u, pid)
    end
  end

  @doc "The grid changed around `u`: recheck which sides are open."
  def reopen(u), do: if(running?(u), do: GenServer.cast(via(u), :reopen), else: :ok)

  @doc """
  Everything a newcomer needs: cows, crops, who holds what, furniture,
  blueprints, ships, helpers, which sides are open, and what lies below.
  """
  def snapshot(u), do: call(u, :snapshot)

  @doc """
  Where `user` stands on arriving: aboard the ship they flew in on, at `at`
  if that's ground, or home. `{{x, y, z}, nil | {ship, {x, y, z}}}`: world
  feet, and the ship and where on it if they're aboard.
  """
  def spawn(u, user, at), do: call(u, {:spawn, user, at})

  @doc "`user`'s feet in the world, where `Sosh.Lobby` predicts them. `{:ok, {x, y, z}}`."
  def feet(u, user), do: call(u, {:feet, user})

  @doc "Is cell `pos` of frame `on` within `reach` of `user`? `:ok` or `{:error, reason}`."
  def reach(u, user, on, pos, reach), do: call(u, {:reach, user, on, pos, reach})

  @doc "Chunks run-length encoded, as `%{key, rle}`; keys outside the universe are skipped."
  def chunks(u, keys), do: call(u, {:chunks, keys})

  def block(u, pos), do: block(u, 0, pos)
  def block(u, on, pos), do: call(u, {:block, on, pos})

  def crop(u, pos), do: call(u, {:crop, pos})

  @doc "Plant a carrot in the air cell `pos`, over grass (tilled) or dirt."
  def plant(u, pos), do: call(u, {:plant, pos})

  @doc "Pick the ripe crop at `pos` into `name`'s bag. `{:ok, bag}`."
  def harvest(u, name, pos), do: call(u, {:bag, name, :harvest, [pos]})

  @doc "Dig the block at `pos` of frame `on` into the bag, breaking furniture or taking scaffolding down."
  def dig(u, user, name, on, pos), do: call(u, {:bag, name, :dig, [user, on, pos]})

  @doc "Place one `item` from the bag at `pos` of frame `on`, turned `rot`."
  def place(u, name, on, pos, item, rot), do: call(u, {:bag, name, :place, [on, pos, item, rot]})

  @doc """
  `user` (named `name`) does recipe step `step` with `stroke` drawn (points
  0..1 each way), at the stations recorded for them (`Sosh.Players.stations/1`).
  Heavy furniture finishes as `how` says: nil, `{:place, on, pos, rot}`
  (built at cell `pos` of frame `on`) or `:carry` (in their arms, where they
  stand). `{:ok, %{step, item, n, score, how, furniture}, bag}`.
  """
  def craft(u, user, name, step, stroke, how),
    do: call(u, {:craft, user, name, step, stroke, how})

  @doc """
  `user` breaks furniture `target` (in reach and empty, or theirs in their
  arms), an old blueprint `target`, or (nil) what they hold. Three quarters
  of its raw materials come back (a blueprint: all put in it), into the bag
  or a sack at their feet. `{:ok, %{returned, sack}, bag}`.
  """
  def break_apart(u, user, name, target), do: call(u, {:break, user, name, target})

  @doc """
  `user` puts `what` on the blank canvas `furniture`, within reach, for
  good: `{:picture, medium id}`, or `{:live, user id}`, who it then shows
  whenever they're in a call with whoever's looking. `:ok`.
  """
  def paint(u, user, furniture, {what, id}) when what in [:picture, :live],
    do: call(u, {:paint, user, furniture, id, what == :live})

  @doc "`user` shears sheep `id` into the bag. `{:ok, wool, bag}`."
  def shear(u, user, name, id), do: call(u, {:shear, user, name, id})

  def stash(u, name, at, id, slot), do: call(u, {:bag, name, :stash, [at, id], [slot]})

  def take(u, name, at, id, slot), do: call(u, {:bag, name, :take, [at, id, slot]})

  @doc """
  `user` standing at `at` picks up `{:cell, on, pos}` (a carryable block, or
  the furniture there), `{:furniture, id}` or `{:cow, id}`. `{:ok, how, bag}`,
  `how` being `:block`, `:cow`, `:lifted`, `:gripped` (waiting for a second
  carrier) or `:pocketed` (packed into the bag).
  """
  def pick_up(u, user, name, what, at), do: call(u, {:pick_up, user, name, what, at})

  @doc """
  `user` (named `name`) goes through door `id`: a hyperdoor into its pocket
  room, or a room's way out. `{:ok, %{on, at, heading}}`, where they land.
  """
  def use_door(u, user, name, id), do: call(u, {:door, user, name, id})

  @doc """
  Set bag slot `slot` down whole at cell `pos` of frame `on` (falling to
  whatever's under it): a bag of marbles as itself, anything else in a
  sack. `{:ok, bag}`.
  """
  def drop(u, name, on, pos, slot), do: call(u, {:bag, name, :drop_stack, [on, pos], [slot]})

  @doc "The same, at `user`'s feet."
  def drop_here(u, user, name, slot), do: call(u, {:drop_here, user, name, slot})

  @doc "`user`, carried by someone, wiggles. `{:ok, true}` once they're free."
  def wiggle(u, user), do: call(u, {:wiggle, user})

  @doc "`user` puts down what they hold at `pos` of frame `on`, turned `rot`."
  def put_down(u, user, on, pos, rot \\ 0), do: call(u, {:put_down, user, on, pos, rot})

  @doc "`user` left: set down what they held, leave any helm."
  def release(u, user), do: call(u, {:release, user})

  @doc """
  `user` takes the helm they stand at, or lets go of the one they hold.
  `{:ok, ship_id}` taking it, `{:ok, nil}` letting go.
  """
  def helm(u, user), do: call(u, {:helm, user})

  @doc "The pilot asks for `{thrust, turn, lift}`, each -1..1."
  def steer(u, user, helm), do: call(u, {:steer, user, helm})

  @doc "Is `user` falling out of the universe at `at` (about where they are)? `:ok` or `{:error, reason}`."
  def falling(u, user, at), do: call(u, {:falling, user, at})

  @doc "Is `user` close enough to the wilderness's balloon home to leave? `:ok` or `{:error, reason}`."
  def by_balloon(u, user), do: call(u, {:by_balloon, user})

  @doc """
  `user` hits the wilderness's animal `id` with the best weapon in their
  bag. `{:ok, %{damage, hp, loot}, bag}`, `loot` nil unless that killed it.
  """
  def strike(u, user, name, id), do: call(u, {:strike, user, name, id})

  @doc "`user` catches the wilderness's frog `id`: `{:ok, bag}`."
  def catch_frog(u, user, name, id), do: call(u, {:catch_frog, user, name, id})

  @doc "`user` eats an `item`: `{:ok, health, bag}`."
  def eat(u, user, name, item), do: call(u, {:bag, name, :eat, [user, item]})

  def call_helper(u, user, id), do: call(u, {:call_helper, user, id})

  @doc """
  `user` is the player `name`, standing at `at`: their golems here follow
  them, and any that were on their way with them (`Sosh.Players`) arrive.
  """
  def keeper(u, user, name, at), do: call(u, {:keeper, user, name, at})

  @doc "`name` tells their golem `id` to follow (true) or wait."
  def bid_golem(u, user, name, id, follow), do: call(u, {:bid_golem, user, name, id, follow})

  @doc "`name` packs their golem `id`, whole and empty, into the bag: `{:ok, bag}`."
  def pack_golem(u, user, name, id), do: call(u, {:pack_golem, user, name, id})

  @doc "Advance to `now_ms` and broadcast, as a timer tick does. For tests."
  def tick(u, now_ms), do: call(u, {:tick, now_ms})

  @doc "Run the ambient systems as an idle tick does. For tests."
  def ambient(u, now_ms), do: call(u, {:ambient, now_ms})

  @doc "Save now."
  def save(u), do: call(u, :save)

  @doc "Draw the universe's map now and keep it (`Sosh.Maps`): `{:ok, {png, drawn_at}}`."
  def map(u), do: call(u, :map)

  @doc "Start over from the database: terrain, state, fresh cows and sheep (`cows:`, `sheep:`). For tests."
  def reset(u, opts \\ []), do: call(u, {:reset, opts})

  # -- server

  @impl true
  def init(u) do
    # so terminate/2 runs (and saves) on a normal shutdown
    Process.flag(:trap_exit, true)
    config = Application.get_env(:sosh, __MODULE__, [])

    state = %{
      u: u,
      uni: nil,
      kind: "sea",
      tick_ms: config[:tick_ms],
      stage_ms: config[:stage_ms] || 60_000,
      cows: config[:cows] || 0,
      sheep: config[:sheep] || 0,
      idle_ms: config[:idle_ms] || 2_000,
      sleep_after_ms: config[:sleep_after_ms] || 10_000,
      save_ms: config[:save_ms],
      empty_since: nil,
      last_ambient: 0,
      last_save: now_ms(),
      # who (re)joined since the last tick: their stations are recorded
      # on the next one whether they changed or not
      fresh: MapSet.new()
    }

    state = build(state)
    schedule(state)
    {:ok, state}
  end

  @impl true
  def handle_call(msg, _from, state) do
    # anything that changes the universe wakes it first, catching up on
    # the world ticks it slept through
    if wakes?(msg), do: Universe.wake(state.uni, now_ms())
    {reply, state} = act(msg, state)
    {:reply, reply, state}
  end

  @lookups [:falling, :by_balloon, :spawn, :chunks, :block, :crop, :ambient, :reset, :feet, :reach, :map]
  defp wakes?(msg) when is_tuple(msg), do: elem(msg, 0) not in @lookups
  defp wakes?(_), do: false

  defp act(:snapshot, state) do
    {gx, gy} = state.u
    snap = Universe.snapshot(state.uni)

    snap =
      Map.merge(snap, %{
        cows: Enum.map(snap.cows, &row/1),
        furniture: Enum.map(snap.furniture, &Sosh.Signs.dress/1),
        universe: [gx, gy],
        kind: state.kind
      })

    {snap, state}
  end

  defp act({:spawn, user, at}, state),
    do: {Universe.spawn(state.uni, user, floats(at)), %{state | fresh: MapSet.put(state.fresh, user)}}

  defp act({:chunks, keys}, state) do
    chunks =
      for {_, _, _} = key <- keys, rle = Universe.rle(state.uni, key), rle != nil do
        %{key: Tuple.to_list(key), rle: rle}
      end

    {chunks, state}
  end

  defp act({:block, on, pos}, state),
    do: {Universe.block(state.uni, on, pos), state}

  defp act({:feet, user}, state), do: {feet_of(state, user), state}

  defp act({:reach, user, on, {x, y, z}, reach}, state) do
    result =
      with {:ok, {px, py, pz}} <- feet_of(state, user),
           {cx, cy, cz} <- Universe.world_of(state.uni, on, {x * 1.0, y * 1.0, z + 0.5}) do
        {dx, dy, dz} = {cx - px, cy - py, cz - pz}
        if dx * dx + dy * dy + dz * dz <= reach * reach, do: :ok, else: {:error, "out_of_reach"}
      else
        nil -> {:error, "no_such_ship"}
        error -> error
      end

    {result, state}
  end

  defp act({:crop, pos}, state),
    do: {Universe.crop_at(state.uni, pos), state}

  defp act({:plant, pos}, state),
    do: reply(state, Universe.plant(state.uni, pos))

  # A golem's pockets, reached for like a chest's, but only its owner's.
  # (Ids are shared with furniture, so there's no mistaking one for the other.)
  defp act({:bag, name, :stash, [at, id], [slot]} = msg, state) do
    case Universe.golem_owner(state.uni, id) do
      nil -> change(msg, state)
      _ -> reply(state, with_bag(name, &Universe.golem_pocket(state.uni, name, at, id, slot, false, &1)))
    end
  end

  defp act({:bag, name, :take, [at, id, slot]} = msg, state) do
    case Universe.golem_owner(state.uni, id) do
      nil -> change(msg, state)
      _ -> reply(state, with_bag(name, &Universe.golem_pocket(state.uni, name, at, id, slot, true, &1)))
    end
  end

  # A golem set down wakes, and is whoever's set it down.
  defp act({:bag, name, :place, [on, pos, "golem_" <> _ = item, _rot]}, state),
    do: reply(state, with_bag(name, &Universe.wake_golem(state.uni, name, on, pos, item, &1)))

  defp act({:bag, _, _, _} = msg, state), do: change(msg, state)
  defp act({:bag, _, _, _, _} = msg, state), do: change(msg, state)


  defp act({:drop_here, user, name, slot}, state) do
    result =
      case Lobby.get(user) do
        %{universe: u} = p when u == state.u ->
          {on, [x, y, z]} = Lobby.frame(p, Lobby.now())
          cell = {floor(x), floor(y), floor(z + 0.1)}
          with_bag(name, &Universe.drop_stack(state.uni, on, cell, &1, slot))

        _ ->
          {:error, "not_in_world"}
      end

    reply(state, result)
  end

  defp act({:craft, user, name, step, stroke, how}, state) do
    # the server's record of where they are, never the client's say
    stations = Players.stations(name)

    result =
      with {:ok, how} <- finish(state, user, how),
           do: with_bag(name, &Universe.craft_at(state.uni, user, step, stroke, stations, how, &1))

    reply(state, result)
  end

  defp act({:break, user, name, target}, state) do
    result =
      with {:ok, on, at} <- frame_of(state, user),
           do: with_bag(name, &Universe.break_furniture(state.uni, user, on, at, target, &1))

    reply(state, result)
  end

  defp act({:paint, user, furniture, id, live}, state) do
    result =
      with {:ok, on, at} <- frame_of(state, user),
           do: Universe.paint(state.uni, on, at, furniture, id, live)

    reply(state, result)
  end

  defp act({:shear, user, name, id}, state) do
    result =
      with {:ok, at} <- feet_of(state, user),
           do: with_bag(name, &Universe.shear(state.uni, at, id, &1))

    reply(state, result)
  end

  defp act({:falling, user, at}, state) do
    result =
      with {:ok, {x, y, _}} <- feet_of(state, user),
           {ax, ay, _} = at,
           # their last word may not have reached the lobby yet
           true <- :math.sqrt((ax - x) * (ax - x) + (ay - y) * (ay - y)) < 5 || {:error, "out_of_reach"},
           true <- Universe.over_nothing(state.uni, at) || {:error, "on_the_ground"},
           do: :ok

    {result, state}
  end

  defp act({:by_balloon, user}, state) do
    result =
      with {:ok, at} <- feet_of(state, user),
           true <- Universe.by_balloon(state.uni, at) || {:error, "too_far_from_the_balloon"},
           do: :ok

    {result, state}
  end

  defp act({:strike, user, name, id}, state) do
    result =
      with {:ok, at} <- feet_of(state, user),
           do: with_bag(name, &Universe.strike(state.uni, user, at, id, &1))

    reply(state, result)
  end

  defp act({:catch_frog, user, name, id}, state) do
    result =
      with {:ok, at} <- feet_of(state, user),
           do: with_bag(name, &Universe.catch_frog(state.uni, user, at, id, &1))

    reply(state, result)
  end

  defp act({:pick_up, user, name, what, at}, state) do
    uni = state.uni
    at = floats(at)

    result =
      case what do
        {:cow, id} ->
          with :ok <- Universe.pick_cow(uni, user, at, id), do: {:ok, :cow, nil}

        {:player, who} ->
          with {:ok, their_at} <- feet_of(state, who),
               :ok <- Universe.pick_player(uni, user, at, who, their_at),
               do: {:ok, :player, nil}

        {:furniture, id} ->
          with_bag(name, &Universe.grab(uni, user, at, id, &1))

        {:cell, on, pos} ->
          case Universe.furniture_at(uni, on, pos) do
            nil ->
              with {:ok, _} <- Universe.pick_block(uni, user, at, on, pos),
                   do: {:ok, :block, nil}

            id ->
              with_bag(name, &Universe.grab(uni, user, at, id, &1))
          end
      end

    reply(state, result)
  end

  defp act({:door, user, name, id}, state) do
    result =
      with {:ok, at} <- feet_of(state, user), do: Universe.use_door(state.uni, user, name, at, id)

    reply(state, result)
  end

  defp act({:wiggle, user}, state), do: reply(state, Universe.wiggle(state.uni, user))

  defp act({:put_down, user, on, pos, rot}, state),
    do: reply(state, Universe.put_down(state.uni, user, on, pos, rot))

  defp act({:keeper, user, name, at}, state) do
    Universe.keeper(state.uni, user, name)
    collect(state, name, at)
    reply(state, :ok)
  end

  defp act({:bid_golem, user, name, id, follow}, state) do
    result =
      with {:ok, at} <- feet_of(state, user), do: Universe.bid_golem(state.uni, name, at, id, follow)

    reply(state, result)
  end

  defp act({:pack_golem, user, name, id}, state) do
    result =
      with {:ok, at} <- feet_of(state, user),
           do: with_bag(name, &Universe.pack_golem(state.uni, name, at, id, &1))

    reply(state, result)
  end

  defp act({:release, user}, state) do
    name = Universe.keeper_name(state.uni, user)
    Universe.release(state.uni, user)
    if name, do: send_golems(state, name)
    reply(state, :ok)
  end

  defp act({:helm, user}, state) do
    result =
      if Universe.leave_helm(state.uni, user) do
        {:ok, nil}
      else
        with {:ok, at} <- feet_of(state, user), do: Universe.take_helm(state.uni, user, at)
      end

    reply(state, result)
  end

  defp act({:steer, user, helm}, state),
    do: reply(state, Universe.steer(state.uni, user, floats(helm)))

  defp act({:call_helper, user, id}, state),
    do: reply(state, Universe.call_helper(state.uni, user, id))

  defp act({:tick, now}, state), do: {:ok, step(state, now)}

  defp act({:ambient, now}, state) do
    Universe.ambient(state.uni, now)
    flush(state)
    {:ok, state}
  end

  defp act(:save, state), do: {:ok, persist(state)}

  defp act(:map, state), do: {{:ok, Maps.draw(state.uni, state.u)}, state}

  defp act({:reset, opts}, state) do
    state =
      build(%{
        state
        | cows: Keyword.get(opts, :cows, state.cows),
          sheep: Keyword.get(opts, :sheep, state.sheep)
      })

    {:ok, state}
  end

  @impl true
  def handle_cast(:reopen, state) do
    Universe.set_open(state.uni, Universes.open(state.u))
    {:noreply, state}
  end

  def handle_cast({:golems, name}, state) do
    # not here yet, they'll be collected as they arrive
    with true <- Universe.has_keeper(state.uni, name),
         %{} = p <- Enum.find(Lobby.list(state.u), &(&1.name == name)) do
      {:ok, at} = feet_of(state, p.user_id)
      Universe.wake(state.uni, now_ms())
      collect(state, name, at)
      flush(state)
    end

    {:noreply, state}
  end

  def handle_cast({:arrive, cargo, from}, state) do
    Universe.wake(state.uni, now_ms())
    {:ok, _} = Universe.arrive(state.uni, cargo, to_string(from))
    flush(state)
    {:noreply, state}
  end

  @impl true
  def handle_info(:tick, state) do
    schedule(state)
    {:noreply, live(state, now_ms())}
  end

  def handle_info(_msg, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, state) do
    if state.save_ms && state.uni, do: persist(state)
    :ok
  end

  # -- internals

  # Anything that changes a bag: `fun(universe, ...before, bag, ...after)`.
  defp change({:bag, name, fun, before}, state), do: change({:bag, name, fun, before, []}, state)

  defp change({:bag, name, fun, before, rest}, state) do
    reply(state, with_bag(name, &apply(Universe, fun, [state.uni | before] ++ [&1 | rest])))
  end

  # Golems that were on their way here with `name`, now that they're here.
  defp collect(state, name, at) do
    for json <- Players.take_golems(name) do
      case Universe.put_golems(state.uni, json, floats(at)) do
        :ok -> :ok
        {:error, why} -> Logger.error("golems of #{name} lost: #{inspect(why)}")
      end
    end

    :ok
  end

  # `name` left from here. If it was for another universe, their golems go
  # after them: kept with the player, and picked up as they arrive, or now
  # if they're already there.
  defp send_golems(state, name) do
    to = Players.get(name).universe

    if to != state.u and not Universe.has_keeper(state.uni, name) do
      case Universe.take_golems(state.uni, name) do
        nil ->
          :ok

        json ->
          Players.give_golems(name, json)
          if running?(to), do: GenServer.cast(via(to), {:golems, name})
      end
    end

    :ok
  end

  defp build(%{u: {gx, gy} = u} = state) do
    rec = Universes.get(u) || raise "no universe #{inspect(u)}"
    wild = rec.kind == "wild"

    uni =
      if wild,
        do: Universe.wilderness(rec.seed, state.stage_ms),
        else: Universe.bigbang(gx, gy, rec.seed, state.stage_ms, rec.land)

    chunks = World.load(u)
    Enum.each(chunks, fn {key, bin} -> Universe.load_chunk(uni, key, bin) end)

    cond do
      rec.state ->
        case Universe.restore(uni, rec.state) do
          :ok -> :ok
          {:error, why} -> Logger.error("universe #{inspect(u)}: bad saved state: #{why}")
        end

      u == {0, 0} ->
        # the plaza's crops from before universes, grown by the time since
        now = now_ms()

        for %Crop{x: x, y: y, z: z, planted_ms: t} <- Repo.all(Crop),
            do: Universe.plant_aged(uni, {x, y, z}, now - t)

      true ->
        :ok
    end

    # land nobody has touched is grown again the newer way
    if not wild and rec.land < Universes.land() and chunks == [] and Universe.untouched(uni) do
      Universes.regrown(u)
      build(state)
    else
      settle(state, rec, uni, wild)
    end
  end

  defp settle(%{u: u} = state, rec, uni, wild) do
    # a new universe's clock starts now; a saved one sleeps until visited
    if rec.state == nil, do: Universe.wake(uni, now_ms())

    if not wild do
      Universe.spawn_cows(uni, state.cows)
      Universe.spawn_sheep(uni, state.sheep)
    end

    Universe.set_open(uni, Universes.open(u))
    Universe.drain(uni)
    # a fresh universe holds nobody down
    for %{pinned: true, user_id: id} <- Lobby.list(u), do: Lobby.update(id, %{pinned: false})
    %{state | uni: uni, kind: rec.kind, empty_since: nil}
  end

  # A timer tick: tick while anyone's here, or for a while after the last
  # one leaves; then save and sleep, running only the ambient systems.
  defp live(state, now) do
    here = players(state)

    state =
      cond do
        here != [] ->
          %{step(state, now, here) | empty_since: nil}

        Universe.asleep(state.uni) ->
          if now - state.last_ambient >= state.idle_ms do
            Universe.ambient(state.uni, now)
            flush(state)
            %{state | last_ambient: now}
          else
            state
          end

        state.empty_since == nil ->
          %{step(state, now, here) | empty_since: now}

        now - state.empty_since >= state.sleep_after_ms ->
          Universe.sleep(state.uni, now)
          state = persist(%{state | fresh: MapSet.new()})
          # which starts its last day, perhaps
          if state.kind == "wild", do: Sosh.Wilderness.emptied(state.u)
          state

        true ->
          step(state, now, here)
      end

    awake = not Universe.asleep(state.uni)

    if (awake and state.save_ms) && now - state.last_save >= state.save_ms,
      do: persist(state),
      else: state
  end

  # Everyone here, `{id, on, {x, y, z}}`: feet in the world or on a ship.
  defp players(state) do
    t = Lobby.now()

    for p <- Lobby.list(state.u),
        {on, [x, y, z]} = Lobby.frame(p, t),
        do: {p.user_id, on, {x * 1.0, y * 1.0, z * 1.0}}
  end

  # Where a player stands, as Sosh.Lobby predicts: `{:ok, on, {x, y, z}}`,
  # feet in frame `on`.
  defp frame_of(state, user) do
    case Lobby.get(user) do
      %{universe: u} = p when u == state.u ->
        {on, [x, y, z]} = Lobby.frame(p, Lobby.now())
        {:ok, on, {x * 1.0, y * 1.0, z * 1.0}}

      _ ->
        {:error, "not_in_world"}
    end
  end

  # How heavy furniture a craft makes finishes, for the NIF: `:carry` is
  # where the player stands.
  defp finish(_state, _user, nil), do: {:ok, nil}
  defp finish(_state, _user, {:place, on, pos, rot}), do: {:ok, {:place, on, pos, rot}}

  defp finish(state, user, :carry) do
    with {:ok, on, at} <- frame_of(state, user), do: {:ok, {:carry, on, at}}
  end

  # A player's feet in the world, where Sosh.Lobby predicts them.
  defp feet_of(state, user) do
    here = state.u

    with %{universe: ^here} = p <- Lobby.get(user),
         {on, [x, y, z]} = Lobby.frame(p, Lobby.now()),
         {_, _, _} = at <- Universe.world_of(state.uni, on, {x * 1.0, y * 1.0, z * 1.0}) do
      {:ok, at}
    else
      _ -> {:error, "not_in_world"}
    end
  end

  defp step(state, now), do: step(state, now, players(state))

  defp step(state, now, players) do
    {cows, moos, ships, helpers, sheep, foes} = Universe.tick(state.uni, now, players)
    if cows != [], do: broadcast(state, "cows", %{rows: Enum.map(cows, &row/1)})
    if sheep != [], do: broadcast(state, "sheep", %{rows: Enum.map(sheep, &row/1)})
    if foes != [], do: broadcast(state, "foes", %{rows: Enum.map(foes, &row/1)})
    if moos != [], do: broadcast(state, "moo", %{ids: moos})
    if ships != [], do: broadcast(state, "ships", %{rows: Enum.map(ships, &ship_row/1)})
    if helpers != [], do: broadcast(state, "helpers", %{rows: Enum.map(helpers, &row/1)})
    flush(state)
    welcome(state, players)
  end

  # Whoever (re)joined since the last tick has their stations recorded now,
  # changed or not: leaving emptied the record (`Sosh.Players.left/3`), and
  # a connection back before the universe noticed it gone would otherwise
  # keep it empty.
  defp welcome(%{fresh: fresh} = state, players) do
    if MapSet.size(fresh) == 0 do
      state
    else
      here = for {id, _, _} <- players, MapSet.member?(fresh, id), do: id

      for id <- here, %{universe: u, name: name} <- [Lobby.get(id)], u == state.u,
          do: record_stations(state, name)

      %{state | fresh: MapSet.difference(fresh, MapSet.new(here))}
    end
  end

  # The stations `name` is in reach of: all their connections here put
  # together (the same account can be in twice).
  defp record_stations(state, name) do
    kinds =
      for %{name: ^name, user_id: id} <- Lobby.list(state.u),
          kind <- Universe.access(state.uni, id),
          do: kind

    Players.set_stations(name, kinds, state.u)
  end

  defp persist(state) do
    chunks = Universe.take_dirty(state.uni)
    World.store(state.u, chunks)
    {gx, gy} = state.u
    json = Universe.save(state.uni, now_ms())

    Repo.update_all(
      from(r in UniverseRecord, where: r.gx == ^gx and r.gy == ^gy),
      set: [state: json, updated_at: DateTime.utc_now() |> DateTime.truncate(:second)]
    )

    # the map: on a change of blocks, or while anyone's about (ships move)
    if state.kind != "wild" and (chunks != [] or not Universe.asleep(state.uni)), do: Maps.draw(state.uni, state.u)

    %{state | last_save: now_ms()}
  end

  defp schedule(%{tick_ms: ms}) when is_integer(ms) and ms > 0,
    do: Process.send_after(self(), :tick, ms)

  defp schedule(_), do: :ok

  # Reply, after broadcasting whatever the call changed.
  defp reply(state, result) do
    flush(state)
    {result, state}
  end

  # Change the bag with `fun` in one step (nothing else changes it in
  # between, `Sosh.Players.change_bag/2`) and reply with it as JSON wants it.
  defp with_bag(name, fun) do
    case Players.change_bag(name, fun) do
      {:ok, bag} when is_list(bag) -> {:ok, Players.bag_json(bag)}
      {:ok, x, bag} when is_list(bag) -> {:ok, x, Players.bag_json(bag)}
      other -> other
    end
  end

  defp flush(state) do
    for {event, payload} <- Universe.drain(state.uni), do: emit(state, event, payload)
    :ok
  end

  defp emit(state, :block_changed, p),
    do: broadcast(state, "block_changed", Map.put(p, :block_type, World.block_name(p.block)))

  # A ship flew off our edge: it's the neighbour's now, with all aboard.
  defp emit(state, :departed, %{id: id, cargo: cargo, side: side, riders: riders}) do
    side = Universes.side(side)
    to = Universes.beside(state.u, side)

    case ensure(to) do
      {:ok, _} ->
        GenServer.cast(via(to), {:arrive, cargo, Universes.opposite(side)})

        # Members of the server there go along, and anyone it lets straight
        # in, who joins by landing; the rest are set down on this universe's
        # home island instead.
        {going, staying} =
          Enum.split_with(riders, fn user ->
            case Lobby.get(user) do
              %{account_id: a} when a != nil -> Sosh.Servers.land(to, a)
              _ -> true
            end
          end)

        for user <- going, p = Lobby.get(user), p != nil do
          Players.move(p.name, to)
        end

        {gx, gy} = to
        broadcast(state, "travel", %{ship: id, users: going, to: [gx, gy]})

        for user <- staying do
          {{x, y, z}, _} = Universe.spawn(state.uni, user, nil)
          broadcast(state, "stranded", %{user_id: user, at: [x, y, z], reason: "not_a_member"})
        end

      error ->
        Logger.error("ship lost flying to #{inspect(to)}: #{inspect(error)}")
    end
  end

  defp emit(state, :furniture, f), do: broadcast(state, "furniture", Sosh.Signs.dress(f))

  # Stations are the player's own business: recorded on them, pushed on
  # their user:<id>, never broadcast. Someone who's gone is near nothing;
  # anyone else of theirs still here is recounted.
  defp emit(state, :stations, %{user_id: user}) do
    case Lobby.get(user) do
      %{universe: u, name: name} when u == state.u ->
        record_stations(state, name)

      _ ->
        Lobby.list(state.u) |> Enum.map(& &1.name) |> Enum.uniq() |> Enum.each(&record_stations(state, &1))
    end
  end

  # Overencumbered: they stand still where they're stuck until freed.
  defp emit(state, :encumbered, %{user_id: user, pinned: pinned, on: on, at: at} = p) do
    if pinned, do: hold_still(state, user, on, at), else: Lobby.update(user, %{pinned: false})
    broadcast(state, "encumbered", p)
  end

  # Dead in the wilderness: home, without what they found.
  defp emit(state, :died, %{user_id: user}) do
    with %{universe: u, name: name} when u == state.u <- Lobby.get(user),
         _ = Universe.golems_unload(state.uni, name),
         {:ok, {gx, gy}, lost} <- Sosh.Wilderness.died(name) do
      broadcast(state, "fell", %{user_id: user, name: name, to: [gx, gy], lost: lost})
    end
  end

  # A sheep's wool: `sheep` is their positions.
  defp emit(state, :sheep, p), do: broadcast(state, "wool", p)
  defp emit(state, event, payload), do: broadcast(state, to_string(event), payload)

  defp broadcast(state, event, payload),
    do: SoshWeb.Endpoint.broadcast("actions:" <> Universes.key(state.u), event, payload)

  # Stop `user` at `local` in frame `on` (their feet there) and tell the
  # room, as a move of theirs would.
  defp hold_still(state, user, on, [x, y, z] = local) do
    with %{universe: u} when u == state.u <- Lobby.get(user) do
      {wx, wy, wz} = Universe.world_of(state.uni, on, {x * 1.0, y * 1.0, z * 1.0}) || {x, y, z}
      {at, local} = if on == 0, do: {local, nil}, else: {[wx, wy, wz], local}
      motion = %{at: at, v: [0, 0], to: nil, on: on, local: local}
      Lobby.update(user, Map.merge(motion, %{t: Lobby.now(), pinned: true}))

      SoshWeb.Endpoint.broadcast(
        "room:" <> Universes.key(state.u),
        "move",
        Map.put(motion, :user_id, user)
      )
    end

    :ok
  end

  defp row({id, x, y, z, h}),
    do: [id, Float.round(x, 3), Float.round(y, 3), Float.round(z, 3), Float.round(h, 3)]

  defp ship_row([id | rest]), do: [trunc(id) | Enum.map(rest, &Float.round(&1, 3))]

  defp floats(nil), do: nil
  defp floats({x, y, z}), do: {x * 1.0, y * 1.0, z * 1.0}
  defp floats([x, y, z]), do: {x * 1.0, y * 1.0, z * 1.0}

  defp now_ms, do: System.os_time(:millisecond)
end
