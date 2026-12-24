defmodule BotArmyFitness.GearSetupStoreBehaviour do
  @moduledoc """
  Behaviour for GearSetupStore so the handlers can be tested without a database.
  """

  @callback get(binary) :: {:ok, String.t()}
  @callback get(binary, String.t()) :: {:ok, String.t()}
  @callback put(binary, String.t()) :: {:ok, String.t()} | {:error, term}
  @callback put(binary, String.t(), String.t()) :: {:ok, String.t()} | {:error, term}

  @callback equipment(binary) :: {:ok, [String.t()] | nil} | {:error, term}
  @callback equipment(binary, String.t()) :: {:ok, [String.t()] | nil} | {:error, term}

  @callback put_equipment(binary, [String.t()]) :: {:ok, [String.t()]} | {:error, term}

  @callback put_equipment(binary, [String.t()], String.t()) ::
              {:ok, [String.t()]} | {:error, term}
end
