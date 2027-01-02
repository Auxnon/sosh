defmodule SoshWeb.UserSocket do
  @moduledoc """
  One connection. It's signed in by a session token (`Sosh.Accounts`):
  the `token` socket param, or, for the Android app's embedded world view,
  `sosh-token/<token>` in its user agent (a web view can't add socket
  params the game didn't write), with `sosh-enter/<server id>` for the
  server to open (`auth:lobby` `whoami` hands both to the game, and that
  it's in the app, `app`, so it leaves the chat to the app's own). Without
  one the connection can only use
  `auth:lobby`, to sign in or up and get a token to reconnect with.

  A call's page (client/web/call.js) connects with a ticket instead
  (`call_token`, `Sosh.Calls`): signed out as far as everything else goes,
  it can only join that one place's `call:` channel.

  Every connection also gets a fresh `user_id`: who it is in a universe
  (`Sosh.Sim`, `Sosh.Lobby`), since the same account could connect twice.
  """
  use Phoenix.Socket

  channel "auth:*", SoshWeb.AuthChannel
  channel "user:*", SoshWeb.UserChannel
  channel "server:*", SoshWeb.ServerChannel
  channel "dm:*", SoshWeb.DmChannel
  channel "room:*", SoshWeb.RoomChannel
  channel "actions:*", SoshWeb.ActionChannel
  channel "call:*", SoshWeb.CallChannel

  @impl true
  def connect(params, socket, connect_info) do
    token = params["token"] || ua_token(connect_info[:user_agent])
    user = token && Sosh.Accounts.session_user(token)

    call =
      case user == nil && Sosh.Calls.redeem(params["call_token"]) do
        {:ok, call} -> call
        _ -> nil
      end

    socket =
      socket
      |> assign(:connection_id, UUID.uuid4())
      |> assign(:user_id, UUID.uuid4())
      |> assign(:account, user)
      |> assign(:token, user && token)
      |> assign(:call, call)
      |> assign(:caller, SoshWeb.ClientIP.from_connect_info(connect_info))
      |> assign(:enter, ua_enter(connect_info[:user_agent]))
      |> assign(:app, ua_token(connect_info[:user_agent]) != nil)

    {:ok, socket}
  end

  defp ua_token(ua) when is_binary(ua) do
    case Regex.run(~r/sosh-token\/([A-Za-z0-9_-]{20,})/, ua) do
      [_, t] -> t
      _ -> nil
    end
  end

  defp ua_token(_), do: nil

  # The app's world view also says which server to open: `sosh-enter/<id>`.
  defp ua_enter(ua) when is_binary(ua) do
    case Regex.run(~r/sosh-enter\/(\d{1,12})/, ua) do
      [_, id] -> String.to_integer(id)
      _ -> nil
    end
  end

  defp ua_enter(_), do: nil

  # Signed-in sockets are `account:<id>`, so signing out everywhere
  # (`SoshWeb.Endpoint.broadcast("account:<id>", "disconnect", %{})`) closes them.
  @impl true
  def id(%{assigns: %{account: %{id: id}}}), do: "account:#{id}"
  def id(%{assigns: %{call: {id, _}}}), do: "account:#{id}"
  def id(_), do: nil

  @doc "The signed-in account on a channel's socket, or nil."
  def account(socket), do: socket.assigns[:account]
end
