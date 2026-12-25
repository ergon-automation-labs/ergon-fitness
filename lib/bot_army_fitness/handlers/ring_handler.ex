defmodule BotArmyFitness.Handlers.RingHandler do
  @moduledoc """
  The ring's two doors.

    * `fitness.ring.sync` -- what the ring said, one or more times. `ok` comes only after the
      rows are committed, because the phone drops what it is told was kept.
    * `fitness.ring.day` -- one day of it.

  The all-day switch (`fitness.heart.keep`) and `fitness.heart.forget` cover the ring too: a
  pause that only paused the strap would not be a pause.
  """

  alias BotArmyFitness.{HeartKeep, HouseholdDay, RingDay}
  alias BotArmyLibraryCore.Tenant
  alias BotArmyLibraryRuntime.NATS.Reply
  alias BotArmyLibraryRuntime.NATS.Requirements

  require Logger

  @requires %{"fitness.ring.sync" => ["syncs"], "fitness.ring.day" => []}

  @doc "The fields each verb cannot answer without."
  def required_fields(subject), do: Requirements.required(@requires, subject)

  def handle_sync(message) do
    body = message["payload"] || message
    tenant_id = body["tenant_id"] || Tenant.default_tenant_id()
    syncs = body["syncs"]

    cond do
      is_nil(syncs) ->
        Requirements.refuse("fitness.ring.sync", ["syncs"], ["syncs"])

      not is_list(syncs) ->
        Reply.error("syncs must be a list, not #{inspect(syncs)}", :validation_error)

      length(syncs) > RingDay.max_syncs() ->
        Reply.error(
          "a call carries at most #{RingDay.max_syncs()} syncs; nothing was kept",
          :validation_error
        )

      true ->
        keep(tenant_id, syncs)
    end
  end

  defp keep(tenant_id, syncs) do
    {good, refused} = RingDay.take(syncs)
    counts = %{"received" => length(syncs), "kept" => length(good), "refused" => refused}

    case HeartKeep.on?(tenant_id) do
      {:ok, true} ->
        case good == [] || RingDay.Series.keep(tenant_id, good) do
          {:error, why} -> unavailable(why)
          _ -> Reply.ok(counts)
        end

      {:ok, false} ->
        Reply.ok(%{counts | "kept" => 0, "refused" => 0} |> Map.put("paused", true))

      {:error, why} ->
        unavailable(why)
    end
  end

  def handle_day(message) do
    body = message["payload"] || message
    tenant_id = body["tenant_id"] || Tenant.default_tenant_id()

    case date(body["date"]) do
      {:ok, date} ->
        case RingDay.Series.day(tenant_id, date) do
          {:ok, day} -> Reply.ok(day)
          {:error, why} -> unavailable(why)
        end

      _ ->
        Reply.error("date must be YYYY-MM-DD, not #{inspect(body["date"])}", :validation_error)
    end
  end

  defp date(nil), do: {:ok, HouseholdDay.today()}
  defp date(text) when is_binary(text), do: Date.from_iso8601(String.trim(text))
  defp date(_), do: :error

  defp unavailable(:not_running) do
    Reply.error(
      "the heart rate lives on the time-series cluster and this host cannot reach it",
      :series_unavailable
    )
  end

  defp unavailable(why) do
    Logger.warning("ring door: #{inspect(why)}")
    Reply.error("could not reach the heart rate store", :read_failed)
  end
end
