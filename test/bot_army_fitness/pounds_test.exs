defmodule BotArmyFitness.PoundsTest do
  use ExUnit.Case
  @moduletag :core

  alias BotArmyFitness.Pounds

  test "a kilogram setting reads in pounds, a tenth of a pound at most" do
    assert Pounds.display(3.0) == "6.6"
    assert Pounds.display(4.0) == "8.8"
    assert Pounds.display(5.0) == "11"
    assert Pounds.display(24.5) == "54"
  end

  test "from_kg rounds to a tenth for a chart" do
    assert Pounds.from_kg(5.0) == 11.0
    assert Pounds.from_kg(24.5) == 54.0
    assert Pounds.from_kg(8.0) == 17.6
  end
end
