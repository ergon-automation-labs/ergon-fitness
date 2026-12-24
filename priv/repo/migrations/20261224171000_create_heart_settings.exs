defmodule BotArmyFitness.Repo.Migrations.CreateHeartSettings do
  @moduledoc """
  Whether the house wants its heart rate kept all day.

  One row per tenant, in the ledger's own database: it is a decision, not a measurement,
  and it must survive a restart of the bot and of the series cluster. A host that has never
  written this row keeps beating -- see `BotArmyFitness.HeartKeep`.
  """
  use Ecto.Migration

  def change do
    create table(:heart_settings, primary_key: false) do
      add(:id, :uuid, primary_key: true)
      add(:tenant_id, :uuid, null: false)
      add(:keep, :boolean, null: false, default: true)
      add(:paused_at, :utc_datetime_usec)

      timestamps()
    end

    create(unique_index(:heart_settings, [:tenant_id]))
  end
end
