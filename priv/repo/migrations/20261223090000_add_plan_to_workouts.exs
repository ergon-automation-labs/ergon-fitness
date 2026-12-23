defmodule BotArmyFitness.Repo.Migrations.AddPlanToWorkouts do
  @moduledoc """
  A workout now carries the plan it ran, not only the numbers it produced.

  Every reader of the log has had to guess or re-invent the thing being measured. The
  session knows its window, its length and (since this release) its steps, and it threw
  all three away at the door: `zone_seconds` without the window it was counted against,
  a `title` with the minutes inside the sentence, and no way for the next session to say
  "same plan again" without a page deciding what "same" means.

  `plan` is `jsonb` and holds:

      {"minutes": 10, "zone": {"lo": 110, "hi": 140},
       "steps": [{"name": "TGU 5/side", "seconds": 60}, {"name": "rest", "seconds": 15}]}

  Nullable, and genuinely so: rows written before this migration have no plan, and a
  workout logged by hand from Discord has no session behind it. A `{}` default would say
  "a plan with nothing in it", which is the one thing this column must never mean.
  """
  use Ecto.Migration

  def up do
    alter table(:workouts) do
      add_if_not_exists(:plan, :map)
    end
  end

  def down do
    alter table(:workouts) do
      remove_if_exists(:plan, :map)
    end
  end
end
