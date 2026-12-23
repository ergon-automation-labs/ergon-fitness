defmodule BotArmyFitness.Handlers.HrGraphHandler do
  @moduledoc """
  The curve of one session's beats: `fitness.hr.graph`.

  `fitness.hr.series` answers *how many* beats and *what range*, and a count is not a
  shape. This door answers what the session looked like: one averaged point per
  `bucket_s` of wall clock, from the first beat to the last, with the strap's dropouts
  left as breaks. The evidence is the same table; the question is the one a chart asks.

  ## Why this is not a row in `fitness.graph.series`

  That menu is twelve weeks of Mondays -- a training history. A heart-rate curve is the
  inside of *one* workout, and it needs a session id and a bucket width to mean anything.
  Folding it into the menu would have made a caller ask for a session before it could
  see the menu, which is the one thing the menu exists to avoid. So the menu keeps its
  weeks, and this door takes the two inputs a curve needs.

  ## A session with no beats is an answer

  The strap may not have been on a body. `beats: 0` with an empty `points` says that;
  `:series_unavailable` says the host has no route to the cluster, and those are
  different facts. Nothing here refuses a request for a session that kept no beats,
  because "nothing was measured" is exactly what a caller opened the door to learn.

  ## `zone` is echoed, not looked up

  A past session's `lo..hi` is not in the ledger: `workouts` keeps `zone_seconds` and
  `score`, not the window they were counted against. The caller that ran the session
  knows it (it asked for it at `fitness.session.start`), so it may send it back and this
  door returns it beside the graph for the page to shade. It does not invent a band, and
  it refuses a band that is upside down rather than shading the wrong one.
  """

  alias BotArmyFitness.Graphs
  alias BotArmyFitness.HrStore
  alias BotArmyLibraryRuntime.NATS.Reply

  @default_bucket_s 10

  @doc "The fields this door cannot answer without. It has none: a curve defaults to the newest session."
  def required_fields, do: []

  @doc """
  Answer a `fitness.hr.graph` request. Always answers, never raises.

  Returns the same already-encoded `Reply` binary every other read on this bot answers
  with, so the consumer's clause is one line.
  """
  def handle_graph(message) do
    body = message["payload"] || message

    with {:ok, bucket_s} <- bucket_seconds(body["bucket_s"]),
         {:ok, zone} <- zone(body["zone"]) do
      graph(body, bucket_s, zone)
    else
      {:error, text} -> Reply.error(text, :validation_error)
    end
  end

  defp graph(body, bucket_s, zone) do
    case session_id(body["session_id"]) do
      {:ok, session_id} ->
        case read(session_id, bucket_s) do
          {:ok, buckets} ->
            Reply.ok(%{
              "session_id" => session_id,
              "bucket_s" => bucket_s,
              "beats" => length(buckets),
              "zone" => zone,
              "graph" => Graphs.heart_rate(buckets, bucket_s)
            })

          {:error, why} ->
            unavailable(why)
        end

      {:error, {:invalid, other}} ->
        Reply.error("session_id must be a uuid, not #{inspect(other)}", :validation_error)

      {:error, why} ->
        unavailable(why)
    end
  end

  # No id means "the newest session this cluster has beats for", the same default
  # `fitness.hr.series` uses, so a laptop can ask what the last one looked like.
  defp session_id(nil) do
    case HrStore.impl().latest_session() do
      {:ok, id} -> {:ok, id}
      {:error, why} -> {:error, why}
      other -> {:error, {:unexpected, other}}
    end
  end

  defp session_id(id) when is_binary(id), do: {:ok, id}
  defp session_id(other), do: {:error, {:invalid, other}}

  defp read(nil, _bucket_s), do: {:ok, []}

  defp read(session_id, bucket_s) do
    case HrStore.impl().points(session_id, bucket_s) do
      {:ok, buckets} when is_list(buckets) -> {:ok, buckets}
      {:error, why} -> {:error, why}
      other -> {:error, {:unexpected, other}}
    end
  end

  defp bucket_seconds(nil), do: {:ok, @default_bucket_s}

  defp bucket_seconds(value)
       when is_integer(value) and value > 0 and value <= 300,
       do: {:ok, value}

  defp bucket_seconds(value) do
    {:error,
     "bucket_s must be a whole number of seconds between 1 and #{HrStore.max_bucket_seconds()}, not #{inspect(value)}"}
  end

  defp zone(nil), do: {:ok, nil}
  defp zone(%{"lo" => lo, "hi" => hi}), do: window(lo, hi)
  defp zone([lo, hi]), do: window(lo, hi)

  defp zone(other),
    do: {:error, "zone must be {\"lo\": n, \"hi\": n} with lo < hi, not #{inspect(other)}"}

  defp window(lo, hi) when is_number(lo) and is_number(hi) and lo < hi,
    do: {:ok, %{"lo" => lo, "hi" => hi}}

  defp window(lo, hi),
    do: {:error, "zone must have a lo below its hi, not #{inspect(lo)}..#{inspect(hi)}"}

  defp unavailable(:not_running) do
    Reply.error(
      "the beats live on the time-series cluster and this host cannot reach it",
      :series_unavailable
    )
  end

  defp unavailable(other),
    do: Reply.error("could not read the beats (#{inspect(other)})", :read_failed)
end
