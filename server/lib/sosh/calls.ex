defmodule Sosh.Calls do
  @moduledoc """
  Voice and video calls: who's in which, and nothing of what's said. A call
  belongs to a chat (`{:server, id}` or `{:dm, id}`); sound and pictures go
  straight between the people in it (WebRTC), so each of them can see the
  others' IP addresses. That's why nobody is in a call, or introduced to
  anyone in it, until they've agreed to it (`SoshWeb.CallChannel` `enter`).

  The call itself is a web page, `/call` (client/web/call.js): over the
  game on the web, in a web view in the Android app, in the browser from the
  desktop app. It never has the session, only a ticket (`ticket/2`) for one
  person in one chat's calls.

  A process per person in a call (their channel) is watched here; when it
  goes, so do they. Whoever may see the chat hears who's in its call: `call`
  on `server:<id>` or `dm:<id>`, `%{place, people: [handle]}`. The other
  person of a DM is rung, `calling` on `user:<id>`, `%{place, from}`.
  """
  use GenServer

  alias Sosh.{Chat, RateLimit, Repo}
  alias Sosh.Accounts.User

  # everyone sends to everyone, so calls are small
  @most 8
  @ticket_age 4 * 3600

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  def most, do: @most

  # -- tickets

  @doc "A ticket for `user` to the calls of `place`, if they may call there."
  def ticket(%User{id: id} = user, place) when is_binary(place) do
    with {:ok, {kind, n} = where} <- parse(place),
         :ok <- may_join(user, where),
         do: {:ok, Phoenix.Token.sign(SoshWeb.Endpoint, "call ticket", {id, "#{kind}:#{n}"})}
  end

  def ticket(_, _), do: {:error, :bad_place}

  @doc """
  May `user` be in the calls of `where`? They must be able to chat there, and
  a server's owner can turn its calls off. `:ok` or `{:error, why}`.
  """
  def may_join(%User{} = user, where) do
    cond do
      not Chat.may_post?(user, where) -> {:error, :forbidden}
      not on?(where) -> {:error, :calls_off}
      true -> :ok
    end
  end

  defp on?({:server, id}), do: match?(%{calls: true}, Sosh.Servers.get(id))
  defp on?({:dm, _}), do: true

  @doc "Whose a ticket is and for where: `{:ok, {user_id, place}}` or `:error`."
  def redeem(ticket) when is_binary(ticket) do
    case Phoenix.Token.verify(SoshWeb.Endpoint, "call ticket", ticket, max_age: @ticket_age) do
      {:ok, {id, place}} -> {:ok, {id, place}}
      _ -> :error
    end
  end

  def redeem(_), do: :error

  @doc ~s|`"server:<id>"` or `"dm:<id>"` as `Sosh.Chat` names places.|
  def parse(place) do
    with [kind, id] when kind in ["server", "dm"] <- String.split(place, ":"),
         {id, ""} <- Integer.parse(id) do
      {:ok, {if(kind == "dm", do: :dm, else: :server), id}}
    else
      _ -> {:error, :bad_place}
    end
  end

  # -- who's in

  @doc "Who's in the call at `place`: `[%{id, handle, mic, cam}]`, first come first."
  def people(place), do: GenServer.call(__MODULE__, {:people, place})

  @doc "Their handles, each once: what the chat shows."
  def handles(place), do: place |> people() |> Enum.map(& &1.handle) |> Enum.uniq()

  @doc """
  `user` comes into the call at `place`, their channel `pid` watched.
  `{:ok, id, others}` (`id` is theirs for this visit) or `{:error, :full}`.
  """
  def enter(place, pid, %User{} = user), do: GenServer.call(__MODULE__, {:enter, place, pid, user})

  @doc "Pass `data` from `from` to `to`, both in the call at `place`."
  def signal(place, from, to, data), do: GenServer.cast(__MODULE__, {:signal, place, from, to, data})

  @doc "Whether `id`'s microphone and camera are on."
  def state(place, id, mic, cam), do: GenServer.cast(__MODULE__, {:state, place, id, mic, cam})

  @impl true
  def init(nil), do: {:ok, %{}}

  @impl true
  def handle_call({:people, place}, _, s), do: {:reply, s |> Map.get(place, []) |> Enum.map(&seen/1), s}

  def handle_call({:enter, place, pid, user}, _, s) do
    here = Map.get(s, place, [])

    cond do
      Enum.any?(here, &(&1.pid == pid)) ->
        {:reply, {:error, :already_in}, s}

      length(here) >= @most ->
        {:reply, {:error, :full}, s}

      true ->
        id = Base.url_encode64(:crypto.strong_rand_bytes(9))
        p = %{id: id, pid: pid, ref: Process.monitor(pid), user_id: user.id, handle: user.handle, mic: false, cam: false}
        tell(here, {:call, "entered", seen(p)})
        s = Map.put(s, place, here ++ [p])
        announce(place, s)
        if here == [], do: Task.start(fn -> ring(place, user) end)
        {:reply, {:ok, id, Enum.map(here, &seen/1)}, s}
    end
  end

  @impl true
  def handle_cast({:signal, place, from, to, data}, s) do
    here = Map.get(s, place, [])

    with %{} <- Enum.find(here, &(&1.id == from)),
         %{} = p <- Enum.find(here, &(&1.id == to)),
         do: tell([p], {:call, "signal", %{from: from, data: data}})

    {:noreply, s}
  end

  def handle_cast({:state, place, id, mic, cam}, s) do
    here = Map.get(s, place, [])

    if Enum.any?(here, &(&1.id == id)) do
      here = Enum.map(here, &if(&1.id == id, do: %{&1 | mic: mic, cam: cam}, else: &1))
      here |> Enum.reject(&(&1.id == id)) |> tell({:call, "state", %{id: id, mic: mic, cam: cam}})
      {:noreply, Map.put(s, place, here)}
    else
      {:noreply, s}
    end
  end

  @impl true
  def handle_info({:DOWN, ref, :process, _, _}, s) do
    case Enum.find(s, fn {_, here} -> Enum.any?(here, &(&1.ref == ref)) end) do
      {place, here} ->
        {[gone], left} = Enum.split_with(here, &(&1.ref == ref))
        tell(left, {:call, "left", %{id: gone.id}})
        s = if left == [], do: Map.delete(s, place), else: Map.put(s, place, left)
        announce(place, s)
        {:noreply, s}

      nil ->
        {:noreply, s}
    end
  end

  def handle_info(_, s), do: {:noreply, s}

  defp seen(p), do: Map.take(p, [:id, :handle, :mic, :cam])
  defp tell(people, msg), do: for(p <- people, do: send(p.pid, msg))

  # (a place is named as its chat's topic is)
  defp announce(place, s) do
    handles = s |> Map.get(place, []) |> Enum.map(& &1.handle) |> Enum.uniq()
    SoshWeb.Endpoint.broadcast(place, "call", %{place: place, people: handles})
  end

  # The first one into a DM's call rings the other, not too often.
  defp ring("dm:" <> id = place, user) do
    with {id, ""} <- Integer.parse(id),
         %{} = c <- Chat.get_conversation(id),
         :ok <- RateLimit.hit({:ring, user.id}, 6, :timer.minutes(1)) do
      other = if c.a_id == user.id, do: c.b_id, else: c.a_id
      SoshWeb.Endpoint.broadcast("user:#{other}", "calling", %{place: place, from: user.handle})
    end
  end

  defp ring(_, _), do: :ok

  @doc "What to call the call at `place`, for `user`."
  def title({:server, id}, _user) do
    case Sosh.Servers.get(id) do
      %{name: name} -> name
      nil -> "a call"
    end
  end

  def title({:dm, id}, user) do
    case Chat.get_conversation(id) do
      %{a_id: a, b_id: b} -> "@" <> (Repo.get(User, if(a == user.id, do: b, else: a)) || %{handle: "?"}).handle
      nil -> "a call"
    end
  end
end
