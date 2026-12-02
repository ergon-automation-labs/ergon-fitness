defmodule BotArmyFitness.Pounds do
  @moduledoc """
  A load is stored in kilograms, because that is the unit the devices are set in, and it
  is shown to her in pounds, because that is the unit she thinks in.

  The conversion is one-way and lives only on the way out: nothing stored or matched
  against the catalog changes. A display rounds to a tenth of a pound and drops a trailing
  `.0`, so a 5 kg setting reads as `11` and a 13.2 lb setting reads as `13.2`.
  """

  @kg_per_lb 0.45359237

  @doc "The load in pounds, rounded to a tenth, for a chart or a number that is compared."
  @spec from_kg(number()) :: float()
  def from_kg(kg) when is_number(kg), do: Float.round(kg / @kg_per_lb, 1)

  @doc "The load in pounds as the words a person reads: `13.2`, `11`, `54`."
  @spec display(number()) :: String.t()
  def display(kg) when is_number(kg) do
    lb = from_kg(kg)

    if lb == Float.round(lb, 0),
      do: Integer.to_string(trunc(lb)),
      else: Float.to_string(lb)
  end
end
