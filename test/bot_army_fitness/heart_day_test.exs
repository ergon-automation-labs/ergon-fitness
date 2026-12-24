defmodule BotArmyFitness.HeartDayTest do
  @moduledoc """
  The all-day stream, read as bytes and as arithmetic.

  The payloads here are the ones the Nova publishes (`ops.g2.heart`), copied from what eir
  said the phone sends and from the measured beat shape, not invented: `bpm` as a number,
  `at` as epoch seconds, and -- from the next install -- `rr_ms` and `contact`.
  """

  use ExUnit.Case, async: true

  alias BotArmyFitness.HeartDay

  # The same instant with and without the milliseconds a kept row carries: `sample/1` keeps
  # milliseconds, so a test that compares instants compares against the truncated one.
  @at ~U[2026-12-24 15:35:45Z]
  @at_ms ~U[2026-12-24 15:35:45.000Z]

  describe "sample/1 -- what a beat is" do
    test "a couch beat becomes a sample stamped with the time it says" do
      body = %{
        "bpm" => 79,
        "at" => @at |> DateTime.to_unix() |> Kernel.*(1.0),
        "source" => "nova"
      }

      assert {:ok, sample} = HeartDay.sample(body)
      assert DateTime.compare(sample.at, @at_ms) == :eq
      assert sample.bpm == 79.0
      assert sample.rr_ms == nil
      assert sample.contact == nil
      assert sample.source == "nova"
    end

    test "the RR intervals the strap gave travel with the beat, in order" do
      body = %{
        "bpm" => 79,
        "at" => DateTime.to_unix(@at) * 1.0,
        "rr_ms" => [812, 798],
        "contact" => true
      }

      assert {:ok, sample} = HeartDay.sample(body)
      assert sample.rr_ms == [812, 798]
      assert sample.contact == true
    end

    test "no contact is not kept; absent contact is" do
      at = DateTime.to_unix(@at) * 1.0

      assert {:error, :no_contact} =
               HeartDay.sample(%{"bpm" => 79, "at" => at, "contact" => false})

      assert {:ok, %{contact: nil}} = HeartDay.sample(%{"bpm" => 79, "at" => at})
    end

    test "zero is a strap on a table, and nothing is not a pulse either" do
      at = DateTime.to_unix(@at) * 1.0

      assert {:error, :not_a_pulse} = HeartDay.sample(%{"bpm" => 0, "at" => at})
      assert {:error, :not_a_pulse} = HeartDay.sample(%{"at" => at})
    end

    test "a bpm that lost its type is read rather than dropped" do
      assert {:ok, %{bpm: 79.0}} =
               HeartDay.sample(%{"bpm" => "79", "at" => DateTime.to_unix(@at) * 1.0})
    end

    test "a beat inside the same second keeps its milliseconds" do
      # Measured 2026-12-24: two beats 400 ms apart both landed in the same second, and the
      # row key `(tenant_id, at)` was truncating `at` to the second -- so the second beat was
      # dropped as a duplicate and its RR intervals went with it. A sender that talks slower
      # than 1 Hz silently lost measurements.
      at = DateTime.to_unix(@at) * 1.0

      assert {:ok, first} = HeartDay.sample(%{"bpm" => 79, "at" => at + 0.4})
      assert {:ok, second} = HeartDay.sample(%{"bpm" => 80, "at" => at + 0.8})

      assert DateTime.compare(first.at, second.at) == :lt
      assert DateTime.diff(second.at, first.at, :millisecond) == 400
      assert first.at.microsecond == {400_000, 3}
    end

    test "epoch milliseconds are seconds, and a beat with no time is stamped now" do
      ms = DateTime.to_unix(@at) * 1000
      assert {:ok, %{at: at}} = HeartDay.sample(%{"bpm" => 79, "at" => ms})
      assert DateTime.compare(at, @at_ms) == :eq

      before = DateTime.utc_now() |> DateTime.truncate(:second)
      assert {:ok, %{at: now}} = HeartDay.sample(%{"bpm" => 79, "at" => nil})
      assert DateTime.diff(now, before) in [0, 1]
    end

    test "an empty RR list is no RR list" do
      assert {:ok, %{rr_ms: nil}} =
               HeartDay.sample(%{"bpm" => 79, "at" => DateTime.to_unix(@at) * 1.0, "rr_ms" => []})
    end
  end

  describe "summary/3 -- a day that kept nothing" do
    test "answers null, never zero" do
      day = HeartDay.summary(~D[2026-12-24], [])

      assert day["date"] == "2026-12-24"
      assert day["kept"] == 0
      assert day["coverage_minutes"] == nil
      assert day["minutes"] == []
      assert day["resting"] == nil
      assert day["rmssd_ms"] == nil
      assert day["rmssd_beats"] == nil
    end

    test "minute averages are the day's shape, holes and all" do
      minutes = [
        %{"at" => "2026-12-24T08:00:00Z", "bpm" => 61.5, "beats" => 60},
        %{"at" => "2026-12-24T08:02:00Z", "bpm" => 64.0, "beats" => 58}
      ]

      day = HeartDay.summary(~D[2026-12-24], minutes, %{"rmssd_ms" => 48, "rmssd_beats" => 120})

      assert day["kept"] == 118
      assert day["coverage_minutes"] == 2

      assert Enum.map(day["minutes"], & &1["at"]) == [
               "2026-12-24T08:00:00Z",
               "2026-12-24T08:02:00Z"
             ]

      assert day["rmssd_ms"] == 48
      assert day["rmssd_beats"] == 120
    end
  end

  describe "resting/1 -- the estimate and its rule" do
    test "is the mean of the lowest tenth, not the single lowest reading" do
      # Twenty minutes: the quietest two are 60 and 64, so the estimate is 62 -- a strap
      # artefact reading 41 alone would not drag a day's answer down to it.
      averages = [60, 64] ++ Enum.map(1..18, &(80 + &1))
      assert HeartDay.resting(averages) == 62
    end

    test "a day with no minutes has no resting estimate" do
      assert HeartDay.resting([]) == nil
    end
  end

  describe "rmssd/1 -- only where the strap gave RR" do
    test "steady intervals answer zero, and how many differences were used" do
      assert %{"rmssd_ms" => 0, "rmssd_beats" => 4} = HeartDay.rmssd([800, 800, 800, 800, 800])
    end

    test "no intervals is not a steady heart" do
      assert HeartDay.rmssd([]) == nil
      assert HeartDay.rmssd([[nil]]) == nil
    end

    test "a dropped beat is not a change in rhythm" do
      # 800 -> 1600 is the strap missing one interval; 120 ms is a strap picking up noise
      # rather than a 500 bpm pulse, so neither becomes a step in the variance.
      assert %{"rmssd_ms" => 0, "rmssd_beats" => 2} =
               HeartDay.rmssd([800, 800, 1600, 800, 120, 800])
    end

    test "alternating intervals answer the root mean square of the steps" do
      assert %{"rmssd_ms" => 10, "rmssd_beats" => 4} =
               HeartDay.rmssd([800, 810, 800, 810, 800])
    end
  end
end
