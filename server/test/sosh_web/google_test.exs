defmodule SoshWeb.GoogleTest do
  # Not async: the rate limiter and the config are app-wide.
  use SoshWeb.ConnCase

  alias Sosh.{Accounts, RateLimit, Servers}
  alias Sosh.Accounts.Google

  @verifier "a-verifier-only-the-client-that-began-it-knows"

  setup do
    Sosh.Players.reset()
    RateLimit.reset()
    Sosh.Sim.stop_all()
    Servers.seed()
    was = Application.get_env(:sosh, Google, [])
    on_exit(fn -> Application.put_env(:sosh, Google, was) end)
    Application.put_env(:sosh, Google, client_id: "us", client_secret: "hush")
    :ok
  end

  defp google_says(claims) do
    post = fn params ->
      send(self(), {:asked, params})
      {:ok, %{"id_token" => "h." <> Base.url_encode64(Jason.encode!(claims), padding: false) <> ".s"}}
    end

    Application.put_env(:sosh, Google, client_id: "us", client_secret: "hush", post: post)
  end

  # All the way round, as `client`: where the browser ends up.
  defp round_trip(claims, client \\ "client=web") do
    conn = get(build_conn(), "/auth/google?#{client}&challenge=#{Google.challenge(@verifier)}")
    q = URI.decode_query(URI.parse(redirected_to(conn)).query)

    google_says(
      Map.merge(
        %{
          "iss" => "https://accounts.google.com",
          "aud" => "us",
          "sub" => "g1",
          "nonce" => q["nonce"],
          "exp" => System.system_time(:second) + 60,
          "email" => "ada@gmail.com",
          "email_verified" => true
        },
        claims
      )
    )

    conn |> recycle() |> get("/auth/google/callback?code=x&state=#{q["state"]}") |> redirected_to()
  end

  defp code("/#google=" <> code), do: code
  defp finish(params), do: post(build_conn(), "/api/auth/google", params)

  test "someone new picks a handle, and is then known" do
    code = code(round_trip(%{}))
    assert_received {:asked, %{code_verifier: _, client_secret: "hush", redirect_uri: uri}}
    assert uri =~ "/auth/google/callback"

    assert %{"status" => "handle", "email" => "ada@gmail.com", "suggestion" => "ada"} =
             json_response(finish(%{code: code, verifier: @verifier}), 200)

    assert %{"error" => "invalid", "errors" => %{"handle" => _}} =
             json_response(finish(%{code: code, verifier: @verifier, handle: "a b"}), 422)

    assert %{"token" => _, "user" => %{"handle" => "ada_l", "confirmed" => true}} =
             json_response(finish(%{code: code, verifier: @verifier, handle: "ada_l"}), 200)

    # and next time, straight in, whatever their address is by then
    again = code(round_trip(%{"email" => "ada@else.org"}))
    assert %{"user" => %{"handle" => "ada_l"}} = json_response(finish(%{code: again, verifier: @verifier}), 200)

    # they've no password to sign in or guess with
    assert {:error, :bad_login} = Accounts.login("ada@gmail.com", "")
    assert {:error, :bad_login} = Accounts.change_password(Accounts.get_by_handle("ada_l"), "", "a new passphrase", nil)
  end

  test "the code is no use without the verifier" do
    code = code(round_trip(%{}))
    assert %{"error" => "google_failed"} = json_response(finish(%{code: code, verifier: "guess", handle: "eve"}), 422)
    assert %{"error" => "google_failed"} = json_response(finish(%{code: "junk", verifier: @verifier}), 422)
  end

  test "a callback this browser didn't begin goes nowhere" do
    assert redirected_to(get(build_conn(), "/auth/google/callback?code=x&state=y")) == "/#google_error=google_failed"
  end

  test "what Google says is checked" do
    for bad <- [%{"aud" => "them"}, %{"iss" => "https://evil.example"}, %{"nonce" => "old"}, %{"exp" => 1}] do
      assert round_trip(bad) == "/#google_error=google_failed"
    end

    assert round_trip(%{"email_verified" => false}) == "/#google_error=google_unverified"
  end

  test "each client gets its answer where it listens" do
    assert "sosh://signed-in?code=" <> _ = round_trip(%{}, "client=android")
    assert "http://127.0.0.1:4321/?code=" <> _ = round_trip(%{}, "client=desktop&port=4321")
    c = Google.challenge(@verifier)
    assert build_conn() |> get("/auth/google?client=desktop&port=80&challenge=#{c}") |> response(400)
    assert build_conn() |> get("/auth/google?client=web") |> response(400)
  end

  defp account(email, handle) do
    {:ok, u} = Accounts.register(%{"email" => email, "handle" => handle, "password" => "a long passphrase"})
    u
  end

  defp confirmed(u), do: Sosh.Repo.update!(Ecto.Changeset.change(u, confirmed_at: DateTime.utc_now(:second)))

  test "an account with the same Gmail address is theirs, password and all" do
    confirmed(account("ada@gmail.com", "ada"))
    code = code(round_trip(%{}))
    assert %{"user" => %{"handle" => "ada"}} = json_response(finish(%{code: code, verifier: @verifier}), 200)
    assert {:ok, _, _} = Accounts.login("ada@gmail.com", "a long passphrase")
  end

  test "one nobody confirmed loses the password whoever made it chose" do
    account("ada@gmail.com", "ada")
    code = code(round_trip(%{}))
    assert %{"user" => %{"handle" => "ada"}} = json_response(finish(%{code: code, verifier: @verifier}), 200)
    assert {:error, :bad_login} = Accounts.login("ada@gmail.com", "a long passphrase")
  end

  test "an address Google doesn't run isn't enough to take an account" do
    confirmed(account("ada@else.org", "ada"))
    code = code(round_trip(%{"email" => "ada@else.org"}))
    assert %{"error" => "email_in_use"} = json_response(finish(%{code: code, verifier: @verifier}), 409)
  end

  test "it's off until it's set up" do
    assert %{"google" => true} = build_conn() |> get("/api/auth/options") |> json_response(200)
    Application.put_env(:sosh, Google, client_id: nil, client_secret: nil)
    assert %{"google" => false} = build_conn() |> get("/api/auth/options") |> json_response(200)
    assert build_conn() |> get("/auth/google?client=web&challenge=#{Google.challenge("x")}") |> response(400)
  end

  test "the web page stays signed in by its cookie" do
    token = Accounts.new_session(confirmed(account("ada@gmail.com", "ada")))
    keep = fn conn, t -> conn |> put_req_header("content-type", "application/json") |> post("/web/session", Jason.encode!(%{token: t})) end
    assert build_conn() |> get("/web/session") |> json_response(200) == %{"user" => nil}
    assert build_conn() |> keep.("nope") |> json_response(401)

    conn = keep.(build_conn(), token)
    assert json_response(conn, 200)
    assert Enum.any?(get_resp_header(conn, "set-cookie"), &(&1 =~ "_sosh_key" and &1 =~ "HttpOnly"))
    assert %{"token" => ^token, "user" => %{"handle" => "ada"}} = conn |> recycle() |> get("/web/session") |> json_response(200)

    assert conn |> recycle() |> delete("/web/session") |> json_response(200)
    assert Accounts.session_user(token) == nil
    assert conn |> recycle() |> get("/web/session") |> json_response(200) == %{"user" => nil}
  end
end
