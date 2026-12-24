defmodule BotArmyFitness.Handlers.HeartHandler do
  @moduledoc """
  The all-day heart rate as three doors, and the promise behind them.

  The strap notifies once a second whether or not a workout is open, and until now the bot
  threw away every beat that arrived with no session to hang it on. Three doors fix that:

    * `fitness.heart.keep` -- is keeping on, and turn it on or off. It answers the state it
      leaves behind, so a caller never has to guess whether the switch moved.
    * `fitness.heart.day` -- one day: minute averages, coverage, a resting estimate and an
      RMSSD when the strap gave RR intervals. A day with nothing kept answers `null`, never
      `0`.
    * `fitness.heart.forget` -- delete a window, both ends required. It answers how many
      rows went, because "I deleted it" without a count is a claim nobody can check.

  ## Why the pause is not a lens setting

  A pause that lives on the phone is a pause the next install forgets. It is stored in
  `BotArmyFitness.HeartKeep`, which is a row, and the answer survives a restart of this bot
  and of the series cluster it writes to.

  ## A door that cannot answer says why

  Every clause here answers a `Reply`: a refusal in the bot's own words is the only thing a
  caller can act on, and a door that returns nothing leaves the page guessing.
  """

  require Logger

  alias BotArmyFitness.HeartDay.Series
  alias BotArmyFitness.{HeartKeep, HouseholdDay}
  alias BotArmyLibraryCore.Tenant
  alias BotArmyLibraryRuntime.NATS.Reply
  alias BotArmyLibraryRuntime.NATS.Requirements

  @requires %{
    "fitness.heart.keep" => [],
    "fitness.heart.day" => [],
    "fitness.heart.forget" => ["from", "to"]
  }

  @doc "The fields each verb cannot answer without."
  def required_fields(subject), do: Requirements.required(@requires, subject)

  @doc """
  Read or move the switch.

  No `on` answers the state; `"on": true|false` moves it. Anything else is refused, because
  the alternative -- reading a string as `true` -- is a pause that only looks paused.
  """
  def handle_keep(message) do
    body = payload(message)
    tenant_id = tenant(body)

    case body["on"] do
      nil -> answer(HeartKeep.state(tenant_id))
      on when is_boolean(on) -> answer(HeartKeep.put(tenant_id, on))
      other -> Reply.error("on must be true or false, not #{inspect(other)}", :validation_error)
    end
  end

  @doc """
  One day of the stream.

  `date` is optional and defaults to the house's own today. It must parse, because a typo
  answered with today's numbers is a wrong answer dressed as a right one.
  """
  def handle_day(message) do
    body = payload(message)
    tenant_id = tenant(body)

    case date(body["date"]) do
      {:ok, date} ->
        case Series.day(tenant_id, date) do
          {:ok, summary} -> Reply.ok(summary)
          {:error, why} -> unavailable(why)
        end

      :error ->
        Reply.error("date must be YYYY-MM-DD, not #{inspect(body["date"])}", :validation_error)
    end
  end

  @doc """
  Forget a window. Both ends are required, and both must be instants.

  `from` is inclusive and `to` exclusive, which is the interval a person reads as "Tuesday
  up to Wednesday".
  """
  def handle_forget(message) do
    body = payload(message)

    case Requirements.missing(body, required_fields("fitness.heart.forget")) do
      [] ->
        with {:ok, from} <- instant(body["from"], "from"),
             {:ok, to} <- instant(body["to"], "to"),
             :ok <- ordered(from, to) do
          case Series.forget(tenant(body), from, to) do
            {:ok, rows} ->
              Reply.ok(%{
                "from" => DateTime.to_iso8601(from),
                "to" => DateTime.to_iso8601(to),
                "deleted" => rows
              })

            {:error, why} ->
              unavailable(why)
          end
        else
          {:error, :bad_instant, field} ->
            Reply.error(
              "#{field} must be an ISO-8601 instant or epoch seconds",
              :validation_error
            )

          {:error, :backwards} ->
            Reply.error("from must be before to", :validation_error)
        end

      missing ->
        Requirements.refuse(
          "fitness.heart.forget",
          required_fields("fitness.heart.forget"),
          missing
        )
    end
  end

  # ----------------------------------------------------------------------------
  # reading what a caller sent
  # ----------------------------------------------------------------------------

  defp payload(message), do: message["payload"] || message

  defp tenant(body) do
    body["tenant_id"] || Tenant.default_tenant_id()
  end

  defp date(nil), do: {:ok, HouseholdDay.today()}

  defp date(text) when is_binary(text) do
    case Date.from_iso8601(String.trim(text)) do
      {:ok, date} -> {:ok, date}
      {:error, _} -> :error
    end
  end

  defp date(_other), do: :error

  defp instant(value, _field) when is_number(value) do
    {:ok, value |> round() |> DateTime.from_unix!() |> DateTime.truncate(:second)}
  end

  defp instant(text, field) when is_binary(text) do
    case DateTime.from_iso8601(String.trim(text)) do
      {:ok, at, _offset} -> {:ok, DateTime.truncate(at, :second)}
      {:error, _} -> instant_epoch(text, field)
    end
  end

  defp instant(_other, field), do: {:error, :bad_instant, field}

  defp instant_epoch(text, field) do
    case Float.parse(String.trim(text)) do
      {n, _} -> instant(n, field)
      :error -> {:error, :bad_instant, field}
    end
  end

  defp ordered(from, to) do
    if DateTime.compare(from, to) == :lt, do: :ok, else: {:error, :backwards}
  end

  defp answer({:ok, state}), do: Reply.ok(state)
  defp answer({:error, why}), do: unavailable(why)

  defp unavailable(:not_running) do
    Reply.error(
      "the heart rate lives on the time-series cluster and this host cannot reach it",
      :series_unavailable
    )
  end

  defp unavailable(other) do
    Logger.warning("heart door: #{inspect(other)}")
    Reply.error("could not reach the heart rate store", :read_failed)
  end
end
