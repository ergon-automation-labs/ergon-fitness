defmodule BotArmyFitness.Repo.Migrations.CreateExternalHealth do
  @moduledoc """
  Measurements that came from outside this house: Google Health today.

  The gateway polls on a six-hour timer and asks for the same rolling window each
  time, so the same sleep record arrives four times a day. That is why this table
  has a unique index on `(tenant_id, metric, source, measured_at)` and why the
  writer inserts with `on_conflict: :nothing`: a poll is a *re-read*, not a new
  fact, and a table that counts polls measures the poller instead of the body.

  `value` is a map because the upstream answer is not one shape: a sleep bucket
  and a weight point disagree about almost everything except that they happened
  at a time. Storing the upstream payload keeps the shape in one place — the
  gateway — instead of teaching this table every metric's schema.

  `measured_at` is when the body did the thing, `inserted_at` is when we learned
  about it. They are different questions and a single timestamp cannot answer
  both.
  """
  use Ecto.Migration

  def change do
    create table(:external_health, primary_key: false) do
      add(:id, :uuid, primary_key: true)
      add(:tenant_id, :uuid, null: false)
      add(:metric, :string, null: false)
      add(:source, :string, null: false, default: "google_health")
      add(:value, :map, null: false)
      add(:measured_at, :utc_datetime_usec, null: false)

      timestamps()
    end

    create(unique_index(:external_health, [:tenant_id, :metric, :source, :measured_at]))
    create(index(:external_health, [:tenant_id, :metric, :measured_at]))
  end
end
