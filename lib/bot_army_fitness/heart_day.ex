defmodule BotArmyFitness.HeartDay do
  @moduledoc """
  The strap's readings all day, and what a day of them adds up to.

  This is a different question from `BotArmyFitness.HrStore`. That module keeps the beats
  of a *workout* and answers how much of it was at target. This one keeps the beats of a
  *day*: 79 on the couch, 96 walking to the car, 61 asleep. Nothing was lifted for those,
  and they belong to no session.

  ## A reading is kept or it is not; a gap is never filled

  Three things keep a beat out: no `bpm`, a `bpm` below one, or the strap saying it is not
  on a body (`"contact": false`). Everything else is kept, stamped with **the time it says
  it was measured** and not the time it arrived, so a queue that delivers two beats late
  does not move them. Nothing here interpolates: an hour nobody watched is an hour with no
  rows, and every summary below leaves the hole visible instead of averaging across it.

  ## Every number says how it was made

  A day is minute averages (a hole in the middle is a missing minute, not a zero), the
  coverage (how many minutes have anything at all), and two derived numbers whose rules
  are stated rather than assumed:

    * **resting** -- the mean of the lowest tenth of the day's minute averages, with
      `"resting_rule"` saying so. It is an estimate from a wrist strap, not a lab number.
    * **rmssd_ms** -- computed only from the RR intervals the strap actually gave, and
      `nil` when it gave none. A strap with no RR support must not read as "perfectly
      steady"; it must read as "not measured".

  A day with nothing kept answers `nil` for each of those and `"kept": 0`. A zero would be
  a measurement, and there was no measurement.
  """

  require Logger

  # The largest beat-to-beat change of interval that is still a rhythm rather than a
  # dropped beat. See `rmssd/1`.
  @max_step_ms 150

  @doc """
  One all-day beat, from what the Nova published.

  `at` is **epoch seconds** as the strap's wearer's phone sends it (`"at": 1766...`,
  fractional), and a message without one is stamped with now -- a beat that cannot say
  when it happened is still a heartbeat, and dropping it would lose the number entirely.

  ## A reading from the phone's own queue must say when it happened

  `:require_at` is the option a backfill passes: a live beat that cannot say when it
  happened is stamped with now, because it *is* now, but a beat the phone held while it had
  no signal is from a run this morning, and filing it under the moment it arrived would move
  a run into the afternoon. A backfilled beat with no readable instant is refused instead.
  """
  @spec sample(map(), keyword()) :: {:ok, map()} | {:error, atom()}
  def sample(payload, opts \\ [])

  def sample(payload, opts) when is_map(payload) do
    with {:ok, bpm} <- bpm(payload["bpm"]),
         {:ok, at} <- at(payload["at"], opts),
         {:ok, contact} <- contact(payload["contact"]) do
      {:ok,
       %{
         at: at,
         bpm: bpm,
         rr_ms: rr(payload["rr_ms"]),
         contact: contact,
         source: source(payload["source"])
       }}
    end
  end

  def sample(_payload, _opts), do: {:error, :not_a_map}

  # `0` is a strap on a table. A string is a JSON body that lost its type somewhere; it is
  # read rather than refused, because refusing it would drop a beat over the spelling.
  defp bpm(n) when is_number(n) and n >= 1, do: {:ok, n * 1.0}
  defp bpm(text) when is_binary(text), do: bpm(parse_float(text))
  defp bpm(_), do: {:error, :not_a_pulse}

  defp at(n) when is_number(n) and n > 0, do: {:ok, from_epoch(n)}
  defp at(text) when is_binary(text), do: at(parse_float(text))
  defp at(_), do: {:ok, DateTime.utc_now() |> DateTime.truncate(:millisecond)}

  # `at/1` stamps "now" for anything it cannot read, which is right for a beat arriving on
  # the bus and wrong for one the phone kept: a queue flushed after a day out would file a
  # morning run under the minute the signal came back.
  defp at(value, opts) do
    if require_at?(opts) and not timestamp?(value) do
      {:error, :no_instant}
    else
      at(value)
    end
  end

  defp require_at?(opts), do: Keyword.get(opts, :require_at, false)

  defp timestamp?(n) when is_number(n), do: n > 0

  defp timestamp?(text) when is_binary(text),
    do: is_number(parse_float(text))

  defp timestamp?(_), do: false

  # Absent contact is not "not on a body": a strap that does not report contact is a strap
  # whose beats all count. Only an explicit `false` stops a beat.
  defp contact(false), do: {:error, :no_contact}
  defp contact(true), do: {:ok, true}
  defp contact(_), do: {:ok, nil}

  # Intervals the strap did not give stay absent; an empty list is the same as none.
  defp rr(list) when is_list(list) do
    case Enum.filter(list, &(is_number(&1) and &1 > 0)) do
      [] -> nil
      values -> Enum.map(values, &round/1)
    end
  end

  defp rr(_), do: nil

  defp source(name) when is_binary(name), do: String.slice(String.trim(name), 0, 32)
  defp source(_), do: nil

  # The instant keeps its milliseconds. Truncating to the second made the row key
  # `(tenant_id, at)` collide for two beats inside one second: the second one was dropped
  # as a duplicate, and its RR intervals with it, so a slower-talking sender silently lost
  # measurements and the day looked shorter than the strap was worn. Measured 2026-12-24:
  # a beat every 1-2 s is the norm, but bursts of two inside one second do happen.
  defp from_epoch(seconds) when is_float(seconds) do
    seconds |> round_ms() |> DateTime.from_unix!(:millisecond)
  end

  defp from_epoch(seconds) when is_integer(seconds) do
    # A sender that counts in milliseconds is not a sender that counts seconds; the
    # magnitude is the only way to tell, and 10^11 seconds is the year 5138.
    seconds = if seconds > 100_000_000_000, do: seconds, else: seconds * 1000
    DateTime.from_unix!(seconds, :millisecond)
  end

  defp round_ms(seconds) when seconds >= 100_000_000_000, do: round(seconds)
  defp round_ms(seconds), do: round(seconds * 1000)

  defp parse_float(text) do
    case Float.parse(String.trim(text)) do
      {n, _} -> n
      :error -> nil
    end
  end

  @doc """
  A day of minute buckets as the answer a surface reads.

  `minutes` is `[%{"at" => iso8601, "bpm" => number, "beats" => n}]`, oldest first, with
  absent minutes simply absent. `kept` is how many beats the day holds, which is not the
  same as the coverage: a strap at 1 Hz holds sixty beats in one covered minute.
  """
  @spec summary(Date.t(), [map()], map()) :: map()
  def summary(%Date{} = date, minutes, extra \\ %{}) do
    averages = Enum.map(minutes, & &1["bpm"])
    kept = Enum.reduce(minutes, 0, &(&1["beats"] + &2))

    %{
      "date" => Date.to_iso8601(date),
      "kept" => kept,
      "coverage_minutes" => if(minutes == [], do: nil, else: length(minutes)),
      "minutes" => minutes,
      "resting" => resting(averages),
      "resting_rule" => "mean of the lowest tenth of the day's minute averages",
      "rmssd_ms" => Map.get(extra, "rmssd_ms"),
      "rmssd_beats" => Map.get(extra, "rmssd_beats")
    }
  end

  @doc """
  An estimate of resting heart rate from the day's minute averages.

  The lowest tenth (at least one minute) is averaged, because the quietest minutes of a day
  are the ones spent sitting still and averaging them beats picking the single lowest
  reading, which is usually a strap artefact.
  """
  @spec resting([number()]) :: number() | nil
  def resting([]), do: nil

  def resting(averages) when is_list(averages) do
    values = Enum.reject(averages, &is_nil/1)
    take = max(1, div(length(values), 10))

    case values |> Enum.sort() |> Enum.take(take) do
      [] -> nil
      lowest -> round(Enum.sum(lowest) / length(lowest))
    end
  end

  @doc """
  RMSSD from the RR intervals the strap gave, or `nil` when it gave none.

  The intervals are read in the order they were measured, and a difference is only counted
  when both intervals look like a human pulse (250-2500 ms) and the step between them is
  under `#{150}` ms. A step larger than that between two *adjacent* intervals is a strap
  dropping or inventing a beat rather than a change in rhythm -- a real RMSSD at rest is
  tens of milliseconds, and including a lost beat would report a heart that never beat
  steadily. `HeartDay.Series` applies the same two rules in SQL, so the day answer and this
  function cannot disagree about which intervals counted.
  """
  @spec rmssd([[non_neg_integer()]] | [non_neg_integer()]) ::
          %{String.t() => term()} | nil
  def rmssd([]), do: nil

  def rmssd(rr) when is_list(rr) do
    case rr |> Enum.flat_map(&List.wrap/1) |> sane() do
      [] ->
        nil

      intervals ->
        diffs =
          intervals
          |> Enum.chunk_every(2, 1, :discard)
          |> Enum.map(fn [a, b] -> b - a end)
          |> Enum.filter(&(abs(&1) <= @max_step_ms))

        if diffs == [] do
          nil
        else
          %{
            "rmssd_ms" =>
              round(:math.sqrt(Enum.sum(Enum.map(diffs, &(&1 * &1))) / length(diffs))),
            "rmssd_beats" => length(diffs)
          }
        end
    end
  end

  defp sane(intervals), do: Enum.filter(intervals, &(&1 >= 250 and &1 <= 2_500))
end
