defmodule SoshWeb.ActionChannel do
  @moduledoc """
  Doing things in a universe: `actions:gx,gy`, joined alongside
  `room:gx,gy` with the player's `name` (their bag goes by it).

  The join replies with the universe as `Sosh.Sim.snapshot/1` gives it,
  plus the player's `bag` (`[[item, count] | []]`, `[]` an empty slot) and the `catalog` of
  items, furniture kinds, recipe steps, station kinds and gestures. Updates
  then arrive as `Sosh.Sim`'s broadcasts. Anything else asked (the retired
  `build_action` and `deposit_action` among them) is `bad_request`.

  Positions are integer block coordinates (Z-up, a block at z spans
  [z, z+1]; see `Sosh.World`): in the world, or with `on` a ship's id, in
  that airship's own frame. Anything aimed at a cell must be within reach
  of where `Sosh.Lobby` predicts the player is. Calls that change the bag
  reply with it as `bag`.
  """
  use Phoenix.Channel

  alias Sosh.{Players, Sim, Universe}

  @reach 7
  @max_chunks_per_request 48
  @max_rot 3

  def join("actions:" <> key, _params, socket) do
    with %{} = account <- socket.assigns[:account] || {:error, %{reason: "signed_out"}},
         name = account.handle,
         {:ok, u} <- SoshWeb.RoomChannel.here(key, name, account.id),
         {:ok, _} <- Sim.ensure(u) do
      reply =
        Sim.snapshot(u)
        |> Map.put(:bag, Players.bag_json(Players.bag(name)))
        |> Map.put(:wallet, Players.wallet(name))
        |> Map.put(:catalog, Universe.catalog())
        |> Map.put(:day, Sosh.Daylight.now())

      {:ok, reply, socket |> assign(:universe, u) |> assign(:name, name)}
    else
      {:error, %{} = why} -> {:error, why}
      {:error, why} -> {:error, %{reason: to_string(why)}}
    end
  end

  def handle_in("get_chunks", %{"keys" => keys}, socket) when is_list(keys) do
    keys =
      keys
      |> Enum.take(@max_chunks_per_request)
      |> Enum.flat_map(fn
        [cx, cy, cz] when is_integer(cx) and is_integer(cy) and is_integer(cz) -> [{cx, cy, cz}]
        _ -> []
      end)

    {:reply, {:ok, %{chunks: Sim.chunks(u(socket), keys)}}, socket}
  end

  # Marbles between the bag and the wallet: `deposit` (a slot holding a bag
  # of them) or `withdraw` (how many). Replies {bag, wallet}.
  def handle_in("wallet_action", params, socket) do
    case Sosh.Me.wallet(socket.assigns.account, Sosh.Me.wallet_op(params)) do
      {:ok, r} -> {:reply, {:ok, r}, socket}
      {:error, why} -> {:error, to_string(why)}
    end
    |> answer(socket)
  end

  # Sort the bag or set a stack down: as the user channel's `bag`
  # (`Sosh.Me.bag_op/2`), except a `drop` with a `position` (and `on`) puts
  # it in that cell, within reach. Replies {bag}.
  def handle_in("bag_action", %{"drop" => slot, "position" => pos} = params, socket)
      when is_integer(slot) and slot >= 0 and slot < 256 do
    on = on(params)

    with {:ok, p} <- cell(pos),
         :ok <- within_reach(socket, on, p),
         {:ok, bag} <- Sosh.Me.bag_op(socket.assigns.account, {:drop, slot, u(socket), on, p}) do
      {:reply, {:ok, %{bag: bag}}, socket}
    end
    |> answer(socket)
  end

  def handle_in("bag_action", %{"drop" => slot}, socket) when is_integer(slot) and slot >= 0 and slot < 256 do
    with {:ok, bag} <- Sosh.Me.bag_op(socket.assigns.account, {:drop_by, slot, u(socket), user(socket)}) do
      {:reply, {:ok, %{bag: bag}}, socket}
    end
    |> answer(socket)
  end

  def handle_in("bag_action", params, socket) do
    case Sosh.Me.bag_op(socket.assigns.account, Sosh.Me.bag_op_of(params)) do
      {:ok, bag} -> {:reply, {:ok, %{bag: bag}}, socket}
      {:error, why} -> {:error, to_string(why)}
    end
    |> answer(socket)
  end

  # Dig the block at `position` into the bag. Furniture there breaks apart:
  # some of what it was made of and all it held come back (what doesn't fit
  # the bag is left in a sack). Scaffolding gives back what was put in it.
  def handle_in("dig_action", %{"position" => pos} = params, socket) do
    on = on(params)

    with {:ok, p} <- cell(pos),
         :ok <- within_reach(socket, on, p),
         {:ok, bag} <- Sim.dig(u(socket), user(socket), name(socket), on, p) do
      {:reply, {:ok, %{position: pos, on: on, bag: bag}}, socket}
    end
    |> answer(socket)
  end

  # Place one `item` (or `block_type`, as older clients say) from the bag in
  # the cell `position`: a block, or furniture that packs into a bag, turned
  # `rot` quarter turns. On a ship's cell it becomes part of the ship.
  def handle_in("place_action", %{"position" => pos} = params, socket) do
    item = params["item"] || params["block_type"]
    on = on(params)

    with {:ok, p} <- cell(pos),
         true <- is_binary(item) || {:error, "invalid_item"},
         :ok <- within_reach(socket, on, p),
         {:ok, bag} <- Sim.place(u(socket), name(socket), on, p, item, rot(params)) do
      {:reply, {:ok, %{position: pos, on: on, item: item, bag: bag}}, socket}
    end
    |> answer(socket)
  end

  # Plant a carrot in the air cell `position`, on grass or dirt; grass under
  # it is tilled to dirt. It grows on the universe's world ticks.
  def handle_in("plant_action", %{"position" => pos}, socket) do
    with {:ok, p} <- cell(pos),
         :ok <- within_reach(socket, 0, p),
         :ok <- Sim.plant(u(socket), p) do
      {:reply, {:ok, %{position: pos}}, socket}
    end
    |> answer(socket)
  end

  # Pick the ripe crop in `position` into the bag.
  def handle_in("harvest_action", %{"position" => pos}, socket) do
    with {:ok, p} <- cell(pos),
         :ok <- within_reach(socket, 0, p),
         {:ok, bag} <- Sim.harvest(u(socket), name(socket), p) do
      {:reply, {:ok, %{position: pos, item: "carrot", bag: bag}}, socket}
    end
    |> answer(socket)
  end

  # Pick up the cow `cow`, the furniture `furniture`, the player `player`
  # (by user id; they can wiggle free), or what's at `position` (a pot, or
  # furniture). The universe decides: one thing at a
  # time; heavy furniture waits for a second carrier (`how: "gripped"`);
  # small empty furniture packs into the bag (`how: "pocketed"`).
  def handle_in("pick_up_action", params, socket) do
    with {:ok, what} <- pick_target(params),
         :ok <- reach_target(socket, what),
         {:ok, at} <- Sim.feet(u(socket), user(socket)),
         {:ok, how, bag} <- Sim.pick_up(u(socket), user(socket), name(socket), what, at) do
      reply = %{how: to_string(how)}
      reply = if bag, do: Map.put(reply, :bag, bag), else: reply
      {:reply, {:ok, reply}, socket}
    end
    |> answer(socket)
  end

  # Put what we carry in the cell `position` (furniture with its origin
  # there, turned `rot`). Heavy furniture that never lifted is let go of.
  def handle_in("put_down_action", %{"position" => pos} = params, socket) do
    on = on(params)

    with {:ok, p} <- cell(pos),
         :ok <- within_reach(socket, on, p),
         :ok <- Sim.put_down(u(socket), user(socket), on, p, rot(params)) do
      {:reply, {:ok, %{position: pos, on: on}}, socket}
    end
    |> answer(socket)
  end

  # Do recipe step `step` (`catalog.recipes`) at the stations the server
  # has us in reach of (never the client's say), with `stroke` the points
  # drawn ([[x, y]], 0..1 each way; a better stroke yields more). Furniture
  # too big for a bag finishes as `how` says: "place" builds it with its
  # origin at `position` (and `on`), turned `rot`, within reach; "carry"
  # puts it in our arms where we stand. Replies {step, item, n, score, how
  # ("bag", "place" or "carry"), furniture (its id, or nil), bag}.
  def handle_in("craft_action", %{"step" => step} = params, socket)
      when is_binary(step) and byte_size(step) <= 64 do
    with {:ok, how} <- finish(socket, params),
         {:ok, made, bag} <-
           Sim.craft(u(socket), user(socket), name(socket), step, stroke(params), how) do
      {:reply, {:ok, Map.put(made, :bag, bag)}, socket}
    end
    |> answer(socket)
  end

  # Break furniture `furniture` (empty, in reach, or ours in our arms) or
  # an old blueprint (its id, as `furniture` or `site`), or with neither
  # what we hold. Three quarters of its raw materials come back (an old
  # blueprint: everything put in it); what doesn't fit the bag is left in a
  # sack at our feet. Replies {returned: [[item, n]], sack (id or nil), bag}.
  def handle_in("break_action", params, socket) do
    with {:ok, target} <- break_target(params),
         {:ok, broken, bag} <- Sim.break_apart(u(socket), user(socket), name(socket), target) do
      {:reply, {:ok, Map.put(broken, :bag, bag)}, socket}
    end
    |> answer(socket)
  end

  # Or make it our window: it shows us, live, to whoever's in a call with us
  # (client/web/call.js sends the frames, never through here).
  def handle_in("paint_action", %{"furniture" => f, "live" => true}, socket) when is_integer(f) and f >= 0 do
    with %{} = me <- socket.assigns.account || {:error, "signed_out"},
         :ok <- Sim.paint(u(socket), user(socket), f, {:live, me.id}) do
      {:reply, :ok, socket}
    end
    |> answer(socket)
  end

  # Put one of our pictures (`media`, its key) on the blank canvas
  # `furniture`, within reach: that's what it shows till it's broken.
  def handle_in("paint_action", %{"furniture" => f, "media" => key}, socket)
      when is_integer(f) and f >= 0 and is_binary(key) do
    with %{} = me <- socket.assigns.account || {:error, "signed_out"},
         {:ok, %{kind: "image"} = m} <- Sosh.Media.attachable(me, key),
         {:ok, _} <- Sosh.Media.small(key),
         :ok <- Sim.paint(u(socket), user(socket), f, {:picture, m.id}) do
      {:reply, :ok, socket}
    else
      {:ok, _cart} -> {:error, "bad_media"}
      e -> e
    end
    |> answer(socket)
  end

  # Shear the sheep `sheep`, within reach: its wool into the bag (it grows
  # back). Replies {wool: how much, bag}.
  def handle_in("shear_action", %{"sheep" => id}, socket) when is_integer(id) and id >= 0 do
    with {:ok, n, bag} <- Sim.shear(u(socket), user(socket), name(socket), id) do
      {:reply, {:ok, %{wool: n, bag: bag}}, socket}
    end
    |> answer(socket)
  end

  # Move bag slot `slot` into furniture `furniture`'s insides.
  def handle_in("stash_action", %{"furniture" => id, "slot" => slot}, socket)
      when is_integer(id) and is_integer(slot) and slot >= 0 do
    with {:ok, at} <- Sim.feet(u(socket), user(socket)),
         {:ok, bag} <- Sim.stash(u(socket), name(socket), at, id, slot) do
      {:reply, {:ok, %{bag: bag}}, socket}
    end
    |> answer(socket)
  end

  # Move furniture `furniture`'s slot `slot` into the bag.
  def handle_in("take_action", %{"furniture" => id, "slot" => slot}, socket)
      when is_integer(id) and is_integer(slot) and slot >= 0 do
    with {:ok, at} <- Sim.feet(u(socket), user(socket)),
         {:ok, bag} <- Sim.take(u(socket), name(socket), at, id, slot) do
      {:reply, {:ok, %{bag: bag}}, socket}
    end
    |> answer(socket)
  end

  # Go through the door `furniture`: a hyperdoor into its pocket room, or a
  # room's way out. Replies where we land, `%{on, at, heading}`; whatever
  # we carry comes too.
  def handle_in("door_action", %{"furniture" => id}, socket) when is_integer(id) do
    with {:ok, to} <- Sim.use_door(u(socket), user(socket), name(socket), id) do
      {:reply, {:ok, to}, socket}
    end
    |> answer(socket)
  end

  # Fallen off an island at `at`, with nothing below but wild land; `from`
  # is where we last stood. Replies {universe}: the wilderness we're in now
  # (`Sosh.Wilderness`), to join as any other.
  def handle_in("fall_action", %{"at" => at} = params, socket) do
    with {:ok, {gx, gy}} <- Sosh.Wilderness.fall(u(socket), user(socket), name(socket), at, params["from"]) do
      {:reply, {:ok, %{universe: [gx, gy]}}, socket}
    end
    |> answer(socket)
  end

  # Leave the wilderness on the balloon home, beside it, with everything.
  # Replies {universe}: where we fell from.
  def handle_in("escape_action", _params, socket) do
    with {:ok, {gx, gy}} <- Sosh.Wilderness.escape(u(socket), user(socket), name(socket)) do
      {:reply, {:ok, %{universe: [gx, gy]}}, socket}
    end
    |> answer(socket)
  end

  # Hit the wilderness's animal `foe` with the best weapon in the bag.
  # Replies {damage, hp, loot (nil, or [[item, n]] if that killed it), bag}.
  def handle_in("strike_action", %{"foe" => id}, socket) when is_integer(id) and id >= 0 do
    with {:ok, struck, bag} <- Sim.strike(u(socket), user(socket), name(socket), id) do
      {:reply, {:ok, Map.put(struck, :bag, bag)}, socket}
    end
    |> answer(socket)
  end

  # Catch a frog of the wilderness's (`foe`, its id). Replies {bag}.
  def handle_in("catch_action", %{"foe" => id}, socket) when is_integer(id) and id >= 0 do
    with {:ok, bag} <- Sim.catch_frog(u(socket), user(socket), name(socket), id) do
      {:reply, {:ok, %{bag: bag}}, socket}
    end
    |> answer(socket)
  end

  # Eat an `item` from the bag, hurt in the wilderness. Replies {hp, bag}.
  def handle_in("eat_action", %{"item" => item}, socket) when is_binary(item) and byte_size(item) <= 32 do
    with {:ok, hp, bag} <- Sim.eat(u(socket), user(socket), name(socket), item) do
      {:reply, {:ok, %{hp: hp, bag: bag}}, socket}
    end
    |> answer(socket)
  end

  # Carried by someone: wriggle. `free: true` once we're out of their arms.
  def handle_in("wiggle", _params, socket) do
    with {:ok, free} <- Sim.wiggle(u(socket), user(socket)) do
      {:reply, {:ok, %{free: free}}, socket}
    end
    |> answer(socket)
  end

  # Take the helm of the airship we stand at (`ship` in the reply), or let
  # go of the one we hold (`ship: nil`).
  def handle_in("helm_action", _params, socket) do
    with {:ok, ship} <- Sim.helm(u(socket), user(socket)) do
      {:reply, {:ok, %{ship: ship}}, socket}
    end
    |> answer(socket)
  end

  # At the helm: `helm` [thrust, turn, lift], each -1..1 (ahead, to port,
  # up).
  def handle_in("steer", %{"helm" => [t, r, l]}, socket)
      when is_number(t) and is_number(r) and is_number(l) do
    Sim.steer(u(socket), user(socket), {t, r, l})
    {:noreply, socket}
  end

  # Ask helper `helper` to take the other end of what we're holding.
  def handle_in("call_helper_action", %{"helper" => id}, socket) when is_integer(id) do
    with :ok <- Sim.call_helper(u(socket), user(socket), id) do
      {:reply, :ok, socket}
    end
    |> answer(socket)
  end

  # Tell our golem `golem` to follow us (`follow` true) or wait where it is.
  # (One's woken by placing it, `place_action`, and its pockets are
  # `stash_action` and `take_action` with its id as `furniture`.)
  def handle_in("golem_action", %{"golem" => id, "follow" => follow}, socket)
      when is_integer(id) and id >= 0 and is_boolean(follow) do
    with :ok <- Sim.bid_golem(u(socket), user(socket), name(socket), id, follow) do
      {:reply, :ok, socket}
    end
    |> answer(socket)
  end

  # Pack our golem `golem` into the bag, whole and its pockets empty.
  # Replies {bag}.
  def handle_in("golem_action", %{"golem" => id, "pack" => true}, socket) when is_integer(id) and id >= 0 do
    with {:ok, bag} <- Sim.pack_golem(u(socket), user(socket), name(socket), id) do
      {:reply, {:ok, %{bag: bag}}, socket}
    end
    |> answer(socket)
  end

  def handle_in(_event, _payload, socket),
    do: {:reply, {:error, %{reason: "bad_request"}}, socket}

  # Whatever they carried is set down when they go, and they leave any helm
  # (a ship crossing into the next universe keeps its pilot).
  def terminate(_reason, socket) do
    if (user_id = socket.assigns[:user_id]) && socket.assigns[:universe] do
      if Sim.running?(u(socket)), do: Sim.release(u(socket), user_id)
    end

    :ok
  end

  # -- helpers

  defp u(socket), do: socket.assigns.universe
  defp user(socket), do: socket.assigns.user_id
  defp name(socket), do: socket.assigns.name

  defp answer({:reply, _, _} = r, _socket), do: r
  defp answer({:error, reason}, socket), do: {:reply, {:error, %{reason: reason}}, socket}

  defp cell([x, y, z]) when is_integer(x) and is_integer(y) and is_integer(z),
    do: {:ok, {x, y, z}}

  defp cell(_), do: {:error, "invalid_position_format"}

  defp rot(%{"rot" => r}) when is_integer(r) and r >= 0 and r <= @max_rot, do: r
  defp rot(_), do: 0

  defp pick_target(%{"cow" => id}) when is_integer(id), do: {:ok, {:cow, id}}
  defp pick_target(%{"furniture" => id}) when is_integer(id), do: {:ok, {:furniture, id}}

  defp pick_target(%{"player" => id}) when is_binary(id) and byte_size(id) <= 64,
    do: {:ok, {:player, id}}

  defp pick_target(%{"position" => pos} = params) do
    with {:ok, p} <- cell(pos), do: {:ok, {:cell, on(params), p}}
  end

  defp pick_target(_), do: {:error, "invalid_target"}

  defp break_target(%{"furniture" => id}) when is_integer(id) and id >= 0, do: {:ok, id}
  defp break_target(%{"site" => id}) when is_integer(id) and id >= 0, do: {:ok, id}

  defp break_target(params) when not is_map_key(params, "furniture") and not is_map_key(params, "site"),
    do: {:ok, nil}

  defp break_target(_), do: {:error, "invalid_target"}

  @max_points 1024

  defp stroke(%{"stroke" => pts}) when is_list(pts), do: Enum.take(pts, @max_points)
  defp stroke(%{"stroke" => _}), do: :bad
  defp stroke(_), do: []

  # How heavy furniture is finished: built at a cell in reach, or carried.
  defp finish(socket, %{"how" => "place", "position" => pos} = params) do
    on = on(params)

    with {:ok, p} <- cell(pos),
         :ok <- within_reach(socket, on, p),
         do: {:ok, {:place, on, p, rot(params)}}
  end

  defp finish(_socket, %{"how" => "carry"}), do: {:ok, :carry}
  defp finish(_socket, %{"how" => how}) when how != nil, do: {:error, "bad_finish"}
  defp finish(_socket, _), do: {:ok, nil}

  # Cows and furniture are reached for by the universe itself.
  defp reach_target(socket, {:cell, on, p}), do: within_reach(socket, on, p)
  defp reach_target(_socket, _), do: :ok

  defp within_reach(socket, on, p), do: Sim.reach(u(socket), user(socket), on, p, @reach)

  # The frame a cell is in: 0 the world, else a ship's id.
  defp on(%{"on" => on}) when is_integer(on) and on >= 0, do: on
  defp on(_), do: 0
end
