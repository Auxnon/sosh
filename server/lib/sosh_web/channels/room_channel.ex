defmodule SoshWeb.RoomChannel do
  @moduledoc """
  A universe's people. Clients (the Petrichor64 client in `client/`) join
  `room:gx,gy`, universe `{gx, gy}` of the grid (`Sosh.Universes`), with
  their name, face and pose. A player is in one universe at a time
  (`Sosh.Players`); joining any other is refused with `reason: "elsewhere"`
  and the `universe` [gx, gy] they're in. The join reply says where they
  stand (`at`): where they left off, aboard the ship they flew in on (`on`
  its id, `local` where on it), or on the home island.

  Server -> client events:
    * `snapshot` `%{players: [player]}` - pushed to a newcomer, everyone present
    * `joined` player - someone arrived
    * `left` `%{user_id}` - someone's channel closed
    * `move` `%{user_id, at, v, to, on, local}` - a change in someone's
      motion: they stand at `at` [x, y, z], moving at `v` [vx, vy] tiles a
      second, and stop at `to` [x, y] if it isn't nil. Clients send it when
      their velocity changes (start, stop, turn, blocked) and once a second
      while moving, and everyone predicts the rest; so does the server, for
      cows (`Sosh.Lobby.position/2`). A once-a-second restatement that
      matches that prediction (same `v`, `to` and `on`, within 0.3 tiles)
      only updates the server's: it isn't sent on to anyone. On an airship `on` is its id and
      `local` [x, y, z] where on it they stand, with `v` and `to` in its
      frame too (`at` is only roughly where that was in the world); else
      `on` is 0 and `local` nil. Someone overencumbered (`encumbered` on
      `actions:gx,gy`) can't move: the server sends one `move` standing
      them still where they're stuck and ignores theirs until they're free.
    * `face` `%{user_id, face}`, `animation` `%{user_id, animation}`
    * `new_msg` `%{user_id, name, body}` - chat, echoed to the sender too
    * `emote` `%{user_id, emote}` - one of wave, dance, jump, cheer

  where a player is `%{user_id, name, vec, v, to, on, local, face,
  animation}`, `vec` (or, aboard a ship, `local`) being where they are
  predicted to be now.
  """
  # not every move, face and emote in the log: walking alone is several a second
  use Phoenix.Channel, log_handle_in: false

  alias Sosh.{Lobby, Players, Sim, Universes}

  @max_name 16
  @max_body 280
  # a universe's cells run -48..47; leave room to stand at its edge
  @max_coord 49
  # a wilderness goes on and on (`wild.rs`)
  @max_wild 4100
  # how far from a ship's middle someone can stand on it
  @max_local 16
  @max_index 63
  # walking is 4.2 tiles a second
  @max_speed 6.0
  # a restated motion this close to where it was predicted isn't news
  @drift 0.3
  @same_v 0.05
  @emotes ~w(wave dance jump cheer)

  def join("room:" <> key, params, socket) do
    user_id = socket.assigns.user_id

    with %{} = account <- socket.assigns[:account] || {:error, :signed_out},
         name = account.handle,
         {:ok, u} <- here(key, name, account.id),
         {:ok, _} <- Sim.ensure(u) do
      me = Players.get(name)
      {{x, y, z}, aboard} = Sim.spawn(u, user_id, me.at)

      {on, local} =
        case aboard do
          {ship, {lx, ly, lz}} -> {ship, [lx, ly, lz]}
          nil -> {0, nil}
        end

      player = %{
        user_id: user_id,
        account_id: account.id,
        character: Sosh.Character.clean(account.character),
        name: name,
        universe: u,
        at: [x, y, z],
        on: on,
        local: local,
        v: [0, 0],
        to: nil,
        t: Lobby.now(),
        face: clean_index(params["face"]),
        animation: clean_index(params["animation"])
      }

      Lobby.put(user_id, player)
      Sim.keeper(u, user_id, name, {x, y, z})
      send(self(), {:after_join, player})
      socket = socket |> assign(:name, name) |> assign(:universe, u)
      {gx, gy} = u

      {:ok,
       %{
         connection_id: socket.assigns.connection_id,
         user_id: user_id,
         universe: [gx, gy],
         at: [x, y, z],
         on: on,
         local: local
       }, socket}
    else
      {:error, %{} = why} -> {:error, why}
      {:error, why} -> {:error, %{reason: to_string(why)}}
    end
  end

  # The universe `key` names, if `name` is in it. Someone whose universe
  # has gone from the grid, or who's no longer a member of its server, is
  # back on the plaza.
  @doc false
  def here(key, name, account_id) do
    with {:ok, u} <- Universes.parse(key) do
      # (someone whose wilderness went without them is home again after this)
      Sosh.Wilderness.still_in(name)
      there = Players.get(name).universe

      there =
        if Universes.exists?(there) and Sosh.Servers.may_enter?(there, account_id) do
          there
        else
          Players.move(name, {0, 0})
          {0, 0}
        end

      if there == u do
        {:ok, u}
      else
        {gx, gy} = there
        {:error, %{reason: "elsewhere", universe: [gx, gy]}}
      end
    else
      :error -> {:error, %{reason: "no_such_universe"}}
    end
  end

  def handle_info({:after_join, player}, socket) do
    now = Lobby.now()
    push(socket, "snapshot", %{players: Enum.map(Lobby.list(socket.assigns.universe), &public(&1, now))})
    broadcast_from!(socket, "joined", public(player, now))
    {:noreply, socket}
  end

  def handle_in("new_msg", %{"body" => body}, socket) when is_binary(body) do
    case body |> String.trim() |> String.slice(0, @max_body) do
      "" ->
        {:noreply, socket}

      body ->
        # Said in the world, it's said in the server's chat (which puts it
        # over our head too); a universe with no server just shows it.
        case Sosh.Servers.at(socket.assigns.universe) do
          nil ->
            broadcast!(socket, "new_msg", %{
              body: body,
              user_id: socket.assigns.user_id,
              name: socket.assigns.name
            })

          server ->
            Sosh.Chat.post(socket.assigns.account, {:server, server.id}, %{"body" => body})
        end

        {:noreply, socket}
    end
  end

  def handle_in("move", %{"at" => at} = payload, socket) do
    {on, local} = clean_aboard(payload["on"], payload["local"])
    far = if Universes.wild?(socket.assigns.universe), do: @max_wild, else: @max_coord

    motion = %{
      at: clean_vec(at, far),
      v: clean_velocity(payload["v"]),
      to: clean_to(payload["to"], far),
      on: on,
      local: local
    }

    now = Lobby.now()
    user_id = socket.assigns.user_id

    # overencumbered (`encumbered` on actions:gx,gy), they stay put
    case Lobby.move(user_id, Map.put(motion, :t, now)) do
      {:ok, prev} ->
        if not restated?(prev, motion, now),
          do: broadcast_from!(socket, "move", Map.put(motion, :user_id, user_id))

      :pinned ->
        :ok
    end

    {:noreply, socket}
  end

  def handle_in("face", %{"face" => face}, socket) do
    face = clean_index(face)
    Lobby.update(socket.assigns.user_id, %{face: face})
    broadcast_from!(socket, "face", %{face: face, user_id: socket.assigns.user_id})
    {:noreply, socket}
  end

  def handle_in("animation", %{"animation" => animation}, socket) do
    animation = clean_index(animation)
    Lobby.update(socket.assigns.user_id, %{animation: animation})

    broadcast_from!(socket, "animation", %{
      animation: animation,
      user_id: socket.assigns.user_id
    })

    {:noreply, socket}
  end

  def handle_in("emote", %{"emote" => emote}, socket) when emote in @emotes do
    broadcast_from!(socket, "emote", %{emote: emote, user_id: socket.assigns.user_id})
    {:noreply, socket}
  end

  def handle_in(_event, _payload, socket), do: {:noreply, socket}

  # They come back where they stood, unless they've moved on to another
  # universe meanwhile.
  def terminate(_reason, socket) do
    user_id = socket.assigns[:user_id]

    if user_id && socket.assigns[:universe] do
      case Lobby.get(user_id) do
        %{} = p -> Players.left(p.name, p.universe, List.to_tuple(Lobby.position(p, Lobby.now())))
        nil -> :ok
      end

      Lobby.delete(user_id)
      SoshWeb.Endpoint.broadcast_from(self(), socket.topic, "left", %{user_id: user_id})
    end

    :ok
  end

  @doc false
  def clean_name(name) when is_binary(name) do
    case name |> String.trim() |> String.slice(0, @max_name) do
      "" -> "guest"
      name -> name
    end
  end

  def clean_name(_), do: "guest"

  defp clean_vec([x, y, z], far) when is_number(x) and is_number(y) and is_number(z) do
    [x, y] = Enum.map([x, y], &(&1 |> max(-far) |> min(far)))
    [x, y, z |> max(-32) |> min(32)]
  end

  defp clean_vec(_, _), do: [0, 0, 0]

  defp clean_aboard(on, [x, y, z])
       when is_integer(on) and on > 0 and is_number(x) and is_number(y) and is_number(z) do
    {on, Enum.map([x, y, z], &(&1 |> max(-@max_local) |> min(@max_local)))}
  end

  defp clean_aboard(_, _), do: {0, nil}

  defp clean_to([x, y], far) when is_number(x) and is_number(y) do
    Enum.map([x, y], &(&1 |> max(-far) |> min(far)))
  end

  defp clean_to(_, _), do: nil

  # The same motion as before, from about where it predicted they'd be: a
  # heartbeat everyone already agrees with.
  defp restated?(%{v: [pvx, pvy], to: to, on: on} = prev, %{v: [vx, vy], to: to, on: on} = motion, now)
       when abs(pvx - vx) <= @same_v and abs(pvy - vy) <= @same_v do
    {_, [px, py, pz]} = Lobby.frame(prev, now)
    [x, y, z] = if on > 0, do: motion.local, else: motion.at
    (px - x) * (px - x) + (py - y) * (py - y) <= @drift * @drift and abs(pz - z) <= 0.5
  end

  defp restated?(_, _, _), do: false

  # capped at @max_speed, so a client can't claim to fly (or fling cows)
  defp clean_velocity([vx, vy]) when is_number(vx) and is_number(vy) do
    speed = :math.sqrt(vx * vx + vy * vy)

    if speed > @max_speed,
      do: [vx / speed * @max_speed, vy / speed * @max_speed],
      else: [vx, vy]
  end

  defp clean_velocity(_), do: [0, 0]

  defp public(player, now) do
    {on, at} = Lobby.frame(player, now)

    player
    |> Map.take([:user_id, :name, :v, :to, :face, :animation, :character])
    |> Map.merge(%{
      vec: Lobby.position(player, now),
      on: on,
      local: if(on == 0, do: nil, else: at)
    })
  end

  defp clean_index(i) when is_integer(i) and i >= 0 and i <= @max_index, do: i
  defp clean_index(_), do: 0
end
