defmodule BotArmyFitness.CoachTargetsTest do
  use ExUnit.Case
  @moduletag :core

  alias BotArmyFitness.{Coach, ExerciseCatalog, Gear}

  @today ~D[2026-12-02]
  @gear Gear.state(%{})

  defp push_a, do: Enum.find(Coach.sessions(), &(&1["value"] == "push_a"))

  defp worked(session) do
    session["slots"] |> Enum.flat_map(& &1["works"]) |> MapSet.new()
  end

  test "every group the session works is a target, in the catalog's reading order" do
    session = push_a()
    targets = Coach.targets(session, %{}, @gear, ExerciseCatalog.equipment_values(), @today)

    assert Enum.map(targets, & &1["group"]) ==
             Enum.filter(ExerciseCatalog.groups(), &MapSet.member?(worked(session), &1))
  end

  test "a movement appears under a group only when its piece is around" do
    targets = Coach.targets(push_a(), %{}, @gear, ["dumbbells"], @today)

    for target <- targets, line <- target["movements"] do
      assert ExerciseCatalog.equipment_for(line["value"]) == "dumbbells"
    end
  end

  test "a group with nothing around is empty and names the pieces that would reach it" do
    targets = Coach.targets(push_a(), %{}, @gear, [], @today)

    assert Enum.all?(targets, &(&1["movements"] == []))

    for target <- targets do
      assert target["needs"] != []
      assert Enum.all?(target["needs"], &ExerciseCatalog.equipment_value?/1)
    end
  end

  test "a group is done once a movement that works it has its newest set dated today" do
    history = %{
      "cable_chest_press" => [%{"date" => "2026-12-02", "load_value" => 12, "amount" => 10}]
    }

    targets = Coach.targets(push_a(), history, @gear, ExerciseCatalog.equipment_values(), @today)
    chest = Enum.find(targets, &(&1["group"] == "chest"))

    assert chest["done"] == true
    # The press also works the triceps, so that group is done too; side shoulders is not.
    assert Enum.find(targets, &(&1["group"] == "triceps"))["done"] == true
    assert Enum.find(targets, &(&1["group"] == "side_delts"))["done"] == false
  end

  test "a set from another day does not finish the group" do
    history = %{
      "cable_chest_press" => [%{"date" => "2026-12-01", "load_value" => 12, "amount" => 10}]
    }

    targets = Coach.targets(push_a(), history, @gear, ExerciseCatalog.equipment_values(), @today)

    assert Enum.all?(targets, &(&1["done"] == false))
  end
end
