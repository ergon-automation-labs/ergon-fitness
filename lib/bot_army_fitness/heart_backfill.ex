defmodule BotArmyFitness.HeartBackfill do
  @moduledoc """
  The beats a phone kept while it could not reach the house.

  A run out of range, a day at Louiza's, two floors of a building with no signal: the strap
  measures the whole time and the Nova holds every reading on its own disk. When the signal
  comes back it sends them here, in batches, and deletes each one only after a `kept`.

  ## The same row as the live beat, because it is the same beat

  A backfilled beat is written by `BotArmyFitness.HeartDay.Series.keep_all/2` to the same
  table with the same `(tenant_id, at)` key and the same `on_conflict: :nothing`, so a beat
  that arrives **both** ways -- live for the workout, again from the queue -- is one row. The
  live publish stays: the queue is the copy that survives a dead radio, not the only copy.

  What the queue adds is the one thing the live path cannot say: **when** the beat was
  measured. So a backfilled beat must carry a readable instant, and one that cannot is
  refused rather than stamped with the moment it arrived (see `HeartDay.sample/2`). A run
  from this morning must not land in the afternoon.

  ## Nothing here steers a workout

  These beats are old, so they never reach `beat_all/1`: a session that is ticking now must
  not be moved by a heartbeat from before lunch. The door writes rows and answers a count.

  ## A batch is refused whole, or counted beat by beat

  One unreadable beat in a batch of three hundred must not block the queue behind it: that
  beat is counted in `refused` and the rest are written. What **is** refused whole is the
  batch itself when it cannot be written at all -- `ok: false` is the answer the Nova reads
  as "keep them", so a store that is down costs a retry rather than a day of her heart rate.
  """

  require Logger

  alias BotArmyFitness.HeartDay

  # A queue that flushes after a day out is hundreds of beats, and one statement is one
  # round trip. Larger than this is refused rather than trimmed: the caller is holding the
  # only copy, and a batch silently cut in half would delete beats it still has.
  @max_beats 300

  @doc "How many beats one call may carry."
  def max_beats, do: @max_beats

  @doc """
  Split a batch into the beats that become rows and a count of the ones that do not.

  Order is kept, so a caller reading a log can match its own queue against ours.
  """
  @spec take([map()]) :: {[map()], non_neg_integer()}
  def take(beats) when is_list(beats) do
    {samples, refused} =
      Enum.reduce(beats, {[], 0}, fn beat, {samples, refused} ->
        case valid(beat) do
          {:ok, sample} -> {[sample | samples], refused}
          {:error, why} -> {samples, refusals(refused, why)}
        end
      end)

    {Enum.reverse(samples), refused}
  end

  @doc """
  The answer a caller counts with.

  `received` is what it sent; `kept` is rows the store did not have; `known` is beats whose
  row was already there -- a duplicate inside the batch or a beat the live path had already
  written; `refused` is beats that are not a measurement (no `bpm`, no readable instant, a
  strap saying it is not on a body). The four add up, so a caller can see that nothing was
  quietly dropped.
  """
  @spec answer(non_neg_integer(), non_neg_integer(), non_neg_integer()) :: map()
  def answer(received, kept, refused) do
    %{
      "received" => received,
      "kept" => kept,
      "known" => max(received - kept - refused, 0),
      "refused" => refused
    }
  end

  @doc """
  The answer while keeping is off: dropped on purpose, and said so.

  None of the four counts describes a row here, because no row was attempted -- which is
  exactly why `known` is `0` and not `received`. A nonzero `known` would tell the caller its
  beat is already in the store, and nothing is: measured on air, the first version answered
  `kept: 0, known: 1` for one beat, which reads as "we already had it".
  """
  @spec paused(non_neg_integer()) :: map()
  def paused(received) do
    %{
      "received" => received,
      "kept" => 0,
      "known" => 0,
      "refused" => 0,
      "paused" => true
    }
  end

  defp valid(beat) when is_map(beat) do
    HeartDay.sample(beat, require_at: true)
  end

  defp valid(_), do: {:error, :not_a_beat}

  # A refusal is counted, and the first one is said out loud: a queue that refuses every
  # beat forever with no reason anywhere is a queue nobody can debug.
  defp refusals(0, why) do
    Logger.debug("heart backfill: refused a beat (#{inspect(why)})")
    1
  end

  defp refusals(count, _why), do: count + 1
end
