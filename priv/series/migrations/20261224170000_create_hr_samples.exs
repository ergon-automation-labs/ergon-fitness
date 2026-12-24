defmodule BotArmyFitness.Repo.Migrations.CreateHrSamples do
  @moduledoc """
  Every beat the strap reported all day, whether or not a session was open.

  `hr_beats` answers "how did the workout go" and has a `session_id` on every row. That is
  the wrong shape for a Tuesday afternoon: there is no session to hang an all-day beat on,
  and inventing one would put a fake workout in front of every query that counts them. So
  the all-day stream gets its own table and no session column at all.

  A row is identified by **when it was measured, not when it arrived**: `(tenant_id, at)`
  is unique, so the two nodes may both hear one beat and only the first insert lands. The
  same index is what makes a replayed beat a no-op.

  `rr_ms` is the beat-to-beat intervals the strap gave with that reading, `nil` when it gave
  none -- the gap stays a gap, and nothing here fills it. `contact` is the strap's own word
  for whether it was on a body, kept because "no contact" is a fact a reader needs in order
  to believe a gap rather than an outage.
  """
  use Ecto.Migration

  def up do
    create table(:hr_samples, primary_key: false) do
      add(:tenant_id, :uuid, null: false)
      add(:at, :timestamptz, null: false)
      add(:bpm, :real, null: false)
      add(:rr_ms, {:array, :smallint})
      add(:contact, :boolean)
      add(:source, :text)
    end

    execute(
      "SELECT create_hypertable('hr_samples', 'at', chunk_time_interval => interval '1 day')"
    )

    create(unique_index(:hr_samples, [:tenant_id, :at]))
    create(index(:hr_samples, [:at], where: "contact IS NULL"))
  end

  def down do
    drop(table(:hr_samples))
  end
end
