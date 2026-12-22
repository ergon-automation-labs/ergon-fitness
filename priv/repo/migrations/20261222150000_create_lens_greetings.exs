defmodule BotArmyFitness.Repo.Migrations.CreateLensGreetings do
  @moduledoc """
  The day the glasses said hello, as a row.

  Whether the welcome is still owed is a fact about the lens, and until now it was kept
  as `~/.cache/g2/intro.json` on the machine that serves the page. That file was wrong in
  two ways at once: it is *state* (deleting it makes tomorrow greet you again, which is a
  change in behaviour, the one test a file in a cache directory can fail), and it was
  kept by an escript that has no home of its own rather than by the bot that already owns
  every other fact about her training.

  So it becomes a row here, beside the log it is a comment on. One row per greeting
  given, keyed by the day, which makes marking twice in one morning a no-op instead of a
  second greeting — the unique index is the rule, not a convention a caller must
  remember.

  `build` is the pane's version, for the same reason every other row in this bot carries
  enough to explain itself: "greeted on 2026-12-22" is a fact, and "greeted by 0.1.22" is
  the same fact with the thing that did it still attached.
  """

  use Ecto.Migration

  def change do
    create table(:lens_greetings, primary_key: false) do
      add(:id, :uuid, primary_key: true)
      add(:tenant_id, :uuid, null: false)
      add(:day, :date, null: false)
      add(:build, :string)

      timestamps()
    end

    create(unique_index(:lens_greetings, [:tenant_id, :day]))
  end
end
