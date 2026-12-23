defmodule BotArmyFitness.SeriesRepo do
  @moduledoc """
  The time-series database: beats, and nothing you would ever update.

  `BotArmyFitness.Repo` holds the ledger -- workouts, sessions, greetings -- rows that are
  created, corrected and read back. A heart beat is the opposite shape: append-only,
  time-ordered, never edited, and interesting only in windows ("how much of the session
  was inside 118-140"). Those are exactly the questions TimescaleDB answers with
  `time_bucket` and chunking, and exactly the questions that do not belong in a database
  that is also running `UPDATE workouts SET zone_seconds = ...`.

  So this is a **second cluster**, not a second schema: `ergon_fitness` on the
  time-series Postgres (default port 30001). Resolved through `RuntimeDbConfig` with
  `generic: "TIMESCALE"`, so a bot that falls through to `DATABASE_*` cannot silently
  write beats into the OLTP server and have them look like rows.

  Two repos in one process means **no transaction spans them**. That is why the raw beat
  is written here and the *derived* number is written to `workouts` at finish: the
  observation and the claim are separate facts, and a reader never has to join across
  two databases to draw a screen.
  """
  use Ecto.Repo,
    otp_app: :bot_army_fitness,
    adapter: Ecto.Adapters.Postgres
end
