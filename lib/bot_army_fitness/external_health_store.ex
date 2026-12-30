defmodule BotArmyFitness.ExternalHealthStore do
  @moduledoc """
  Where a measurement from outside this house is kept.

  Written by the bridge's health gateway, which publishes
  `fitness.telemetry.external` with `%{"metric", "value", "timestamp", "source"}`
  every six hours. The poll asks for the same rolling day each time, so the same
  sleep record arrives four times a day and three of them are not new facts. The
  writer inserts with `on_conflict: :nothing` against the natural key, so a
  re-poll re-reads the body instead of inflating a count of it.

  Nothing here decides what a metric *means*. A step count is a claim by a cloud
  about a day; the ring's beats are samples by a device about a minute, and they
  are kept in different tables for that reason.

  `measured_at` comes from the payload's `timestamp` when it has one, and is the
  time of arrival otherwise. It is never the time of the read: a row whose time
  is "when the poller felt like it" makes every later question about the body
  unanswerable.
  """
  require Logger

  import Ecto.Query

  alias BotArmyFitness.Repo
  alias BotArmyFitness.Schemas.ExternalHealth
  alias BotArmyLibraryCore.Tenant

  @default_source "google_health"
  @conflict_columns [:tenant_id, :metric, :source, :measured_at]

  @doc """
  Stores one measurement.

  Accepts the shape the gateway publishes:

      record(%{"metric" => "sleep", "value" => %{...}, "timestamp" => "2026-12-30T06:00:00Z"})

  or the positional `record(metric, value, opts)`.

  Returns `{:ok, :stored}` or `{:ok, :already_stored}`. A repeat is an okay
  answer, not an error: the poller is *supposed* to overlap its windows.
  """
  def record(%{"metric" => _} = payload) do
    record(
      payload["metric"],
      payload["value"],
      measured_at: payload["timestamp"],
      source: payload["source"]
    )
  end

  # A publication with no metric is not a measurement; say so rather than raising
  # on a clause that expects a name.
  def record(_payload), do: {:error, :no_metric}

  def record(metric, value, opts \\ []) when is_binary(metric) do
    attrs = %{
      tenant_id: Keyword.get(opts, :tenant_id) || Tenant.default_tenant_id(),
      metric: metric,
      source: Keyword.get(opts, :source) || @default_source,
      value: normalise_value(value),
      measured_at: measured_at(Keyword.get(opts, :measured_at))
    }

    case Repo.insert(ExternalHealth.changeset(%ExternalHealth{}, attrs),
           on_conflict: :nothing,
           conflict_target: @conflict_columns
         ) do
      # A skipped insert comes back without the id the database would have made.
      # That is how a re-poll looks, and it is not a failure.
      {:ok, %{id: nil}} ->
        {:ok, :already_stored}

      {:ok, _row} ->
        {:ok, :stored}

      {:error, %Ecto.Changeset{} = invalid} ->
        Logger.warning("[ExternalHealth] refused #{metric}: #{inspect(invalid.errors)}")
        {:error, :invalid}
    end
  end

  @doc """
  The newest measurement of a metric, or `{:error, :not_found}`.

  "Newest" is by `measured_at`, not by `inserted_at`: a backfilled day belongs
  where it happened.
  """
  def get_latest(metric) when is_binary(metric) do
    from(row in ExternalHealth,
      where: row.metric == ^metric,
      order_by: [desc: row.measured_at],
      limit: 1
    )
    |> Repo.one()
    |> case do
      nil -> {:error, :not_found}
      row -> {:ok, row}
    end
  end

  @doc "Every measurement of a metric inside a window, newest first."
  def list(metric, from, to) when is_binary(metric) do
    from(row in ExternalHealth,
      where: row.metric == ^metric and row.measured_at >= ^from and row.measured_at <= ^to,
      order_by: [desc: row.measured_at]
    )
    |> Repo.all()
  end

  # A payload that is already a map is stored as it came. Anything else is
  # wrapped, because the column is a map and inventing a shape for a scalar here
  # would describe the source worse than the source does.
  defp normalise_value(value) when is_map(value), do: value
  defp normalise_value(value), do: %{"value" => value}

  defp measured_at(nil), do: now()

  defp measured_at(%DateTime{} = at), do: DateTime.truncate(at, :microsecond)

  defp measured_at(string) when is_binary(string) do
    case DateTime.from_iso8601(string) do
      {:ok, at, _offset} -> DateTime.truncate(at, :microsecond)
      {:error, _} -> now()
    end
  end

  defp measured_at(_), do: now()

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:microsecond)
end
