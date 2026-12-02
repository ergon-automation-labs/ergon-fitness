defmodule BotArmyFitness.MaxproLevelsTest do
  use ExUnit.Case
  @moduletag :core

  alias BotArmyFitness.MaxproLevels

  test "level 1 is 3 kg per side, and the top is 71.8 kg" do
    assert MaxproLevels.kg(1) == 3.0
    assert MaxproLevels.kg(25) == 71.8
  end

  test "every level from 1 to 25 has a weight, and nothing else does" do
    assert Enum.all?(1..25, &is_float(MaxproLevels.kg(&1)))
    assert MaxproLevels.kg(0) == nil
    assert MaxproLevels.kg(26) == nil
    assert MaxproLevels.kg("12") == nil
  end

  test "the pounds read off the chart, to a tenth" do
    assert MaxproLevels.lb(1) == 6.6
    assert MaxproLevels.lb(12) == 33.1
    assert MaxproLevels.lb(25) == 158.3
  end
end
