defmodule Sosh.Accounts.Google do
  @moduledoc """
  Signing in with Google: plain OpenID Connect, straight between this
  server and Google. It's on when `GOOGLE_CLIENT_ID` and
  `GOOGLE_CLIENT_SECRET` are set (`config/runtime.exs`).

  `SoshWeb.GoogleController` runs the flow. `authorize_url/2` is where the
  browser goes; Google sends it back with a code, which `profile/3` trades
  for who they are. The answer comes from Google itself over TLS, so the id
  token's signature needn't be checked (OpenID Connect Core, 3.1.3.7), only
  what it says.
  """
  require Logger

  @authorize "https://accounts.google.com/o/oauth2/v2/auth"
  @token "https://oauth2.googleapis.com/token"
  @issuers ["https://accounts.google.com", "accounts.google.com"]

  defp config, do: Application.get_env(:sosh, __MODULE__, [])

  def on?, do: config()[:client_id] not in [nil, ""] and config()[:client_secret] not in [nil, ""]

  @doc "Where to send the browser. `flow` has our `state`, `nonce` and PKCE `verifier`."
  def authorize_url(flow, redirect_uri) do
    @authorize <>
      "?" <>
      URI.encode_query(%{
        client_id: config()[:client_id],
        redirect_uri: redirect_uri,
        response_type: "code",
        scope: "openid email",
        state: flow.state,
        nonce: flow.nonce,
        code_challenge: challenge(flow.verifier),
        code_challenge_method: "S256",
        prompt: "select_account"
      })
  end

  @doc "The S256 challenge of a PKCE verifier."
  def challenge(verifier), do: Base.url_encode64(:crypto.hash(:sha256, verifier), padding: false)

  @doc """
  Trade Google's `code` for `{:ok, %{sub, email, owns_email}}` or `{:error,
  :google_failed | :google_unverified}`. `owns_email` is whether Google runs
  that address (Gmail or Workspace), so can vouch for whose it is today.
  """
  def profile(code, flow, redirect_uri) do
    params = %{
      code: code,
      client_id: config()[:client_id],
      client_secret: config()[:client_secret],
      redirect_uri: redirect_uri,
      grant_type: "authorization_code",
      code_verifier: flow.verifier
    }

    with {:ok, %{"id_token" => jwt}} <- (config()[:post] || (&post/1)).(params),
         {:ok, claims} <- claims(jwt) do
      check(claims, flow.nonce)
    else
      why ->
        # (an answer with a token in it never gets here)
        Logger.warning("google sign-in: #{inspect(why)}")
        {:error, :google_failed}
    end
  end

  @doc false
  def check(c, nonce) do
    cond do
      c["aud"] != config()[:client_id] or c["iss"] not in @issuers or c["nonce"] != nonce or
        not is_integer(c["exp"]) or c["exp"] < System.system_time(:second) or
          not is_binary(c["sub"]) ->
        {:error, :google_failed}

      c["email_verified"] not in [true, "true"] or not is_binary(c["email"]) ->
        {:error, :google_unverified}

      true ->
        email = String.downcase(c["email"])
        owns = String.ends_with?(email, "@gmail.com") or is_binary(c["hd"])
        {:ok, %{sub: c["sub"], email: email, owns_email: owns}}
    end
  end

  defp claims(jwt) do
    with [_, body, _] <- String.split(jwt, "."),
         {:ok, json} <- Base.url_decode64(body, padding: false),
         {:ok, %{} = c} <- Jason.decode(json) do
      {:ok, c}
    else
      _ -> {:error, :bad_id_token}
    end
  end

  defp post(params) do
    req =
      Finch.build(
        :post,
        @token,
        [{"content-type", "application/x-www-form-urlencoded"}],
        URI.encode_query(params)
      )

    case Finch.request(req, Sosh.Finch, receive_timeout: 10_000) do
      {:ok, %{status: 200, body: body}} -> Jason.decode(body)
      {:ok, %{status: s, body: body}} -> {:error, {s, String.slice(body, 0, 200)}}
      {:error, e} -> {:error, Exception.message(e)}
    end
  end
end
