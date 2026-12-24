defmodule BotArmyFitness.Schemas.GearSetup do
  @moduledoc """
  One row: where the cable machine is set up.

  `maxpro` is the catalog's word for the position (`"floor"` or `"wall"`), validated here
  against `BotArmyFitness.Gear.positions/0` rather than re-typed — the same rule
  `Schemas.WorkoutSet` follows for the movement vocabulary. A column that agreed with
  nothing would let a row say `"basement"` and every plan built from it would read the
  room's state as something the room cannot be.
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias BotArmyFitness.{ExerciseCatalog, Gear}

  @primary_key {:id, Ecto.UUID, autogenerate: true}

  schema "gear_setups" do
    field(:tenant_id, Ecto.UUID)
    # Which room this row is about. The cable position and the equipment list are both
    # facts about a place, so the row is keyed by the place: one house can be a floor day
    # at home and a kettlebell day at her wife's, and it is the same woman.
    field(:place, :string, default: "home")
    field(:maxpro, :string)
    field(:equipment, {:array, :string})

    timestamps()
  end

  @doc false
  def changeset(gear_setup, attrs) do
    gear_setup
    |> cast(attrs, [:tenant_id, :place, :maxpro, :equipment])
    |> validate_required([:tenant_id, :maxpro])
    |> validate_inclusion(:place, Gear.places())
    |> validate_inclusion(:maxpro, Gear.positions())
    |> validate_subset(:equipment, ExerciseCatalog.equipment_values())
    |> unique_constraint([:tenant_id, :place])
  end
end
