defmodule SoshWeb do
  @moduledoc """
  The entrypoint for defining your web interface, such
  as controllers, components, channels, and so on.

  This can be used in your application as:

      use SoshWeb, :controller
      use SoshWeb, :html

  The definitions below will be executed for every controller,
  component, etc, so keep them short and clean, focused
  on imports, uses and aliases.

  Do NOT define functions inside the quoted expressions
  below. Instead, define additional modules and import
  those modules here.
  """

  # The Petrichor64 web build (client/README.md) is served from the root:
  # the engine's wasm + glue, its <petrichor-64> element, its VM worker and
  # audio worklet, and the packed sosh game it fetches at /game.game.png
  # (engine.json: the engine that game needs, for the desktop app).
  # The page itself (sosh's client/web/index.html) is the catch-all's.
  def static_paths,
    do:
      ~w(assets fonts images favicon.ico robots.txt models
         Petrichor64.js Petrichor64_bg.wasm petrichor64-element.js worker.js
         synth-worklet.js worklet-polyfill.js petrichor_synth.js petrichor_synth_bg.wasm
         gamepad.js recover.js latency.js bridge.js bridge-worker.js signin.js signin.css call.js call.css play.js game.game.png engine.json)

  def router do
    quote do
      use Phoenix.Router, helpers: false

      # Import common connection and controller functions to use in pipelines
      import Plug.Conn
      import Phoenix.Controller
      import Phoenix.LiveView.Router
    end
  end

  def channel do
    quote do
      use Phoenix.Channel
    end
  end

  def controller do
    quote do
      use Phoenix.Controller,
        formats: [:html, :json],
        layouts: [html: SoshWeb.Layouts]

      use Gettext, backend: SoshWeb.Gettext

      import Plug.Conn

      unquote(verified_routes())
    end
  end

  def live_view do
    quote do
      use Phoenix.LiveView,
        layout: {SoshWeb.Layouts, :app}

      unquote(html_helpers())
    end
  end

  def live_component do
    quote do
      use Phoenix.LiveComponent

      unquote(html_helpers())
    end
  end

  def html do
    quote do
      use Phoenix.Component

      # Import convenience functions from controllers
      import Phoenix.Controller,
        only: [get_csrf_token: 0, view_module: 1, view_template: 1]

      # Include general helpers for rendering HTML
      unquote(html_helpers())
    end
  end

  defp html_helpers do
    quote do
      # Translation
      use Gettext, backend: SoshWeb.Gettext

      # HTML escaping functionality
      import Phoenix.HTML
      # Core UI components
      import SoshWeb.CoreComponents

      # Shortcut for generating JS commands
      alias Phoenix.LiveView.JS

      # Routes generation with the ~p sigil
      unquote(verified_routes())
    end
  end

  def verified_routes do
    quote do
      use Phoenix.VerifiedRoutes,
        endpoint: SoshWeb.Endpoint,
        router: SoshWeb.Router,
        statics: SoshWeb.static_paths()
    end
  end

  @doc """
  When used, dispatch to the appropriate controller/live_view/etc.
  """
  defmacro __using__(which) when is_atom(which) do
    apply(__MODULE__, which, [])
  end
end
