defmodule Sosh.Wilderness do
  @moduledoc """
  The wilderness: where people land who fall from islands with no sea below
  them (a universe of kind `"land"`). Forest that grows as they walk into
  it, animals, and after six minutes a great beast; all of that is
  `native/universe/src/wild.rs` and `sim/wilds.rs`. This decides which
  wilderness someone lands in, and what becomes of them and it after.

  Each wilderness is a universe of kind `"wild"` far off the grid
  (`Universes.wild?/1`), so it runs, saves and is joined like any other
  (`Sosh.Sim`, `room:` and `actions:gx,gy`), but it has no neighbours, map
  or server.

  **Falling** (`fall/4`). Whoever fell from the same universe within the
  last 30 seconds is joined where they went. Otherwise, one time in ten,
  it's a wilderness other people are in right now, whatever universe they
  fell from. Otherwise sometimes one that was left standing, else a new one.

  **Leaving.** `Sosh.Players` remembers where someone fell from and the bag
  they had (`enter_wild/4`). On the balloon home (`escape/3`) they go back
  with everything; dead (`died/2`) they go back without what they found,
  but for the first slots of the bag and bound items
  (`items::after_death`). Closing the game is neither: they're still in
  there, and come back to it if it's still standing. If it isn't, they
  never made it out (`still_in/1`).

  **After.** Once everyone has left one it's gone, one time in two; the
  rest are left standing for someone else to land in.
  """
  use GenServer
  import Ecto.Query, only: [from: 2]

  alias Sosh.{Chunk, Lobby, Players, Repo, Sim, UniverseRecord, Universes}

  @together_ms 30_000
  @stranger 0.1
  @leftover 0.3
  @gone 0.5
  # someone who was sent to one may still be on their way in
  @landing_ms 20_000
  # most left standing
  @keep 20

  def start_link(_), do: GenServer.start_link(__MODULE__, [], name: __MODULE__)

  @doc """
  `user` (named `name`) at `at` [x, y, z] has fallen from universe `u`;
  `from` is where they last stood. `{:ok, wilderness}`, which they're in
  now, or `{:error, reason}` if there's something under them after all.
  """
  def fall(u, user, name, at, from) do
    with %{kind: "land"} <- Universes.get(u) || {:error, "no_such_universe"},
         {:ok, at} <- vec(at),
         :ok <- Sim.falling(u, user, at) do
      from =
        case vec(from) do
          {:ok, from} -> if apart(from, at) < 8, do: from
          _ -> nil
        end

      to = GenServer.call(__MODULE__, {:pick, u}, 15_000)

      with :ok <- Players.enter_wild(name, to, u, from), do: {:ok, to}
    else
      %{} -> {:error, "sea_below"}
      {:error, _} = e -> e
    end
  end

  @doc "`user` leaves wilderness `u` on the balloon home, with all they have: `{:ok, universe}`."
  def escape(u, user, name) do
    with :ok <- Sim.by_balloon(u, user),
         {:ok, to, _lost, _bag} <- Players.leave_wild(name, :alive),
         do: {:ok, to}
  end

  @doc """
  `name` died: back where they fell from, without what they found.
  `{:ok, universe, [[item, count]]}`, what they lost.
  """
  def died(name) do
    with {:ok, to, lost, bag} <- Players.leave_wild(name, :dead) do
      case Sosh.Accounts.get_by_handle(name) do
        %{id: id} -> SoshWeb.Endpoint.broadcast("user:#{id}", "bag", %{bag: Players.bag_json(bag)})
        nil -> :ok
      end

      {:ok, to, lost}
    end
  end

  @doc """
  The wilderness `name` is still in, or nil. Someone whose wilderness went
  without them never got out of it: they're back home, as if they'd died.
  """
  def still_in(name) do
    case Players.get(name) do
      %{wild: nil} ->
        nil

      %{universe: u} ->
        if Universes.exists?(u) do
          u
        else
          died(name)
          nil
        end
    end
  end

  @doc "Everyone has left wilderness `u` (its `Sosh.Sim` says so, once each time)."
  def emptied(u), do: GenServer.cast(__MODULE__, {:emptied, u})

  @doc "The next rolls (0..1) it makes, instead of random ones. For tests."
  def rig(rolls), do: GenServer.call(__MODULE__, {:rig, rolls})

  @doc "Forget everything. For tests."
  def reset, do: GenServer.call(__MODULE__, :reset)

  # -- server

  defp fresh, do: %{recent: %{}, sent: %{}, kept: MapSet.new(), rolls: []}

  @impl true
  def init(_), do: {:ok, fresh(), {:continue, :load}}

  # The ones left standing when the server last stopped.
  @impl true
  def handle_continue(:load, state) do
    if Application.get_env(:sosh, Universes, [])[:boot] != false do
      kept = for u <- Universes.list(), Universes.wild?(u), into: MapSet.new(), do: u
      {:noreply, %{state | kept: kept}}
    else
      {:noreply, state}
    end
  end

  @impl true
  def handle_call({:pick, from}, _, state) do
    now = Lobby.now()
    {to, state} = pick(from, now, state)
    {:ok, _} = Sim.ensure(to)

    state = %{
      state
      | recent: Map.put(state.recent, from, {to, now}),
        sent: Map.put(state.sent, to, now),
        kept: MapSet.delete(state.kept, to)
    }

    {:reply, to, state}
  end

  def handle_call({:rig, rolls}, _, state), do: {:reply, :ok, %{state | rolls: rolls}}
  def handle_call(:reset, _, _), do: {:reply, :ok, fresh()}

  @impl true
  def handle_cast({:emptied, u}, state) do
    cond do
      Lobby.list(u) != [] or not Universes.exists?(u) ->
        {:noreply, state}

      Lobby.now() - Map.get(state.sent, u, Lobby.now() - @landing_ms) < @landing_ms ->
        {:noreply, %{state | kept: MapSet.put(state.kept, u)}}

      true ->
        {roll, state} = roll(state)

        if roll < @gone or MapSet.size(state.kept) >= @keep do
          delete(u)

          {:noreply,
           %{
             state
             | kept: MapSet.delete(state.kept, u),
               sent: Map.delete(state.sent, u),
               recent: Map.reject(state.recent, fn {_, {w, _}} -> w == u end)
           }}
        else
          {:noreply, %{state | kept: MapSet.put(state.kept, u)}}
        end
    end
  end

  defp pick(from, now, state) do
    with {to, at} when now - at <= @together_ms <- state.recent[from],
         true <- Universes.exists?(to) do
      {to, state}
    else
      _ ->
        {stranger, state} = roll(state)
        busy = if stranger < @stranger, do: busy(), else: []

        if busy != [] do
          {Enum.random(busy), state}
        else
          {left, state} = roll(state)
          kept = if left < @leftover, do: Enum.filter(state.kept, &Universes.exists?/1), else: []
          {if(kept != [], do: Enum.random(kept), else: create()), state}
        end
    end
  end

  # Wildernesses with someone in them now.
  defp busy, do: for(%{universe: u} <- Lobby.list(), Universes.wild?(u), uniq: true, do: u)

  defp create do
    u = Universes.wild_spot()
    if Universes.exists?(u), do: create(), else: (Universes.create(u, "wild"); u)
  end

  defp delete({gx, gy} = u) do
    Sim.stop(u)
    Repo.delete_all(from c in Chunk, where: c.gx == ^gx and c.gy == ^gy)
    Repo.delete_all(from r in UniverseRecord, where: r.gx == ^gx and r.gy == ^gy)
  end

  defp roll(%{rolls: [r | rest]} = state), do: {r, %{state | rolls: rest}}
  defp roll(state), do: {:rand.uniform(), state}

  defp vec([x, y, z]) when is_number(x) and is_number(y) and is_number(z), do: {:ok, {x * 1.0, y * 1.0, z * 1.0}}
  defp vec(_), do: {:error, "invalid_position_format"}

  defp apart({ax, ay, _}, {bx, by, _}), do: :math.sqrt((ax - bx) * (ax - bx) + (ay - by) * (ay - by))
end
