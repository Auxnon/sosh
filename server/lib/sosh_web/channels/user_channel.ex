defmodule SoshWeb.UserChannel do
  @moduledoc """
  `user:<id>`: one signed-in account's own channel. The join replies with
  everything (`Sosh.Me.everything/1`).

  Server -> client (no payload unless given; refetch what changed):
    * `friends`, `servers` - lists changed
    * `dm` `%{conversation_id, from, message}` - a direct message
    * `gift` `%{message_id, from}` - items were sent to you
    * `bag` `%{bag}`, `character` `%{character}`
    * `crafting` `%{crafting}`, `stations` `%{stations}` - the recipes in
      progress and the station kinds in range changed
    * `hold` `%{item}` - the item in hand (nil for none), as one of the
      account's clients chose it, so the others (the app's pockets, the
      game) follow
    * `calling` `%{place, from}` - someone began a call in your DM
    * `shelf` `%{media}` - a picture of yours was kept
    * `removed` `%{server_id, universe}` - kicked or banned from a server

  Client -> server, replying `{:ok, ...}` or `{:error, %{reason}}`:
  `everything`, `character` {character}, `friend_add` / `friend_accept` /
  `friend_remove` {handle}, `join_server` / `leave_server` {id},
  `members` {id}, `member` {id, handle, action, role?} (approve, reject,
  kick, ban, unban, role), `invite` {id, handle}, `server_update` {id, name?,
  description?, policy?, calls?}, `dm_open` {handle} -> {conversation_id,
  messages}, `dm_post` {handle, body, gift?}, `enter` {id} (go to that
  server's universe) -> {universe, server}, `claim` / `cancel` / `delete`
  {id} (a message), `bag_swap` {a, b} (two slot indexes) -> {bag}, `bag` {move: [from, to]} |
  {split: [slot, n]} | {drop: slot} -> {bag} (see `Sosh.Me.bag_op/2`),
  `wallet` {deposit: slot} | {withdraw: n} -> {bag, wallet}, `hold`
  {item} (an item name or nil; not kept, only passed on), `crafting` ->
  {crafting, stations}, `set_crafting` {crafting} (a map of recipe =>
  {step, at}; see `Sosh.Players.clean_crafting/1`) -> {crafting} as saved,
  `craft` {step} (a hand step, or one at a station they're in reach of in
  a world, no stroke; `Sosh.Me.craft/2`) -> {step, item, n, score, how,
  furniture, bag}, `shelf` -> {media} (your pictures), `picture` {key} ->
  one as the game paints it (`Sosh.Media.small/1`), `media_ticket` and
  `call_ticket` {place} -> {ticket}, `logout`.
  """
  use Phoenix.Channel

  alias Sosh.{Accounts, Chat, Friends, Me, Servers}
  alias SoshWeb.AuthChannel

  def join("user:" <> id, _params, socket) do
    case socket.assigns[:account] do
      %{id: mine} = u when is_binary(id) ->
        if to_string(mine) == id,
          do: {:ok, Me.everything(u), socket},
          else: {:error, %{reason: "forbidden"}}

      _ ->
        {:error, %{reason: "signed_out"}}
    end
  end

  def handle_in(event, payload, socket) do
    me = Accounts.get_user(socket.assigns.account.id)
    socket = assign(socket, :account, me)
    {:reply, answer(event, payload, me, socket), socket}
  end

  defp answer("everything", _, me, _), do: {:ok, Me.everything(me)}

  # A picture or cart to attach to a message, for clients that can't make
  # an HTTP request (the game): `{data}` in base64, `name` optional.
  # A ticket for the web page around the game to share pictures into a chat
  # we may post in (`{place: "server:<id>"}` or `"dm:<id>"`): Sosh.Media.ticket.
  # Pictures for paintings: ours to pick from, and a ticket that only keeps one.
  defp answer("shelf", _, me, _), do: {:ok, %{media: Sosh.Media.shelf(me)}}

  defp answer("media_ticket", %{"place" => "shelf"}, me, _),
    do: {:ok, %{ticket: Sosh.Media.ticket(me, :shelf)}}

  # One picture as the game paints it, by its key: {w, h, ms, colors, frames}.
  defp answer("picture", %{"key" => key}, _, _), do: wrap(Sosh.Media.small(key), & &1)

  defp answer("media_ticket", %{"place" => place}, me, _) when is_binary(place) do
    with [kind, id] when kind in ["server", "dm"] <- String.split(place, ":"),
         {id, ""} <- Integer.parse(id),
         where = {String.to_existing_atom(kind), id},
         true <- Sosh.Chat.may_post?(me, where) do
      {:ok, %{ticket: Sosh.Media.ticket(me, where)}}
    else
      _ -> {:error, %{reason: "forbidden"}}
    end
  end

  # A ticket for the call page (client/web/call.js) to a chat's calls.
  defp answer("call_ticket", %{"place" => place}, me, _),
    do: wrap(Sosh.Calls.ticket(me, place), &%{ticket: &1, path: "/call"})

  defp answer("upload", %{"data" => b64} = p, me, _) when is_binary(b64) do
    case Base.decode64(b64, ignore: :whitespace) do
      {:ok, bytes} -> wrap(Sosh.Media.store(me, bytes, p["name"]), &%{media: Sosh.Media.view(&1)})
      :error -> {:error, %{reason: "bad_media"}}
    end
  end

  defp answer("character", %{"character" => c}, me, _),
    do: wrap(Me.set_character(me, c), &%{user: Me.user(&1)})

  defp answer("friend_add", %{"handle" => h}, me, _), do: wrap(Friends.request(me, h), &%{status: &1})
  defp answer("friend_accept", %{"handle" => h}, me, _), do: wrap(Friends.accept(me, h))
  defp answer("friend_remove", %{"handle" => h}, me, _), do: wrap(Friends.remove(me, h))
  defp answer("friends", _, me, _), do: {:ok, Friends.list(me)}

  defp answer("servers", _, me, _), do: {:ok, %{servers: Servers.list(me)}}
  defp answer("join_server", %{"id" => id}, me, _), do: wrap(Servers.join(me, id), &%{status: &1})
  defp answer("leave_server", %{"id" => id}, me, _), do: wrap(Servers.leave(me, id))

  defp answer("members", %{"id" => id}, me, _) do
    case Servers.get(id) do
      nil -> {:error, %{reason: "no_such_server"}}
      s -> {:ok, %{members: Servers.members(s, me.id)}}
    end
  end

  defp answer("member", %{"id" => id, "handle" => h, "action" => a} = p, me, _) do
    wrap(
      case a do
        "approve" -> Servers.approve(me, id, h)
        "reject" -> Servers.reject(me, id, h)
        "kick" -> Servers.kick(me, id, h)
        "ban" -> Servers.ban(me, id, h)
        "unban" -> Servers.unban(me, id, h)
        "role" -> Servers.set_role(me, id, h, p["role"])
        _ -> {:error, :no_such_action}
      end
    )
  end

  defp answer("invite", %{"id" => id, "handle" => h}, me, _), do: wrap(Servers.invite(me, id, h))

  defp answer("server_create", p, me, _),
    do: wrap(Servers.create(me, Map.take(p, ["name", "description", "policy", "kind"])), &%{server: Servers.public(&1)})

  defp answer("server_update", %{"id" => id} = p, me, _),
    do: wrap(Servers.update(me, id, Map.take(p, ["name", "description", "policy", "calls"])), &%{server: Servers.public(&1)})

  defp answer("dm_open", %{"handle" => h}, me, _) do
    case SoshWeb.Api.ChatController.conversation(me, h) do
      {:ok, c} -> {:ok, %{conversation_id: c.id, messages: Chat.dm_history(c.id, me)}}
      {:error, why} -> {:error, %{reason: to_string(why)}}
    end
  end

  # Go to a server's universe (on its home island, unless already there).
  # Someone in the wilderness is still in it: that's where they go.
  defp answer("enter", %{"id" => id}, me, _) do
    with %{} = s <- Servers.get(id) || {:error, :no_such_server},
         true <- Servers.can?(s, me.id, :enter) || {:error, :forbidden} do
      wild = Sosh.Wilderness.still_in(me.handle)
      {gx, gy} = u = wild || {s.gx, s.gy}
      if Sosh.Players.get(me.handle).universe != u, do: Sosh.Players.move(me.handle, u)
      {:ok, %{universe: [gx, gy], server: Servers.public(s)}}
    else
      {:error, why} -> {:error, %{reason: to_string(why)}}
    end
  end

  defp answer("dm_post", %{"handle" => h} = p, me, _) do
    case SoshWeb.Api.ChatController.conversation(me, h) do
      {:ok, c} -> wrap(Chat.post(me, {:dm, c.id}, p), &%{message: &1})
      {:error, why} -> {:error, %{reason: to_string(why)}}
    end
  end

  defp answer("bag_swap", %{"a" => a, "b" => b}, me, _), do: wrap(Me.bag_swap(me, a, b), &%{bag: &1})

  defp answer("bag", p, me, _), do: wrap(Me.bag_op(me, Me.bag_op_of(p)), &%{bag: &1})

  defp answer("wallet", p, me, _), do: wrap(Me.wallet(me, Me.wallet_op(p)), & &1)

  defp answer("crafting", _, me, _),
    do: {:ok, %{crafting: Sosh.Players.crafting(me.handle), stations: Sosh.Players.stations(me.handle)}}

  # What can be made and how (the catalog an `actions:gx,gy` join gives),
  # for a client that isn't in a world: the standalone book.
  defp answer("catalog", _, _, _), do: {:ok, %{catalog: Sosh.Universe.catalog()}}

  defp answer("set_crafting", %{"crafting" => c}, me, _) when is_map(c),
    do: wrap(Sosh.Players.set_crafting(me.handle, c), &%{crafting: &1})

  defp answer("craft", %{"step" => step}, me, _), do: wrap(Me.craft(me, step), & &1)

  defp answer("hold", %{"item" => item}, _, socket) when is_nil(item) or (is_binary(item) and byte_size(item) <= 32) do
    broadcast!(socket, "hold", %{item: item})
    {:ok, %{}}
  end

  defp answer("conversations", _, me, _), do: {:ok, %{conversations: Chat.conversations(me)}}
  defp answer("claim", %{"id" => id}, me, _), do: wrap(Chat.claim(me, id), &%{message: &1})
  defp answer("cancel", %{"id" => id}, me, _), do: wrap(Chat.cancel(me, id), &%{message: &1})
  defp answer("delete", %{"id" => id}, me, _), do: wrap(Chat.delete(me, id))

  defp answer("logout", _, _, socket) do
    Accounts.logout(socket.assigns.token)
    {:ok, %{}}
  end

  defp answer(_, _, _, _), do: {:error, %{reason: "bad_request"}}

  defp wrap(result, fun \\ fn _ -> %{} end)
  defp wrap(:ok, fun), do: {:ok, fun.(nil)}
  defp wrap({:ok, x}, fun), do: {:ok, fun.(x)}
  defp wrap({:error, why}, _), do: {:error, AuthChannel.error(why)}
end
