import Config

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/sosh start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :sosh, SoshWeb.Endpoint, server: true
end

# The oldest Android and desktop apps this server still talks to (unset:
# any); older ones are told to update (Sosh.Clients).
config :sosh, :min_client,
  %{"android" => System.get_env("SOSH_MIN_ANDROID"), "desktop" => System.get_env("SOSH_MIN_DESKTOP")}
  |> Map.reject(fn {_, v} -> v in [nil, ""] end)

# Calls go straight between people; a STUN server only tells each of them
# their own address. Comma separated.
config :sosh,
       :stun,
       (System.get_env("SOSH_STUN") || "stun:stun.l.google.com:19302,stun:stun.cloudflare.com:3478")
       |> String.split(",", trim: true)

if url = System.get_env("SOSH_DOWNLOAD_URL"), do: config(:sosh, :download_url, url)

if config_env() == :prod do
  # The database: DATABASE_URL (ecto://USER:PASS@HOST/DATABASE), or its parts,
  # which is what the NixOS deploy passes (no URL-escaping the password).
  repo =
    case System.get_env("DATABASE_URL") do
      nil ->
        [
          hostname: System.get_env("DB_HOST") || "localhost",
          port: String.to_integer(System.get_env("DB_PORT") || "5432"),
          username: System.get_env("DB_USER") || "sosh",
          password:
            System.get_env("DB_PASSWORD") || System.get_env("POSTGRES_PASSWORD") ||
              raise("set DATABASE_URL, or DB_PASSWORD (and DB_HOST, DB_USER, DB_NAME)"),
          database: System.get_env("DB_NAME") || "sosh"
        ]

      url ->
        [url: url]
    end

  config :sosh, Sosh.Repo,
         repo ++ [pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10")]

  # The secret key base is used to sign/encrypt cookies and other secrets.
  # A default value is used in config/dev.exs and config/test.exs but you
  # want to use a different value for prod and you most likely don't want
  # to check this value into version control, so we use an environment
  # variable instead.
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  host = System.get_env("PHX_HOST") || "sosh.makeavoy.com"
  port = String.to_integer(System.get_env("PORT") || "4000")

  # Where to listen: every interface by default (inside a container the
  # deploy publishes it on 127.0.0.1 only); PHX_IP=127.0.0.1 to keep it local.
  ip =
    case :inet.parse_address(String.to_charlist(System.get_env("PHX_IP") || "::")) do
      {:ok, ip} -> ip
      _ -> raise "PHX_IP is not an IP address"
    end

  config :sosh, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  # Behind a reverse proxy (site-delta, Cloudflare) rate limits go by the
  # address it passes in x-real-ip (SoshWeb.ClientIP).
  config :sosh, :trust_proxy, System.get_env("TRUST_PROXY") in ~w(1 true yes)

  config :sosh, SoshWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    http: [ip: ip, port: port],
    secret_key_base: secret_key_base

  # "Continue with Google" shows once these are set (deploy/README.md)
  config :sosh, Sosh.Accounts.Google,
    client_id: System.get_env("GOOGLE_CLIENT_ID"),
    client_secret: System.get_env("GOOGLE_CLIENT_SECRET")

  # How many worlds people may make: each, and all together (every one takes
  # some of the server's memory)
  config :sosh, Sosh.Servers,
    each: String.to_integer(System.get_env("SOSH_WORLDS_EACH") || "3"),
    all: String.to_integer(System.get_env("SOSH_WORLDS_ALL") || "200")

  # Email (sign-up and password codes). With SMTP_HOST it goes out by SMTP;
  # without, it's only logged, codes included, so a fresh deploy can still
  # confirm accounts from `journalctl -u podman-sosh`.
  config :sosh,
         :mail_from,
         {System.get_env("MAIL_FROM_NAME") || "sosh",
          System.get_env("MAIL_FROM") || "no-reply@#{host}"}

  if smtp = System.get_env("SMTP_HOST") do
    smtp_port = String.to_integer(System.get_env("SMTP_PORT") || "587")

    config :sosh, Sosh.Mailer,
      adapter: Swoosh.Adapters.SMTP,
      relay: smtp,
      port: smtp_port,
      username: System.get_env("SMTP_USERNAME"),
      password: System.get_env("SMTP_PASSWORD"),
      auth: if(System.get_env("SMTP_USERNAME"), do: :always, else: :never),
      # 465 is TLS from the start; anything else upgrades with STARTTLS
      ssl: smtp_port == 465,
      tls: if(smtp_port == 465, do: :never, else: :always),
      tls_options: [
        verify: :verify_peer,
        cacerts: :public_key.cacerts_get(),
        server_name_indication: String.to_charlist(smtp),
        depth: 99
      ],
      retries: 2
  else
    config :sosh, Sosh.Mailer, adapter: Swoosh.Adapters.Logger, level: :info, log_full_email: true
  end

  # ## SSL Support
  #
  # To get SSL working, you will need to add the `https` key
  # to your endpoint configuration:
  #
  #     config :sosh, SoshWeb.Endpoint,
  #       https: [
  #         ...,
  #         port: 443,
  #         cipher_suite: :strong,
  #         keyfile: System.get_env("SOME_APP_SSL_KEY_PATH"),
  #         certfile: System.get_env("SOME_APP_SSL_CERT_PATH")
  #       ]
  #
  # The `cipher_suite` is set to `:strong` to support only the
  # latest and more secure SSL ciphers. This means old browsers
  # and clients may not be supported. You can set it to
  # `:compatible` for wider support.
  #
  # `:keyfile` and `:certfile` expect an absolute path to the key
  # and cert in disk or a relative path inside priv, for example
  # "priv/ssl/server.key". For all supported SSL configuration
  # options, see https://hexdocs.pm/plug/Plug.SSL.html#configure/1
  #
  # We also recommend setting `force_ssl` in your config/prod.exs,
  # ensuring no data is ever sent via http, always redirecting to https:
  #
  #     config :sosh, SoshWeb.Endpoint,
  #       force_ssl: [hsts: true]
  #
  # Check `Plug.SSL` for all available options in `force_ssl`.

  # ## Configuring the mailer
  #
  # In production you need to configure the mailer to use a different adapter.
  # Also, you may need to configure the Swoosh API client of your choice if you
  # are not using SMTP. Here is an example of the configuration:
  #
  #     config :sosh, Sosh.Mailer,
  #       adapter: Swoosh.Adapters.Mailgun,
  #       api_key: System.get_env("MAILGUN_API_KEY"),
  #       domain: System.get_env("MAILGUN_DOMAIN")
  #
  # For this example you need include a HTTP client required by Swoosh API client.
  # Swoosh supports Hackney and Finch out of the box:
  #
  #     config :swoosh, :api_client, Swoosh.ApiClient.Hackney
  #
  # See https://hexdocs.pm/swoosh/Swoosh.html#module-installation for details.
end
