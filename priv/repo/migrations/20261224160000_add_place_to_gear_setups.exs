defmodule BotArmyFitness.Repo.Migrations.AddPlaceToGearSetups do
  @moduledoc """
  A room is a place, and the cable machine does not travel.

  `gear_setups` was one row per house: a cable position and one equipment list. That is
  true at home and false at her wife's, where the kettlebell and the floor are all there
  is. The row's key becomes `(tenant_id, place)`, the existing rows become `home`, and
  `maxpro` stays a column because the position at home is still a real fact.

  The old unique index on `tenant_id` is dropped in the same breath: two places would
  otherwise be a conflict the store could never resolve, and a table that says "one row
  per house" while the code writes two is a table that answers wrong.
  """

  use Ecto.Migration

  def change do
    alter table(:gear_setups) do
      add_if_not_exists(:place, :string, null: false, default: "home")
    end

    drop_if_exists(unique_index(:gear_setups, [:tenant_id]))
    create_if_not_exists(unique_index(:gear_setups, [:tenant_id, :place]))
  end
end
