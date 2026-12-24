defmodule BotArmyFitness.Handlers.GearEquipmentHandler do
  @moduledoc """
  Check the equipment off: `fitness.gear.equipment`.

  The list of what is around right now. The today page reads it as the set of pieces a
  movement may be picked from, so checking a piece off narrows the page and checking it back
  on widens it. The state is stored until she changes it, not reset per day.

  ## Which room

  A check-off is a fact about a place, so the request may name one (`"place": "louiza"`).
  A request that names none is a request about `home`, which is the only row this door
  wrote before places existed -- and it is why the older shape keeps working unchanged.

  The values are the catalog's own equipment values, and anything else is refused with the
  list of known values, so a misspelt piece is never silently dropped from the page.
  """

  require Logger

  alias BotArmyFitness.{ExerciseCatalog, GearSetupStore}
  alias BotArmyLibraryCore.Tenant
  alias BotArmyLibraryRuntime.NATS.Reply

  @doc """
  Handle a `fitness.gear.equipment` request. Always answers, never raises.
  """
  def handle_equipment(message) do
    %{tenant_id: tenant_id} = Tenant.extract_context(message)
    payload = message["payload"] || message

    case equipment(payload) do
      {:ok, list} -> write(tenant_id, list, place(payload))
      {:error, :bad_equipment} -> Reply.error(refusal_sentence(), :bad_equipment)
    end
  rescue
    e ->
      Logger.warning("The equipment check-off raised: #{inspect(e)}")
      Reply.error("what is around could not be recorded", :persist_failed)
  end

  @doc "The sentence a refused list answers with, naming the values it accepts."
  @spec refusal_sentence() :: String.t()
  def refusal_sentence do
    "equipment is a list of: " <> Enum.join(ExerciseCatalog.equipment_values(), ", ")
  end

  # A place the bot cannot plan for is refused here rather than written: a row for a room
  # nobody can name is a row no plan will ever read.
  defp place(payload) do
    case payload["place"] do
      nil ->
        {:ok, "home"}

      place ->
        if place in BotArmyFitness.Gear.places(), do: {:ok, place}, else: {:error, :bad_place}
    end
  end

  defp equipment(payload) do
    case payload["equipment"] do
      list when is_list(list) ->
        if Enum.all?(list, &ExerciseCatalog.equipment_value?/1),
          do: {:ok, Enum.uniq(list)},
          else: {:error, :bad_equipment}

      _other ->
        {:error, :bad_equipment}
    end
  end

  defp write(_tenant_id, _list, {:error, :bad_place}) do
    Reply.error(
      "a place is one of: " <> Enum.join(BotArmyFitness.Gear.places(), ", "),
      :bad_place
    )
  end

  defp write(tenant_id, list, {:ok, place}) do
    written =
      if place == "home",
        do: store().put_equipment(tenant_id, list),
        else: store().put_equipment(tenant_id, list, place)

    case written do
      {:ok, written} ->
        Reply.ok(%{"available" => written, "place" => place})

      {:error, reason} ->
        Logger.warning("Failed to record the equipment check-off: #{inspect(reason)}")
        Reply.error("what is around could not be recorded", :persist_failed)
    end
  end

  defp store do
    Application.get_env(:bot_army_fitness, :gear_setup_store, GearSetupStore)
  end
end
