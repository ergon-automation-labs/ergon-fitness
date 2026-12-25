defmodule BotArmyFitness.Repo.Migrations.CreateRingTables do
  @moduledoc """
  What the ring says, apart from what the strap says.

  The strap sends a beat a second and the ring sends one reading and an hourly summary, so a
  ring reading in `hr_samples` would be averaged with beats it was never measured beside.

  The numbers are nullable because a forgotten row keeps its instant and loses its numbers:
  the ring sends the whole day again at the next sync, and a deleted row would come back.
  """
  use Ecto.Migration

  def change do
    create table(:ring_readings, primary_key: false) do
      add(:tenant_id, :uuid, null: false)
      add(:at, :timestamptz, null: false)
      add(:bpm, :smallint)
      add(:battery, :smallint)
      add(:read_at, :timestamptz, null: false)
    end

    create(unique_index(:ring_readings, [:tenant_id, :at]))

    create table(:ring_hours, primary_key: false) do
      add(:tenant_id, :uuid, null: false)
      add(:at, :timestamptz, null: false)
      add(:avg, :smallint)
      add(:max, :smallint)
      add(:min, :smallint)
      add(:read_at, :timestamptz, null: false)
    end

    create(unique_index(:ring_hours, [:tenant_id, :at]))
  end
end
