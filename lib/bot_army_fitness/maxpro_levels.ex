defmodule BotArmyFitness.MaxproLevels do
  @moduledoc """
  The MaxPRO's knob levels, as the SC resistance chart reads them: what one level means
  in kilograms and pounds **per side**. The SC is the original MaxPRO, so this is the
  chart for the piece she has. The device is set by level, and the level is what gets
  logged; the weight is only ever read off this table for a person.
  """

  @kg %{
    1 => 3.0, 2 => 3.6, 3 => 4.1, 4 => 4.5, 5 => 5.0, 6 => 5.5,
    7 => 6.4, 8 => 7.7, 9 => 9.1, 10 => 10.9, 11 => 12.7, 12 => 15.0,
    13 => 17.3, 14 => 20.0, 15 => 23.6, 16 => 27.3, 17 => 30.9, 18 => 35.5,
    19 => 40.0, 20 => 45.5, 21 => 50.9, 22 => 56.4, 23 => 62.3, 24 => 67.3, 25 => 71.8
  }

  @doc "The kilograms per side at a level, or `nil` for a level the device does not have."
  @spec kg(term()) :: float() | nil
  def kg(level) when is_integer(level), do: Map.get(@kg, level)
  def kg(_level), do: nil

  @doc "The pounds per side at a level, to a tenth, or `nil`."
  @spec lb(term()) :: float() | nil
  def lb(level) do
    case kg(level) do
      nil -> nil
      kg -> Float.round(kg / 0.45359237, 1)
    end
  end
end
