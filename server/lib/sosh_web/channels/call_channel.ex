defmodule SoshWeb.CallChannel do
  @moduledoc """
  `call:<place>` (`call:server:<id>`, `call:dm:<id>`): one person at the
  door of a call, then in it (`Sosh.Calls`). Only for a socket connected with
  a call ticket (`call_token`), only for its place, and only while its person
  may still chat there and its server has calls on.

  The join replies `%{title, handle, people, most, ice}` and changes
  nothing: nobody's told. `enter` `%{agreed: true}` goes in, replying `%{id,
  people}`; `agreed` is that they've been told everyone in the call can see
  their IP address, and the page asks it every time. Then `signal` {to,
  data} passes an introduction (an offer, an answer, a way to be reached) to
  one of the others, and `state` {mic, cam} says what's on.

  Server -> client: at the door, `waiting` `%{people: [handle]}` (who's in
  now); inside, `entered` and `left`, `signal` `%{from, data}`, `state`
  `%{id, mic, cam}`, and `ended` `%{reason}` before the channel closes
  (`removed`, or `calls_off`: the owner turned calls off).
  """
  use Phoenix.Channel

  alias Sosh.{Accounts, Calls}

  # an offer with every codec is some 10 KB
  @most_data 64_000

  def join("call:" <> place, _params, socket) do
    with {user_id, ^place} <- socket.assigns[:call] || {:error, :forbidden},
         {:ok, where} <- Calls.parse(place),
         %{} = user <- Accounts.get_user(user_id) || {:error, :signed_out},
         :ok <- Calls.may_join(user, where) do
      SoshWeb.Endpoint.subscribe("user:#{user.id}")
      SoshWeb.Endpoint.subscribe(place)

      reply = %{
        title: Calls.title(where, user),
        handle: user.handle,
        people: Calls.people(place),
        most: Calls.most(),
        ice: [%{urls: Application.get_env(:sosh, :stun)}]
      }

      {:ok, reply, assign(socket, place: place, where: where, user: user, call_id: nil)}
    else
      {:error, why} -> {:error, %{reason: to_string(why)}}
      _ -> {:error, %{reason: "forbidden"}}
    end
  end

  def handle_in("enter", %{"agreed" => true}, %{assigns: %{call_id: nil}} = socket) do
    %{place: place, where: where, user: user} = socket.assigns

    with :ok <- Calls.may_join(user, where),
         {:ok, id, people} <- Calls.enter(place, self(), user) do
      {:reply, {:ok, %{id: id, people: people}}, assign(socket, :call_id, id)}
    else
      {:error, why} -> {:reply, {:error, %{reason: to_string(why)}}, socket}
    end
  end

  def handle_in("enter", _, %{assigns: %{call_id: nil}} = socket),
    do: {:reply, {:error, %{reason: "not_agreed"}}, socket}

  def handle_in("signal", %{"to" => to, "data" => data}, %{assigns: %{call_id: id}} = socket)
      when is_binary(id) and is_binary(to) and is_binary(data) and byte_size(data) <= @most_data do
    Calls.signal(socket.assigns.place, id, to, data)
    {:noreply, socket}
  end

  def handle_in("state", %{"mic" => mic, "cam" => cam}, %{assigns: %{call_id: id}} = socket)
      when is_binary(id) and is_boolean(mic) and is_boolean(cam) do
    Calls.state(socket.assigns.place, id, mic, cam)
    {:noreply, socket}
  end

  def handle_in(_, _, socket), do: {:reply, {:error, %{reason: "bad_request"}}, socket}

  def handle_info({:call, event, payload}, socket) do
    push(socket, event, payload)
    {:noreply, socket}
  end

  # Still at the door: who's in there has changed. (The place's other news
  # is its chat's, and none of ours.)
  def handle_info(%Phoenix.Socket.Broadcast{event: "call", payload: %{people: handles}}, %{assigns: %{call_id: nil}} = socket) do
    push(socket, "waiting", %{people: handles})
    {:noreply, socket}
  end

  # The server's owner turned its calls off: everyone out, at the door too.
  def handle_info(%Phoenix.Socket.Broadcast{event: "calls", payload: %{on: false}}, socket) do
    push(socket, "ended", %{reason: "calls_off"})
    {:stop, :normal, socket}
  end

  # Kicked from the server this call is in: out of the call too.
  def handle_info(%Phoenix.Socket.Broadcast{topic: "user:" <> _, event: "removed", payload: %{server_id: id}}, socket) do
    if socket.assigns.where == {:server, id} do
      push(socket, "ended", %{reason: "removed"})
      {:stop, :normal, socket}
    else
      {:noreply, socket}
    end
  end

  def handle_info(_, socket), do: {:noreply, socket}
end
