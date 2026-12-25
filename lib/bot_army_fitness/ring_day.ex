defmodule BotArmyFitness.RingDay do
  @moduledoc """
  What the ring said at one sync, checked before it becomes rows.

  A sync is one spot reading with the instant it was measured, and the hours of one day as
  average, highest and lowest. Neither is a beat, so nothing here reaches a workout's score
  or the strap's day.
  """

  @max_syncs 100
  @pulse 20..250
  @skew_s 300

  @doc "How many syncs one call may carry."
  def max_syncs, do: @max_syncs

  @doc "The syncs that hold a measurement, in order, and a count of the ones that do not."
  @spec take([term()]) :: {[map()], non_neg_integer()}
  def take(syncs) when is_list(syncs) do
    good = Enum.flat_map(syncs, &List.wrap(sync(&1)))
    {good, length(syncs) - length(good)}
  end

  @doc """
  One sync, or `nil` when it holds nothing measured.

  An instant later than the sync itself is a ring whose clock is wrong, and is dropped: a
  reading filed under tomorrow is worse than a reading not kept.
  """
  @spec sync(term()) :: map() | nil
  def sync(%{"read_at" => read_at} = body) when is_number(read_at) and read_at > 0 do
    if read_at <= System.os_time(:second) + @skew_s do
      reading = reading(body["bpm"], body["at"], read_at)
      hours = hours(body["hours"], body["midnight"], read_at)

      if reading || hours != [] do
        %{
          read_at: instant(read_at),
          battery: battery(body["battery"]),
          reading: reading,
          hours: hours
        }
      end
    end
  end

  def sync(_), do: nil

  defp reading(bpm, at, read_at)
       when bpm in @pulse and is_number(at) and at > 0 and at <= read_at + @skew_s,
       do: %{at: instant(at), bpm: bpm}

  defp reading(_, _, _), do: nil

  defp hours(list, midnight, read_at)
       when is_list(list) and is_integer(midnight) and midnight > 0 do
    list
    |> Enum.flat_map(&List.wrap(hour(&1, midnight, read_at)))
    |> Enum.uniq_by(& &1.at)
  end

  defp hours(_, _, _), do: []

  defp hour(%{"hour" => h, "avg" => avg, "max" => max, "min" => min}, midnight, read_at)
       when h in 0..23 and avg in @pulse and max in @pulse and min in @pulse and min <= avg and
              avg <= max and midnight + h * 3600 <= read_at + @skew_s,
       do: %{at: instant(midnight + h * 3600), avg: avg, max: max, min: min}

  defp hour(_, _, _), do: nil

  defp battery(n) when n in 0..100, do: n
  defp battery(_), do: nil

  defp instant(seconds), do: DateTime.from_unix!(round(seconds))
end
