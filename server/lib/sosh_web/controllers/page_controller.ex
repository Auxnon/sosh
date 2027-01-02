defmodule SoshWeb.PageController do
  use SoshWeb, :controller

  def home(conn, _params) do
    # The home page is often custom made,
    # so skip the default app layout.
    render(conn, :home, layout: false)
  end

  def index(conn, _params) do
    # render(conn, :index, layout: false)
    html(conn, File.read!(Application.app_dir(:sosh, "priv/static/index.html")))
  end

  # client/web/privacy.html; Google sign-in's consent screen links here
  def privacy(conn, _params) do
    html(conn, File.read!(Application.app_dir(:sosh, "priv/static/privacy.html")))
  end

  # client/web/download.html: the apps, from the newest GitHub release
  def download(conn, _params) do
    html(conn, File.read!(Application.app_dir(:sosh, "priv/static/download.html")))
  end

  # client/web/call.html: a call, for whoever has a ticket after the `#`
  # (Sosh.Calls). It can reach this server and nobody else's scripts; the
  # people in the call are reached by WebRTC, which a policy doesn't cover.
  @call_policy "default-src 'none'; script-src 'self'; style-src 'self'; font-src 'self'; " <>
                 "img-src 'self' data:; media-src 'self' blob:; connect-src 'self'; base-uri 'none'; " <>
                 "form-action 'none'; frame-ancestors 'self'"

  def call_page(conn, _params) do
    conn
    |> put_resp_header("content-security-policy", @call_policy)
    |> put_resp_header("referrer-policy", "no-referrer")
    |> put_resp_header("permissions-policy", "camera=(self), microphone=(self)")
    |> html(File.read!(Application.app_dir(:sosh, "priv/static/call.html")))
  end

  def api_hello(conn, _params) do
    json(conn, %{message: "Hello from Phoenix!"})
  end
end
