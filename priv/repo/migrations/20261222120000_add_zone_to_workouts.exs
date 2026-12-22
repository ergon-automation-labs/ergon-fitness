defmodule BotArmyFitness.Repo.Migrations.AddZoneToWorkouts do
  @moduledoc """
  A workout now says how much of it was spent at target, and how close it stayed.

  Both numbers were already being produced -- the session computes them -- and both were
  being carried in the workout `title` as prose (`EMOM 10 (7 min at target, score 60)`)
  because the table had no column for them. A number that only exists inside a sentence
  cannot be summed, compared, or read by the next surface that wants it, so a briefing
  had to parse English to find out what last time was.

  Defaults are `0`, not `NULL`, and that is a deliberate choice with a cost: an old row
  genuinely has no measurement, and `0` reads as "no time at target" rather than "not
  measured". The title still carries the sentence for human readers, and the lens labels
  an unmeasured entry by what it knows -- so the ambiguity lives in one place (the
  column) instead of in every reader. `NULL` would be more honest and would make every
  aggregate need `coalesce`; the session always writes a real number, so `0` only ever
  appears on rows that predate this column.
  """
  use Ecto.Migration

  def up do
    alter table(:workouts) do
      add_if_not_exists(:zone_seconds, :integer, default: 0, null: false)
      add_if_not_exists(:score, :integer, default: 0, null: false)
    end
  end

  def down do
    alter table(:workouts) do
      remove_if_exists(:zone_seconds, :integer)
      remove_if_exists(:score, :integer)
    end
  end
end
