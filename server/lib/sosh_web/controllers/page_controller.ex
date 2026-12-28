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

  def api_hello(conn, _params) do
    json(conn, %{message: "Hello from Phoenix!"})
  end
end
