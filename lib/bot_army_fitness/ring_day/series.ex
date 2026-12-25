defmodule BotArmyFitness.RingDay.Series do
  @moduledoc """
  `BotArmyFitness.RingDay` on the time-series cluster.

  Every function answers `{:error, _}` when the store cannot be reached, so the phone keeps
  what it holds and a page never reads an outage as an empty day.
  """

  require Logger

  import Ecto.Query

  alias BotArmyFitness.HeartDay
  alias BotArmyFitness.SeriesRepo

  @doc """
  Keep syncs, all of them or none.

  A reading already here is the same reading. An hour already here is replaced by a later
  look at it, because the hour she is in is still being measured, and never by an earlier one.
  """
  @spec keep(String.t(), [map()]) :: :ok | {:error, term()}
  def keep(tenant_id, syncs) do
    guarded(fn ->
      tenant = Ecto.UUID.dump!(tenant_id)

      {:ok, _} =
        SeriesRepo.transaction(fn -> Enum.each(syncs, &write(tenant, &1)) end)

      :ok
    end)
  end

  defp write(tenant, sync) do
    if sync.reading do
      row =
        Map.merge(sync.reading, %{tenant_id: tenant, battery: sync.battery, read_at: sync.read_at})

      SeriesRepo.insert_all("ring_readings", [row],
        conflict_target: [:tenant_id, :at],
        on_conflict:
          from(r in "ring_readings",
            where: fragment("EXCLUDED.read_at") >= r.read_at,
            update: [
              set: [battery: fragment("EXCLUDED.battery"), read_at: fragment("EXCLUDED.read_at")]
            ]
          )
      )
    end

    rows = Enum.map(sync.hours, &Map.merge(&1, %{tenant_id: tenant, read_at: sync.read_at}))

    SeriesRepo.insert_all("ring_hours", rows,
      conflict_target: [:tenant_id, :at],
      on_conflict:
        from(h in "ring_hours",
          where: not is_nil(h.avg) and fragment("EXCLUDED.read_at") >= h.read_at,
          update: [
            set: [
              avg: fragment("EXCLUDED.avg"),
              max: fragment("EXCLUDED.max"),
              min: fragment("EXCLUDED.min"),
              read_at: fragment("EXCLUDED.read_at")
            ]
          ]
        )
    )
  end

  @doc "One household day: the readings, the hours, and the newest battery level."
  @spec day(String.t(), Date.t()) :: {:ok, map()} | {:error, term()}
  def day(tenant_id, %Date{} = date) do
    guarded(fn ->
      tenant = Ecto.UUID.dump!(tenant_id)
      {from, to} = HeartDay.Series.window(date)

      readings =
        SeriesRepo.all(
          from(r in "ring_readings",
            where: r.tenant_id == ^tenant and r.at >= ^from and r.at < ^to and not is_nil(r.bpm),
            order_by: r.at,
            select: %{"at" => r.at, "bpm" => r.bpm, "battery" => r.battery}
          )
        )

      hours =
        SeriesRepo.all(
          from(h in "ring_hours",
            where: h.tenant_id == ^tenant and h.at >= ^from and h.at < ^to and not is_nil(h.avg),
            order_by: h.at,
            select: %{"at" => h.at, "avg" => h.avg, "max" => h.max, "min" => h.min}
          )
        )

      last = List.last(readings)

      {:ok,
       %{
         "date" => Date.to_iso8601(date),
         "readings" => Enum.map(readings, &(&1 |> Map.delete("battery") |> said())),
         "hours" => Enum.map(hours, &said/1),
         "last" => last && last |> Map.delete("battery") |> said(),
         "battery" => last && last["battery"]
       }}
    end)
  end

  @doc """
  Forget the ring's numbers in a window, and any hour that overlaps it.

  The instants stay, empty: the ring still holds today and says it again at the next sync,
  and an empty row is what keeps a forgotten hour forgotten.
  """
  @spec forget(String.t(), DateTime.t(), DateTime.t()) ::
          {:ok, non_neg_integer()} | {:error, term()}
  def forget(tenant_id, %DateTime{} = from, %DateTime{} = to) do
    guarded(fn ->
      tenant = Ecto.UUID.dump!(tenant_id)
      hour_from = DateTime.add(from, -3600, :second)

      {readings, _} =
        SeriesRepo.update_all(
          from(r in "ring_readings",
            where: r.tenant_id == ^tenant and r.at >= ^from and r.at < ^to and not is_nil(r.bpm)
          ),
          set: [bpm: nil]
        )

      {hours, _} =
        SeriesRepo.update_all(
          from(h in "ring_hours",
            where:
              h.tenant_id == ^tenant and h.at > ^hour_from and h.at < ^to and not is_nil(h.avg)
          ),
          set: [avg: nil, max: nil, min: nil]
        )

      {:ok, readings + hours}
    end)
  end

  defp said(row), do: Map.update!(row, "at", &iso8601/1)

  defp iso8601(%DateTime{} = at), do: DateTime.to_iso8601(at)
  defp iso8601(%NaiveDateTime{} = at), do: at |> DateTime.from_naive!("Etc/UTC") |> iso8601()

  defp guarded(work) do
    if Process.whereis(SeriesRepo), do: work.(), else: {:error, :not_running}
  rescue
    e ->
      Logger.warning("ring day: #{inspect(e.__struct__)} -- #{Exception.message(e)}")
      {:error, {:series_error, Exception.message(e)}}
  end
end
