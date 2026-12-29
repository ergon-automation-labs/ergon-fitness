import Config

# Test configuration uses mocks instead of real database stores
config :bot_army_fitness, :workout_store, BotArmyFitness.WorkoutStoreMock
config :bot_army_fitness, :goal_store, BotArmyFitness.GoalStoreMock
config :bot_army_fitness, :workout_set_store, BotArmyFitness.WorkoutSetStoreMock
config :bot_army_fitness, :gear_setup_store, BotArmyFitness.GearSetupStoreMock
# The beats are on the time-series cluster, which a test run does not have, so the default
# store is the one that says so. Tests that are *about* the beats install
# `BotArmyFitness.HrStoreMock` themselves; making every session test answer "what is
# zone_seconds" would be a fixture standing in for a fact (`not_running`).
config :bot_army_fitness, :hr_store, BotArmyFitness.HrStore.Null
config :bot_army_fitness, :house_stop, BotArmyFitness.HouseStopMock

# Test against Kubernetes PostgreSQL (via NodePort)
# Uses same configuration as production, just with test database
config :bot_army_fitness, BotArmyFitness.Repo,
  database: System.get_env("BOT_ARMY_FITNESS_DB_NAME", "bot_army_fitness_test"),
  hostname: System.get_env("BOT_ARMY_FITNESS_DB_HOST", "localhost"),
  port: String.to_integer(System.get_env("BOT_ARMY_FITNESS_DB_PORT", "5432")),
  username: System.get_env("BOT_ARMY_FITNESS_DB_USER", "postgres"),
  password: System.get_env("BOT_ARMY_FITNESS_DB_PASSWORD", "postgres"),
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: 1
