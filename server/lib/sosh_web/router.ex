defmodule SoshWeb.Router do
  use SoshWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {SoshWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
  end

  # the web page's own requests: just the session cookie
  pipeline :web do
    plug :fetch_session
    plug :put_secure_browser_headers
  end

  pipeline :api do
    plug :accepts, ["json"]
    plug SoshWeb.Api.ClientPlug
  end

  # apps too old for this server are told to update (Sosh.Clients)
  pipeline :client do
    plug SoshWeb.Api.ClientPlug
  end

  pipeline :signed_in do
    plug SoshWeb.Api.AuthPlug
  end

  # The account API (JSON). Signing in answers a token; everything under
  # :signed_in wants it as `Authorization: Bearer <token>`.
  scope "/api", SoshWeb.Api do
    pipe_through :api

    get "/client", ClientController, :show
    post "/auth/register", AuthController, :register
    post "/auth/confirm", AuthController, :confirm
    post "/auth/resend", AuthController, :resend
    post "/auth/login", AuthController, :login
    post "/auth/forgot", AuthController, :forgot
    post "/auth/reset", AuthController, :reset
  end

  # Signing in with Google (SoshWeb.GoogleController): how to begin and
  # finish, as part of the API, and the browser's part between
  scope "/api", SoshWeb do
    pipe_through :api
    get "/auth/options", GoogleController, :options
    post "/auth/google", GoogleController, :finish
  end

  scope "/auth", SoshWeb do
    pipe_through :web
    get "/google", GoogleController, :start
    get "/google/callback", GoogleController, :callback
  end

  scope "/web", SoshWeb do
    pipe_through :web
    get "/session", WebSessionController, :show
    post "/session", WebSessionController, :create
    delete "/session", WebSessionController, :delete
  end

  scope "/api", SoshWeb.Api do
    pipe_through [:api, :signed_in]

    delete "/auth/session", AuthController, :logout
    post "/auth/password", AuthController, :password

    get "/me", MeController, :show
    put "/me/character", MeController, :character
    get "/me/bag", MeController, :bag
    post "/me/bag", MeController, :arrange
    post "/me/wallet", MeController, :wallet

    get "/friends", FriendController, :index
    post "/friends", FriendController, :create
    post "/friends/:handle/accept", FriendController, :accept
    delete "/friends/:handle", FriendController, :delete

    get "/servers", ServerController, :index
    post "/servers", ServerController, :create
    patch "/servers/:id", ServerController, :update
    get "/servers/:id/members", ServerController, :members
    post "/servers/:id/join", ServerController, :join
    post "/servers/:id/leave", ServerController, :leave
    post "/servers/:id/invite", ServerController, :invite
    post "/servers/:id/members/:handle/:action", ServerController, :member

    get "/servers/:id/messages", ChatController, :server_index
    post "/servers/:id/messages", ChatController, :server_create
    get "/dms", ChatController, :dms
    get "/dms/:handle/messages", ChatController, :dm_index
    post "/dms/:handle/messages", ChatController, :dm_create
    post "/messages/:id/claim", ChatController, :claim
    post "/messages/:id/cancel", ChatController, :cancel
    delete "/messages/:id", ChatController, :delete
    patch "/messages/:id", ChatController, :update
    post "/messages/:id/react", ChatController, :react
    post "/messages/:id/pin", ChatController, :pin
  end

  # Pictures and carts shared in chat: uploaded with the API, served by key
  scope "/api", SoshWeb do
    pipe_through [:client, :signed_in]
    post "/media", MediaController, :create
  end

  scope "/api", SoshWeb do
    post "/media/shared", MediaController, :shared
  end

  scope "/media", SoshWeb do
    get "/:key", MediaController, :show
  end

  # A universe's map, its server's banner
  scope "/map", SoshWeb do
    get "/:at", MapController, :show
  end

  # A shared cart running on its own, fenced off from the rest of sosh
  scope "/play", SoshWeb do
    get "/worker.js", PlayController, :worker
    get "/:key", PlayController, :show
  end

  scope "/api", SoshWeb do
    pipe_through :api
    get "/hello", PageController, :api_hello
  end

  # Enable LiveDashboard and Swoosh mailbox preview in development
  if Application.compile_env(:sosh, :dev_routes) do
    # If you want to use the LiveDashboard in production, you should put
    # it behind authentication and allow only admins to access it.
    # If your application does not have an admins-only section yet,
    # you can use Plug.BasicAuth to set up some basic authentication
    # as long as you are also using SSL (which you should anyway).
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: SoshWeb.Telemetry
      forward "/mailbox", Plug.Swoosh.MailboxPreview
    end
  end

  # Everything else is the game (the dev routes go above it, or it would
  # catch /dev too)
  scope "/", SoshWeb do
    pipe_through :browser
    # get "/assets/*path", :not_found
    get "/privacy", PageController, :privacy
    get "/call", PageController, :call_page
    get "/download", PageController, :download
    get "/*path", PageController, :index
  end

  # scope "/", SoshWeb do
  #   pipe_through :browser
  #
  #   get "/", PageController, :home
  # end

  # Other scopes may use custom stacks.
  # scope "/api", SoshWeb do
  #   pipe_through :api
  # end
end
