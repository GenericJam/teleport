import Config

# Register the Repo so Mix tasks (mix ecto.create, mix ecto.migrate) can
# discover it. The actual database path is configured at runtime in
# Teleport.Repo.init/2 via the MOB_DATA_DIR environment variable.
config :teleport, ecto_repos: [Teleport.Repo]

# Wire the Repo into Mob.ScreenState so screens using `vsn:` get automatic
# state persistence. Remove this line to disable screen state persistence.
config :mob, :repo, Teleport.Repo

# The signaling Worker (server/), as `wrangler deploy` printed it.
config :teleport, :signal_url, "https://teleport.teleport-signal.workers.dev"
