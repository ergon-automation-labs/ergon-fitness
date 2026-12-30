defmodule BotArmyFitness.HeartDay.Series do
  @moduledoc """
  `BotArmyFitness.HeartDay` on the time-series cluster.

  The all-day stream is one row per strap notification on `hr_samples`, keyed by
  `(tenant_id, at)`. Every write is an `insert_all` with `on_conflict: :nothing`, which is
  what makes two nodes hearing the same beat produce one row and a replayed beat a no-op.

  Nothing here updates or averages on the way in: the minute averages, the resting estimate
  and the RMSSD are computed when a day is asked for, from the rows as they were measured.
  A summary written at beat time would be a second copy of the data, and the first one to
  be wrong when someone asks a different question of it.

  Every function answers `{:error, :not_running}` when `SeriesRepo` is not up -- the state
  of a test run and of a host with no route to the series cluster. A day that cannot be
  kept is not a reason to refuse a beat, and a day that cannot be read is not a day with
  nothing in it.
  """

  require Logger

  alias BotArmyFitness.HeartDay
  alias BotArmyFitness.SeriesRepo

  @table "hr_samples"

  @doc """
  Keep one all-day beat. Idempotent on `(tenant_id, at)`.

  `tenant_id` travels as 16 bytes on the wire (see `uuid!/1`): Postgrex refuses a
  36-character uuid string, at `:debug`, which is how two sessions were once scored with
  zero beats kept.
  """
  @spec keep(String.t(), map()) :: :ok | {:error, term()}
  def keep(tenant_id, %{at: _, bpm: _} = sample) do
    if running?() do
      SeriesRepo.insert_all(@table, [row(tenant_id, sample)], on_conflict: :nothing)
      :ok
    else
      {:error, :not_running}
    end
  rescue
    e ->
      Logger.debug("heart day: keep refused -- #{Exception.message(e)}")
      {:error, {:series_error, Exception.message(e)}}
  end

  def keep(_tenant_id, _sample), do: {:error, :bad_sample}

  @doc """
  Keep a batch of beats in one statement, and answer how many rows were **new**.

  The rows are the same rows `keep/2` writes, with the same `(tenant_id, at)` key and the
  same `on_conflict: :nothing`, so a beat that arrives both live and from the phone's queue
  is one row and the second arrival is a no-op rather than a second measurement.

  `insert_all` is one statement on purpose: a queue that flushes after a day out sends
  hundreds of beats, and a row at a time would be hundreds of round trips through the
  cluster for a number that is already historical.

  Two beats in one batch with the same instant are the same row, so the second is dropped
  here rather than by the index -- and the caller is told how many were new, which is the
  only way it can know what the store actually took.
  """
  @spec keep_all(String.t(), [map()]) :: {:ok, non_neg_integer()} | {:error, term()}
  def keep_all(tenant_id, samples) when is_list(samples) do
    if running?() do
      rows = samples |> Enum.uniq_by(& &1.at) |> Enum.map(&row(tenant_id, &1))
      # Ecto answers `{count, nil}` for `insert_all` with `:nothing`; older versions answered
      # a `%{num_rows: n}` map, so both shapes are read rather than pinned to a minor.
      kept = inserted(SeriesRepo.insert_all(@table, rows, on_conflict: :nothing))
      {:ok, kept}
    else
      {:error, :not_running}
    end
  rescue
    e ->
      Logger.warning("heart day: keep_all refused -- #{Exception.message(e)}")
      {:error, {:series_error, Exception.message(e)}}
  end

  # One row, built in one place: the store edge is where a uuid is checked and where the
  # optional columns keep their absence (`nil`) instead of being filled with a zero.
  defp inserted(%{num_rows: n}), do: n
  defp inserted({n, _returning}) when is_integer(n), do: n

  defp row(tenant_id, sample) do
    %{
      tenant_id: uuid!(tenant_id),
      at: sample.at,
      bpm: sample.bpm,
      rr_ms: sample[:rr_ms],
      contact: sample[:contact],
      source: sample[:source]
    }
  end

  @doc """
  One day, as `HeartDay.summary/3` builds it.

  `date` is a household day, and the window is that day in the household's own timezone
  (`BotArmyFitness.HouseholdDay`): a day that starts at midnight UTC would cut her evening
  in half.
  """
  @spec day(String.t(), Date.t()) :: {:ok, map()} | {:error, term()}
  def day(tenant_id, %Date{} = date) do
    {from, to} = window(date)

    with {:ok, minutes} <- minutes(tenant_id, from, to),
         {:ok, extra} <- rmssd(tenant_id, from, to) do
      {:ok, HeartDay.summary(date, minutes, extra)}
    end
  end

  @doc """
  Forget every beat between two instants, inclusive of the first and exclusive of the last.

  Answers how many rows went, which is the only evidence a person can be given that the
  door did what it said. A deletion is not reversible and this module has no other copy.
  """
  @spec forget(String.t(), DateTime.t(), DateTime.t()) ::
          {:ok, non_neg_integer()} | {:error, term()}
  def forget(tenant_id, %DateTime{} = from, %DateTime{} = to) do
    query(
      "DELETE FROM #{@table} WHERE tenant_id = $1::uuid AND at >= $2 AND at < $3",
      [tenant_id, from, to],
      fn %{num_rows: n} -> {:ok, n} end
    )
  end

  @doc "How many rows a day holds, without building its summary."
  @spec rows(String.t(), Date.t()) :: {:ok, non_neg_integer()} | {:error, term()}
  @doc """
  The last `window_seconds` of the stream: how fast it is, and how long ago it last spoke.

  This is the only read here that asks "now" instead of "that day", and it exists because
  a caller watching a pulse cannot ask a day-shaped question: `day/2` needs a date, and a
  date is what you ask after the fact.

  `age_s` is measured by the database's own clock against the newest row, not against the
  clock of the host asking, because a host whose clock is a minute out would otherwise
  report a fresh heart as a stale one.

  An empty window is `{:ok, ...}` with `beats: 0` and no age: the strap being off is a fact
  about the strap, and a refusal would make it look like a broken door.
  """
  def now(tenant_id, window_seconds) when is_integer(window_seconds) and window_seconds > 0 do
    query(
      """
      SELECT count(*)::int8,
             min(bpm)::float8, max(bpm)::float8, avg(bpm)::float8,
             max(at),
             extract(epoch FROM (now() - max(at)))::float8
      FROM #{@table}
      WHERE tenant_id = $1::uuid AND at >= now() - make_interval(secs => $2::int)
      """,
      [tenant_id, window_seconds],
      fn %{rows: [[beats, lo, hi, avg, last_at, age]]} ->
        {:ok,
         %{
           "beats" => beats,
           "min" => lo,
           "max" => hi,
           "avg" => avg,
           "last_beat_at" => last_at && iso8601(last_at),
           "age_s" => age
         }}
      end
    )
  end

  def now(_tenant_id, window_seconds), do: {:error, {:bad_window, window_seconds}}

  def rows(tenant_id, %Date{} = date) do
    {from, to} = window(date)

    query(
      "SELECT count(*)::int8 FROM #{@table} WHERE tenant_id = $1::uuid AND at >= $2 AND at < $3",
      [tenant_id, from, to],
      fn %{rows: [[n]]} -> {:ok, n} end
    )
  end

  # One row per minute that has anything in it. A minute with no beats is **absent** from
  # this list rather than a zero, so the day keeps the shape of when the strap was worn.
  defp minutes(tenant_id, from, to) do
    query(
      """
      SELECT time_bucket(interval '1 minute', at) AS minute,
             avg(bpm)::float8, count(*)::int
      FROM #{@table}
      WHERE tenant_id = $1::uuid AND at >= $2 AND at < $3
      GROUP BY minute
      ORDER BY minute ASC
      """,
      [tenant_id, from, to],
      fn %{rows: rows} ->
        {:ok,
         Enum.map(rows, fn [at, bpm, beats] ->
           %{"at" => iso8601(at), "bpm" => round(bpm * 10) / 10, "beats" => beats}
         end)}
      end
    )
  end

  # RMSSD over the RR intervals of the day, in the order they were measured. Flattened in
  # Postgres so the day does not travel to Elixir to be differenced, and bounded there so a
  # strap artefact cannot become a rhythm.
  #
  # Three bounds, and each one answers a measurement rather than a preference:
  #
  #   * 250-2500 ms are human intervals. This is also what makes the byte-pair RR rows that
  #     the Nova wrote before 16:29Z on 2026-12-24 harmless: every element of those is a
  #     scaled *byte* (0-255 becomes 0-249), so all of them fall under the floor and none
  #     can enter the difference. They are kept, not deleted -- they are still the only
  #     record of her beats in that window, and they are recoverable (low byte first,
  #     `floor(b * 1000 / 1024)`).
  #   * A step over 150 ms between adjacent intervals is a dropped or invented beat rather
  #     than a change of pace.
  #   * Two intervals are only adjacent if they were measured next to each other. Inside one
  #     row that is given; across rows it is true only when the row's own intervals account
  #     for the time that passed -- measured on the strap, a gap of 2.0 s with 1.9 s of
  #     intervals means nothing was missed, while 15.0 s with 4.8 s means five beats went
  #     unrecorded and the difference would be between two intervals that never met.
  #
  # The first attempt at this used `generate_subscripts` in a subquery and a bare `unnest`
  # in the select list. Those two do not align: the subselect emitted one row per array
  # element, and the `unnest` then expanded each of those rows by the whole array, so an
  # n-element array became n^2 rows and `rmssd_beats` counted each interval several times
  # (259 beats in ten minutes, when the strap had sent about 190). `unnest ... WITH
  # ORDINALITY` in the FROM clause is the only shape that yields each element once.
  #
  # `HeartDay.rmssd/1` holds the same two value rules, so a test can read the arithmetic
  # without a cluster; the adjacency rule is only here, because only the rows know when a
  # beat is missing.
  defp rmssd(tenant_id, from, to) do
    query(
      """
      WITH rows AS (
        SELECT at,
               rr_ms,
               (SELECT sum(v) FROM unnest(rr_ms) AS v)::float8 / 1000.0 AS span_s
        FROM #{@table}
        WHERE tenant_id = $1::uuid AND at >= $2 AND at < $3 AND rr_ms IS NOT NULL
      ), flat AS (
        SELECT rows.at, rows.span_s, beat.ord, beat.r::float8 AS r
        FROM rows
        CROSS JOIN LATERAL unnest(rows.rr_ms) WITH ORDINALITY AS beat(r, ord)
      ), intervals AS (
        SELECT at,
               span_s,
               r,
               lag(at) OVER w AS previous_at,
               lag(r) OVER w AS previous
        FROM flat
        WINDOW w AS (ORDER BY at, ord)
      ), steps AS (
        SELECT r - previous AS step
        FROM intervals
        WHERE previous IS NOT NULL
          AND (at = previous_at
               OR abs(extract(epoch FROM at - previous_at) - span_s) <= 0.5)
          AND r BETWEEN 250 AND 2500
          AND previous BETWEEN 250 AND 2500
          AND abs(r - previous) <= 150
      )
      SELECT count(*)::int, avg(step * step)::float8 FROM steps
      """,
      [tenant_id, from, to],
      fn
        %{rows: [[0, _]]} ->
          {:ok, %{"rmssd_ms" => nil, "rmssd_beats" => nil}}

        %{rows: [[n, mean]]} ->
          {:ok, %{"rmssd_ms" => round(:math.sqrt(mean)), "rmssd_beats" => n}}
      end
    )
  end

  @doc """
  The household's day as a UTC window: midnight local, to the next midnight local.

  The local offset is asked per bound rather than assumed, so a host in the household's zone
  and a host in another zone each produce the window their own clock lives in.
  """
  @spec window(Date.t()) :: {DateTime.t(), DateTime.t()}
  def window(%Date{} = date) do
    offset = BotArmyFitness.HouseholdDay.offset_hours() * 3_600

    from = date |> local_midnight() |> DateTime.add(-offset, :second)
    to = date |> Date.add(1) |> local_midnight() |> DateTime.add(-offset, :second)
    {from, to}
  end

  defp local_midnight(date) do
    date |> NaiveDateTime.new!(~T[00:00:00]) |> DateTime.from_naive!("Etc/UTC")
  end

  # A `timestamptz` decodes as a UTC `DateTime`; the naive clause keeps an instant an
  # instant if the driver is configured for wall-clock time.
  defp iso8601(%DateTime{} = at), do: at |> DateTime.truncate(:second) |> DateTime.to_iso8601()

  defp iso8601(%NaiveDateTime{} = at),
    do:
      at |> DateTime.from_naive!("Etc/UTC") |> DateTime.truncate(:second) |> DateTime.to_iso8601()

  defp uuid!(nil), do: nil
  defp uuid!(value) when is_binary(value), do: Ecto.UUID.dump!(value)

  defp param!(value) when is_binary(value), do: uuid!(value)
  defp param!(value), do: value

  defp running?, do: Process.whereis(SeriesRepo) != nil

  defp query(sql, params, shape) do
    if running?() do
      SeriesRepo.query!(sql, Enum.map(params, &param!/1)) |> shape.()
    else
      {:error, :not_running}
    end
  rescue
    e ->
      Logger.debug("heart day: #{inspect(e.__struct__)} -- #{Exception.message(e)}")
      {:error, {:series_error, Exception.message(e)}}
  end
end
