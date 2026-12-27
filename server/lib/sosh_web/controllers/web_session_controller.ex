defmodule SoshWeb.WebSessionController do
  @moduledoc """
  Staying signed in on the web. The page (client/web/signin.js) signs in
  with the API and keeps its session token here, in the `HttpOnly` session
  cookie, where no script can read it at rest; `show` hands it back when the
  page loads again. Other sites can't read the answer (no CORS) nor post to
  it (JSON, and `SameSite`).
  """
  use SoshWeb, :controller

  alias Sosh.{Accounts, Me}

  def show(conn, _) do
    token = get_session(conn, :account)

    case token && Accounts.session_user(token) do
      nil -> conn |> delete_session(:account) |> put_resp_header("cache-control", "no-store") |> json(%{user: nil})
      user -> conn |> put_resp_header("cache-control", "no-store") |> json(Me.session(user, token))
    end
  end

  def create(conn, %{"token" => token}) when is_binary(token) do
    with ["application/json" <> _] <- get_req_header(conn, "content-type"),
         %{} <- Accounts.session_user(token) do
      conn |> configure_session(renew: true) |> put_session(:account, token) |> json(%{ok: true})
    else
      _ -> conn |> put_status(401) |> json(%{error: "signed_out"})
    end
  end

  def create(conn, _), do: conn |> put_status(400) |> json(%{error: "bad_request"})

  # Signed out: here, and the session itself, should the game not have got
  # that far.
  def delete(conn, _) do
    Accounts.logout(get_session(conn, :account))
    conn |> delete_session(:account) |> json(%{ok: true})
  end
end
