defmodule SoshWeb.GoogleController do
  @moduledoc """
  "Continue with Google", for the web page and both apps
  (`Sosh.Accounts.Google` does the talking).

  1. The client makes a random `verifier`, keeps it, and opens
     `/auth/google?client=web|android|desktop&challenge=<its S256>` in a
     browser (the apps in the system's; `desktop` adds `port`, where it
     listens on this machine).
  2. Google signs them in and sends the browser to `/auth/google/callback`.
  3. That sends it on to the client with a `code` (or an `error`): the web
     page's fragment, the Android app's `sosh://signed-in`, or
     `http://127.0.0.1:<port>/`.
  4. The client trades it at `POST /api/auth/google` `{code, verifier}` for
     a session, as any sign-in. Someone new gets `{status: "handle", email,
     suggestion}` instead: ask, and send the same again with `handle`.

  The code is no use without the verifier, so a link someone else started, or
  another app listening for `sosh://`, gets nowhere.
  """
  use SoshWeb, :controller

  import SoshWeb.Api.Json, only: [ok: 2, error: 2]
  alias Sosh.{Accounts, Me}
  alias Sosh.Accounts.Google
  alias SoshWeb.Api.AuthPlug

  @salt "google handoff"
  # long enough to think of a handle
  @code_secs 15 * 60

  def options(conn, _), do: ok(conn, %{google: Google.on?()})

  def start(conn, params) do
    with true <- Google.on?() || {:error, :google_off},
         {:ok, to} <- client(params),
         %{"challenge" => c} when is_binary(c) and byte_size(c) == 43 <- params do
      flow = %{state: random(), nonce: random(), verifier: random(), to: to, challenge: c}

      conn
      |> put_session(:google, flow)
      |> redirect(external: Google.authorize_url(flow, redirect_uri()))
    else
      {:error, why} -> conn |> put_status(400) |> text("Can't sign in with Google: #{why}")
      _ -> conn |> put_status(400) |> text("Can't sign in with Google: bad request")
    end
  end

  def callback(conn, params) do
    flow = get_session(conn, :google)
    conn = delete_session(conn, :google)

    cond do
      flow == nil or not is_binary(params["state"]) or
          not Plug.Crypto.secure_compare(params["state"], flow.state) ->
        # not one we started in this browser
        redirect(conn, to: "/#google_error=google_failed")

      is_binary(params["code"]) ->
        case Google.profile(params["code"], flow, redirect_uri()) do
          {:ok, who} ->
            code = Phoenix.Token.encrypt(SoshWeb.Endpoint, @salt, Map.put(who, :challenge, flow.challenge))
            back(conn, flow.to, %{code: code})

          {:error, why} ->
            back(conn, flow.to, %{error: why})
        end

      true ->
        # they thought better of it
        back(conn, flow.to, %{error: :google_cancelled})
    end
  end

  def finish(conn, %{"code" => code, "verifier" => v} = params) when is_binary(code) and is_binary(v) do
    with {:ok, who} <- Phoenix.Token.decrypt(SoshWeb.Endpoint, @salt, code, max_age: @code_secs),
         true <- Plug.Crypto.secure_compare(Google.challenge(v), who.challenge),
         {:ok, user, token} <- Accounts.google_login(who, params["handle"], AuthPlug.caller(conn)) do
      Me.signed_in(user)
      ok(conn, Me.session(user, token))
    else
      {:new, suggestion} ->
        {:ok, %{email: email}} = Phoenix.Token.decrypt(SoshWeb.Endpoint, @salt, code, max_age: @code_secs)
        ok(conn, %{status: "handle", email: email, suggestion: suggestion})

      {:error, why} when why in [:expired, :invalid, :missing] ->
        error(conn, :google_failed)

      {:error, why} ->
        error(conn, why)

      false ->
        error(conn, :google_failed)
    end
  end

  def finish(conn, _), do: error(conn, :google_failed)

  defp client(%{"client" => "web"}), do: {:ok, :web}
  defp client(%{"client" => "android"}), do: {:ok, :android}

  defp client(%{"client" => "desktop", "port" => p}) when is_binary(p) do
    case Integer.parse(p) do
      {n, ""} when n in 1024..65_535 -> {:ok, {:desktop, n}}
      _ -> {:error, :bad_port}
    end
  end

  defp client(_), do: {:error, :bad_client}

  defp back(conn, :web, %{code: c}), do: redirect(conn, to: "/#google=" <> c)
  defp back(conn, :web, %{error: e}), do: redirect(conn, to: "/#google_error=#{e}")

  defp back(conn, :android, answer),
    do: redirect(conn, external: "sosh://signed-in?" <> URI.encode_query(answer))

  defp back(conn, {:desktop, port}, answer),
    do: redirect(conn, external: "http://127.0.0.1:#{port}/?" <> URI.encode_query(answer))

  defp redirect_uri, do: SoshWeb.Endpoint.url() <> "/auth/google/callback"
  defp random, do: Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
end
