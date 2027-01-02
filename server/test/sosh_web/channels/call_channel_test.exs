defmodule SoshWeb.CallChannelTest do
  use SoshWeb.ChannelCase

  alias Sosh.{Calls, Chat, Friends}
  alias SoshWeb.{CallChannel, UserSocket}

  setup do
    Sosh.RateLimit.reset()
    a = user("caller")
    b = user("friend")
    {:ok, _} = Friends.request(a, b.handle)
    Friends.accept(b, a.handle)
    {:ok, c} = {:ok, Chat.conversation(a, b)}
    %{a: a, b: b, place: "dm:#{c.id}"}
  end

  defp user(handle) do
    n = System.unique_integer([:positive])
    Sosh.Repo.insert!(%Sosh.Accounts.User{handle: "#{handle}#{rem(n, 100_000)}", email: "#{handle}#{n}@example.com"})
  end

  # (ChannelCase's own signs the socket in first, and a call's never is)
  defp join_as_is(socket, channel, topic), do: Phoenix.ChannelTest.subscribe_and_join(socket, channel, topic)

  # At the door of the call at `place`.
  defp door(user, place) do
    {:ok, ticket} = Calls.ticket(user, place)
    {:ok, socket} = connect(UserSocket, %{"call_token" => ticket})
    join_as_is(socket, CallChannel, "call:" <> place)
  end

  defp enter(channel) do
    ref = push(channel, "enter", %{"agreed" => true})
    assert_reply(ref, :ok, %{id: id, people: people})
    {id, people}
  end

  test "nobody's in, or told of anybody coming, till they've agreed", %{a: a, b: b, place: place} do
    SoshWeb.Endpoint.subscribe(place)
    SoshWeb.Endpoint.subscribe("user:#{b.id}")
    {:ok, %{people: [], title: title, ice: [%{urls: [_ | _]}]}, ca} = door(a, place)
    assert title == "@" <> b.handle

    ref = push(ca, "enter", %{})
    assert_reply(ref, :error, %{reason: "not_agreed"})
    ref = push(ca, "signal", %{"to" => "x", "data" => "hi"})
    assert_reply(ref, :error, %{reason: "bad_request"})
    assert Calls.people(place) == []

    {_, []} = enter(ca)
    handle = a.handle
    assert_receive %{event: "call", payload: %{people: [^handle]}}
    assert_receive %{event: "calling", payload: %{place: ^place, from: ^handle}}
  end

  test "two are introduced, see what's on, and part", %{a: a, b: b, place: place} do
    {:ok, _, ca} = door(a, place)
    {ia, []} = enter(ca)
    {:ok, _, _waits} = door(b, place)
    {:ok, %{people: [%{id: ^ia, mic: false, cam: false}]}, cb} = door(b, place)
    {ib, [%{id: ^ia}]} = enter(cb)
    assert_push("entered", %{id: ^ib})
    both = [a.handle, b.handle]
    assert_push("waiting", %{people: ^both})

    push(cb, "signal", %{"to" => ia, "data" => "offer"})
    assert_push("signal", %{from: ^ib, data: "offer"})
    push(ca, "state", %{"mic" => true, "cam" => false})
    assert_push("state", %{id: ^ia, mic: true, cam: false})

    Process.unlink(cb.channel_pid)
    close(cb)
    assert_push("left", %{id: ^ib})
    assert Calls.handles(place) == [a.handle]
  end

  test "a ticket is for one place, and the call's socket is nobody anywhere else", %{a: a, place: place} do
    stranger = user("stranger")
    assert {:error, :forbidden} = Calls.ticket(stranger, place)
    assert {:error, :bad_place} = Calls.ticket(a, "room:0,0")

    {:ok, ticket} = Calls.ticket(a, place)
    {:ok, socket} = connect(UserSocket, %{"call_token" => ticket})
    assert {:error, %{reason: "forbidden"}} = join_as_is(socket, CallChannel, "call:dm:999999")
    assert {:error, %{reason: "signed_out"}} = join_as_is(socket, SoshWeb.UserChannel, "user:#{a.id}")
    assert {:error, %{reason: "signed_out"}} = join_as_is(socket, SoshWeb.DmChannel, place)

    {:ok, none} = connect(UserSocket, %{"call_token" => "junk"})
    assert {:error, %{reason: "forbidden"}} = join_as_is(none, CallChannel, "call:" <> place)
  end

  test "a server's owner can turn its calls off, for everyone in one too", %{a: a, b: b} do
    import Ecto.Query
    Sosh.Servers.seed()
    id = Sosh.Repo.one!(from s in Sosh.Social.Server, order_by: s.id, limit: 1, select: s.id)
    place = "server:#{id}"
    {:ok, _} = Sosh.Servers.join(a, id)
    {:ok, _} = Sosh.Servers.join(b, id)
    Sosh.Servers.give(id, a.handle)
    {:ok, _, cb} = door(b, place)
    enter(cb)
    {:ok, ticket} = Calls.ticket(b, place)

    assert {:error, :forbidden} = Sosh.Servers.update(b, id, %{"calls" => false})
    SoshWeb.Endpoint.subscribe(place)
    Process.unlink(cb.channel_pid)
    assert {:ok, %{calls: false}} = Sosh.Servers.update(a, id, %{"calls" => false})
    assert_receive %{event: "calls", payload: %{on: false}}
    assert_push("ended", %{reason: "calls_off"})
    assert_receive %{event: "call", payload: %{people: []}}

    # the owner neither, nor with a ticket from before
    assert {:error, :calls_off} = Calls.ticket(a, place)
    {:ok, socket} = connect(UserSocket, %{"call_token" => ticket})
    assert {:error, %{reason: "calls_off"}} = join_as_is(socket, CallChannel, "call:" <> place)

    # a new name leaves them off
    assert {:ok, %{calls: false}} = Sosh.Servers.update(a, id, %{"name" => "Quiet"})
    assert {:ok, %{calls: true}} = Sosh.Servers.update(a, id, %{"calls" => true})
    assert {:ok, _} = Calls.ticket(b, place)
  end

  test "no more than fit", %{a: a, place: place} do
    for _ <- 1..Calls.most() do
      {:ok, _, c} = door(a, place)
      enter(c)
    end

    {:ok, _, c} = door(a, place)
    ref = push(c, "enter", %{"agreed" => true})
    assert_reply(ref, :error, %{reason: "full"})
  end
end
