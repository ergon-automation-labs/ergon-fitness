defmodule BotArmyFitness.HrStore do
  @moduledoc """
  The beats a workout was measured with, and what they add up to.

  A session used to *poll* for a heart rate: every read of `fitness.session.state` came
  with a bpm, and the summary counted how many of those reads happened to fall inside the
  window. That number measures the loop, not the workout. The strap notifies once a
  second whether or not anybody is looking, so the beats are kept here -- ordered by time,
  append-only -- and the derived numbers are computed from them.

  ## A beat is only a beat during a session

  `append/3` is called by the session that is open, and stamps the beat with its own
  `session_id`. A beat that arrives with no session open has no workout to belong to, so
  it is dropped rather than queued: there is no "later" for a heart rate, and a strap that
  is on a body between workouts is not a workout.

  ## Why a second database

  See `BotArmyFitness.SeriesRepo`. Nothing here writes to the ledger.
  """

  @typedoc "One strap notification. `at` is a `DateTime` in UTC; `bpm` is what was measured."
  @type beat :: %{
          session_id: String.t(),
          tenant_id: String.t() | nil,
          at: DateTime.t(),
          bpm: number(),
          rr_ms: [non_neg_integer()] | nil
        }

  @doc "Keep one beat. Idempotent on `(session_id, at)` -- a replayed beat is not a second."
  @callback append(beat()) :: :ok | {:error, term()}

  @doc "Stamp every beat of a session with the workout it became, once the session has logged."
  @callback attach_workout(session_id :: String.t(), workout_id :: String.t()) ::
              {:ok, non_neg_integer()} | {:error, term()}

  @doc """
  Seconds inside `lo..hi` for one session.

  A beat is one second, because the strap is a 1 Hz notifier. That assumption is stated
  here rather than hidden in the query, and `sample_seconds/1` is what a caller checks it
  against when the two disagree.
  """
  @callback zone_seconds(session_id :: String.t(), lo :: number(), hi :: number()) ::
              {:ok, non_neg_integer()} | {:error, term()}

  @doc "Everything kept for one session, so a surface can say what made a number."
  @callback series(session_id :: String.t()) :: {:ok, map()} | {:error, term()}

  @doc """
  The beats of one session as a curve: one average per `bucket_seconds`, oldest first.

  A session at 1 Hz holds a few thousand rows and a chart holds a few hundred, so the
  averaging belongs beside the rows rather than in the page that draws them. Each row is
  `%{"at" => iso8601, "bpm" => number}`; a bucket with no beats is **absent**, because a
  missing second is a dropout and a reader that filled it in would draw a heart rate
  nobody measured.

  Returns `{:error, :not_running}` on a host with no series cluster, the same way the
  other reads here do: a curve is not worth a boot failure.
  """
  @callback points(session_id :: String.t(), bucket_seconds :: pos_integer()) ::
              {:ok, [%{String.t() => term()}]} | {:error, term()}

  @doc "The most recent session this cluster has any beats for."
  @callback latest_session() :: {:ok, String.t() | nil} | {:error, term()}

  @doc false
  def impl, do: Application.get_env(:bot_army_fitness, :hr_store, BotArmyFitness.HrStore.Series)

  @doc "The widest bucket a curve may ask for; anything coarser is a summary, not a shape."
  def max_bucket_seconds, do: 300

  @doc """
  Build a beat from what a door was told.

  `bpm` is validated here as well as at the door: `0` is a strap on a table, not a pulse,
  and a beat that cannot name a time is stamped with now rather than dropped.
  """
  @spec beat(String.t(), term(), number() | nil, keyword()) :: {:ok, beat()} | {:error, term()}
  def beat(session_id, tenant_id, bpm, opts \\ []) do
    cond do
      not is_number(bpm) ->
        {:error, :not_a_number}

      bpm < 1 ->
        {:error, :not_a_pulse}

      is_nil(session_id) ->
        {:error, :no_session}

      true ->
        {:ok,
         %{
           session_id: session_id,
           tenant_id: tenant_id,
           at: Keyword.get(opts, :at) || DateTime.utc_now(),
           bpm: bpm,
           rr_ms: Keyword.get(opts, :rr_ms)
         }}
    end
  end
end
