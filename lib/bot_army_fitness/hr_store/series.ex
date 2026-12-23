defmodule BotArmyFitness.HrStore.Series do
  @moduledoc """
  `BotArmyFitness.HrStore` on the time-series cluster.

  Every function answers `{:error, :not_running}` when `SeriesRepo` is not started, which
  is the state of a test run and of any host that has no route to the series cluster. A
  session that cannot keep its beats must still run: the workout is the claim, the beats
  are the evidence, and a missing evidence store is not a reason to refuse a workout.

  Nothing here builds an Ecto schema for the hypertable. A beat has no id and is never
  loaded as a struct -- it is inserted in windows and counted -- so a schema module would
  be a second description of a table that only ever appears in `insert_all` and SQL.
  """

  @behaviour BotArmyFitness.HrStore

  require Logger

  alias BotArmyFitness.SeriesRepo

  @table "hr_beats"

  @impl true
  def append(%{session_id: session_id, at: at, bpm: bpm} = beat) do
    with true <- running?(),
         row = %{
           session_id: session_id,
           tenant_id: beat[:tenant_id],
           at: at,
           bpm: bpm,
           rr_ms: beat[:rr_ms]
         },
         {_, _} <- SeriesRepo.insert_all(@table, [row], on_conflict: :nothing) do
      :ok
    else
      false -> {:error, :not_running}
      other -> {:error, {:unexpected, other}}
    end
  rescue
    e ->
      Logger.debug("hr series: append refused -- #{Exception.message(e)}")
      {:error, :series_error}
  end

  @impl true
  def attach_workout(session_id, workout_id) do
    # One UPDATE at finish, so a beat is never orphaned by a session that crashed before
    # it logged: the beats are already there under their `session_id`, and `workout_id`
    # is the name they earn afterwards.
    query(
      "UPDATE #{@table} SET workout_id = $2::uuid WHERE session_id = $1::uuid AND workout_id IS NULL",
      [session_id, workout_id],
      fn %{num_rows: n} -> {:ok, n} end
    )
  end

  @impl true
  def zone_seconds(session_id, lo, hi) do
    query(
      "SELECT count(*) FROM #{@table} WHERE session_id = $1::uuid AND bpm >= $2 AND bpm <= $3",
      [session_id, lo, hi],
      fn %{rows: [[n]]} -> {:ok, n} end
    )
  end

  @impl true
  def series(session_id) do
    query(
      """
      SELECT count(*), min(bpm), max(bpm), avg(bpm),
             EXTRACT(EPOCH FROM (max(at) - min(at)))::float
      FROM #{@table} WHERE session_id = $1::uuid
      """,
      [session_id],
      fn %{rows: [[count, lo, hi, avg, span]]} ->
        {:ok,
         %{
           "session_id" => session_id,
           "beats" => count,
           # The seconds the strap was actually reporting. `zone_seconds/3` counts beats,
           # which is only the same thing while the strap notifies once a second -- so a
           # reader that sees these two disagree has found a dropout, not a bug.
           "sample_seconds" => span && round(span),
           "bpm" => %{
             "min" => lo && round(lo),
             "max" => hi && round(hi),
             "avg" => avg && round(avg)
           }
         }}
      end
    )
  end

  @impl true
  def latest_session do
    query(
      "SELECT session_id FROM #{@table} GROUP BY session_id ORDER BY max(at) DESC LIMIT 1",
      [],
      fn
        %{rows: [[id]]} -> {:ok, id}
        %{rows: []} -> {:ok, nil}
      end
    )
  end

  # A beat that arrives before the repo is up (or on a host with no series cluster) is not
  # an error worth a log line per beat -- it is a store that is not there.
  defp running?, do: Process.whereis(SeriesRepo) != nil

  defp query(sql, params, shape) do
    if running?() do
      SeriesRepo.query!(sql, params) |> shape.()
    else
      {:error, :not_running}
    end
  rescue
    e ->
      Logger.debug("hr series: #{inspect(e.__struct__)} -- #{Exception.message(e)}")
      {:error, :series_error}
  end
end
