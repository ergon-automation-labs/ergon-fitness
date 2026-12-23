defmodule BotArmyFitness.Repo.Migrations.CreateHrBeats do
  @moduledoc """
  One row per strap notification, on the time-series cluster.

  The table is a TimescaleDB **hypertable** partitioned on `at` with one-day chunks. That
  is the whole reason this lives in a separate database: the queries this table exists for
  are windows (`time_bucket`, `count(*) WHERE at BETWEEN`), the rows are never updated
  except to name the workout they belong to, and a plain table in the OLTP database would
  put a few hundred thousand appends a year in the way of every workout query.

  No primary key: a beat is identified by its session and its time, and a hypertable
  requires every unique index to include the partition column. `(session_id, at)` is that
  identity -- which also makes a replayed beat a no-op rather than a second beat.

  `workout_id` is null at insert and filled in once the session logs its workout. A
  session that crashed before logging leaves its beats here under `session_id`: the
  observation survives the claim, and a reader can say "there were beats and no workout"
  instead of showing nothing.
  """
  use Ecto.Migration

  def up do
    create table(:hr_beats, primary_key: false) do
      add(:session_id, :uuid, null: false)
      add(:workout_id, :uuid)
      add(:tenant_id, :uuid)
      add(:at, :timestamptz, null: false)
      # A measurement, not a count: the strap reports `86.0`, and rounding at the door
      # would make two different readings the same beat.
      add(:bpm, :real, null: false)
      add(:rr_ms, {:array, :smallint})
    end

    execute("SELECT create_hypertable('hr_beats', 'at', chunk_time_interval => interval '1 day')")

    create(unique_index(:hr_beats, [:session_id, :at]))
    create(index(:hr_beats, [:tenant_id, "at DESC"]))
    create(index(:hr_beats, [:workout_id]))
  end

  def down do
    drop(table(:hr_beats))
  end
end
