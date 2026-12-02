defmodule BotArmyFitness.Repo.Migrations.AddEquipmentToGearSetups do
  use Ecto.Migration

  def change do
    alter table(:gear_setups) do
      # What is around right now, by equipment value. NULL means the whole gym: a house
      # that has never checked anything off is a house with everything in it.
      add(:equipment, {:array, :string})
    end
  end
end
