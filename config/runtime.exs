import Config

# Runtime configuration — evaluated when the app starts, not at compile time
# This allows environment variables set by launchd/Salt to be read properly

if config_env() != :test do
  alias BotArmyLibraryRuntime.Ecto.RuntimeDbConfig

  db_config =
    RuntimeDbConfig.resolve("BOT_ARMY_FITNESS", database: "ergon_fitness_dev", port: 30003)

  config(
    :bot_army_fitness,
    BotArmyFitness.Repo,
    Keyword.merge(db_config,
      pool_size: RuntimeDbConfig.pool_size("BOT_ARMY_FITNESS", 10),
      ssl: false
    )
  )

  # The beats. A second cluster, resolved through its own tier so it cannot fall through
  # to `DATABASE_HOST` and write time series into the OLTP server: `generic: "TIMESCALE"`
  # reads `TIMESCALE_HOST` / `TIMESCALE_PORT` (30001 by default), and
  # `BOT_ARMY_FITNESS_SERIES_DB_*` overrides any single field for this bot.
  config(
    :bot_army_fitness,
    BotArmyFitness.SeriesRepo,
    Keyword.merge(
      RuntimeDbConfig.resolve("BOT_ARMY_FITNESS_SERIES",
        generic: "TIMESCALE",
        database: "ergon_fitness",
        port: 30001
      ),
      pool_size: RuntimeDbConfig.pool_size("BOT_ARMY_FITNESS_SERIES", 5),
      ssl: false
    )
  )
end

# NATS connection.
#
# BotArmyLibraryRuntime.NATS.Connection resolves servers in this order:
# explicit opts -> this app config -> NATS_PORT in the environment -> the
# fail-safe default of the dev broker (localhost:4223). It DOES read
# NATS_HOST/NATS_PORT itself (Connection.servers_from_env/0), but app config
# beats the environment, so this block is what decides where the bot goes and
# a bot that omits it lands on the dev broker no matter what the plist says.
# Deploy plists opt a bot into production with NATS_PORT=4222 (fail-safe policy:
# unset env means 4223, the quiet dev broker).
#
# The environment read here is not only the shell's: config/config.exs loads a
# repo-root .env with System.put_env/2, so a value in .env overrides one the
# process was started with -- including NATS_PORT=42991 on a test run. A test
# suite that looks hermetic can therefore be talking to the live broker. See
# docs/runbooks/KNOWN_ISSUE_DOTENV_IN_VM_OVERRIDES_THE_TEST_BROKER.md.
#
# A test run cannot choose production, whatever the shell says. App config beats the
# environment, so the `:test` branch below overrides an exported `NATS_PORT=4222` instead
# of obeying it. On 2026-12-15 a `make test-all` with `NATS_PORT=4222` exported pointed
# every bot suite at the live broker and published the handler tests' `outcomes.*`
# events — this bot wrote 22 `workout_log_invalid` and 2 `workout_log_failed` rows that
# the fleet's activity axis recorded as a day of real work.
if config_env() == :test do
  config :bot_army_library_runtime, :nats,
    servers: [{"localhost", 4223}],
    ping_interval: 5000,
    max_reconnect_attempts: 3,
    reconnect_delay_ms: 100
else
  nats_host = System.get_env("NATS_HOST", "localhost")
  nats_port = System.get_env("NATS_PORT", "4223") |> String.to_integer()

  config :bot_army_library_runtime, :nats,
    servers: [{nats_host, nats_port}],
    ping_interval: 5000,
    max_reconnect_attempts: 3,
    reconnect_delay_ms: 100
end
