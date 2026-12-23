defmodule BotArmyFitness.Handlers.HrHandler do
  @moduledoc """
  The beats one session kept.

  `fitness.hr.series` answers "what did the strap actually report", which is a different
  question from `fitness.session.state` ("how is it going right now"). The second is a
  glance; the first is evidence, and it is the only thing that can say a workout's
  `zone_seconds` was measured rather than sampled.

  A session id is optional. Without one the answer is the most recent session this cluster
  has beats for -- so `make hr` on a laptop can ask "what did the last one look like"
  without first asking which sessions exist.

  A session with no beats is an answer, not a refusal: the strap may not have been on a
  body, and a refusal would read as a broken door. A host that cannot reach the series
  cluster says exactly that, because `0 beats` and `no cluster` are different facts.
  """

  alias BotArmyFitness.HrStore
  alias BotArmyLibraryRuntime.NATS.Reply

  @doc "Read one session's series, or the newest one."
  def handle_series(message) do
    body = message["payload"] || message

    case body["session_id"] do
      nil ->
        case HrStore.impl().latest_session() do
          {:ok, nil} -> Reply.ok(empty())
          {:ok, id} -> read(id)
          {:error, why} -> unavailable(why)
        end

      id when is_binary(id) ->
        read(id)

      other ->
        Reply.error("session_id must be a uuid, not #{inspect(other)}", :validation_error)
    end
  end

  defp read(session_id) do
    case HrStore.impl().series(session_id) do
      {:ok, series} -> Reply.ok(series)
      {:error, why} -> unavailable(why)
    end
  end

  defp empty, do: %{"session_id" => nil, "beats" => 0, "sample_seconds" => nil, "bpm" => nil}

  defp unavailable(:not_running) do
    Reply.error(
      "the beats live on the time-series cluster and this host cannot reach it",
      :series_unavailable
    )
  end

  defp unavailable(other),
    do: Reply.error("could not read the beats (#{inspect(other)})", :read_failed)
end
