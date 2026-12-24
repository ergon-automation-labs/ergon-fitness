defmodule BotArmyFitness.HeartDaySeriesIntegrationTest do
  @moduledoc """
  The all-day store against a real TimescaleDB.

  Excluded from `make test`, because it needs the series cluster:

      mix test --include integration test/integration/heart_day_series_test.exs

  It exists because both defects it pins were invisible to every unit test.

  `rmssd_beats` counted 259 intervals in a window where the strap had sent about 190. The
  SQL flattened each row with `generate_subscripts` in a subquery and a bare `unnest` in the
  select list; those do not align, so an n-element array became n^2 rows. Reading the
  intervals into Elixir would have hidden it just as well.

  And `at` was truncated to the second, so two beats inside one second collided on the row
  key `(tenant_id, at)`: `on_conflict: :nothing` dropped the second one, and its RR
  intervals with it, which is a measurement silently lost rather than a duplicate refused.

  Override the connection with `SERIES_DB_URL` (`postgres://user:pass@host:port/db`).
  """
  use ExUnit.Case
  @moduletag :integration

  alias BotArmyFitness.HeartDay
  alias BotArmyFitness.HeartDay.Series
  alias BotArmyFitness.SeriesRepo

  @tenant "00000000-0000-0000-0000-00000000000d"
  # A fixture day in the past, so a live recording cannot land in this window.
  @date ~D[2026-08-14]

  setup_all do
    start_supervised!({SeriesRepo, opts()})
    :ok
  end

  setup do
    on_exit(fn ->
      SeriesRepo.query!("DELETE FROM hr_samples WHERE tenant_id = $1::uuid", [dump(@tenant)])
    end)

    :ok
  end

  test "two beats in one second are two rows, and the day counts both" do
    t0 = instant(at(10))

    assert :ok = keep(t0, 62, [940])
    # 400 ms later: same second, different instant. Before 2026-12-24 this was a duplicate.
    assert :ok = keep(DateTime.add(t0, 400, :millisecond), 63, [950])

    assert {:ok, 2} = Series.rows(@tenant, @date)

    assert {:ok, day} = Series.day(@tenant, @date)
    assert day["kept"] == 2
    assert day["coverage_minutes"] == 1
  end

  test "an interval is differenced once, not once per element of its own array" do
    t0 = instant(at(11))

    # Five intervals in one row. The defect made this 25 rows (and 24 steps instead of 4).
    assert :ok = keep(t0, 64, [940, 950, 960, 970, 980])

    assert {:ok, day} = Series.day(@tenant, @date)
    assert day["rmssd_beats"] == 4
    # sqrt(((10^2 + 10^2 + 10^2 + 10^2) / 4)) = 10
    assert day["rmssd_ms"] == 10
  end

  test "the day agrees with the arithmetic the pure function does on the same intervals" do
    t0 = instant(at(12))
    rows = [[905, 917, 900], [932, 941]]

    rows
    |> Enum.with_index()
    |> Enum.each(fn {rr, i} ->
      # 2 s apart, and each row's intervals account for the time that passed, so every
      # interval is the next beat's neighbour.
      assert :ok = keep(DateTime.add(t0, i * 2, :second), 65, rr)
    end)

    {:ok, day} = Series.day(@tenant, @date)
    flat = List.flatten(rows)
    assert day["rmssd_beats"] == length(flat) - 1
    assert day["rmssd_ms"] == HeartDay.rmssd(flat)["rmssd_ms"]
  end

  test "a hole is not a difference: intervals across a missing minute are not neighbours" do
    t0 = instant(at(13))

    assert :ok = keep(t0, 60, [900])
    # Ten minutes later, on a strap that was off: 900 -> 905 is not a rhythm, it is a gap.
    assert :ok = keep(DateTime.add(t0, 600, :second), 60, [905])

    assert {:ok, day} = Series.day(@tenant, @date)
    assert day["rmssd_beats"] == nil
    assert day["rmssd_ms"] == nil
  end

  test "the byte-pair rows written before the fix cannot enter an RMSSD" do
    # 2026-12-24, before 16:29Z: `Hr.decode` read each 16-bit RR word as two uint8s and
    # scaled each one, so [195, 2] meant about 945 ms. Every element of those rows is a
    # scaled byte, 0-249, so the 250 ms floor excludes all of it by construction -- which is
    # why they are kept rather than deleted.
    t0 = instant(at(14))

    assert :ok = keep(t0, 60, [195, 2])
    assert :ok = keep(DateTime.add(t0, 1, :second), 60, [88, 2, 104, 2])

    assert {:ok, day} = Series.day(@tenant, @date)
    assert day["rmssd_beats"] == nil
    assert day["rmssd_ms"] == nil
    # Still her beats.
    assert day["kept"] == 2
  end

  test "a day nobody measured answers null, never zero" do
    assert {:ok, day} = Series.day(@tenant, ~D[2026-08-15])

    assert day["kept"] == 0
    assert day["coverage_minutes"] == nil
    assert day["resting"] == nil
    assert day["rmssd_ms"] == nil
    assert day["rmssd_beats"] == nil
  end

  test "forget answers how many rows went, and only inside the window" do
    t0 = instant(at(15))
    for i <- 0..5, do: assert(:ok = keep(DateTime.add(t0, i, :second), 61, nil))

    assert {:ok, 3} = Series.forget(@tenant, t0, DateTime.add(t0, 3, :second))
    assert {:ok, 3} = Series.rows(@tenant, @date)
  end

  test "a batch is written as the same rows, and a beat that arrives twice is one row" do
    # The shape the phone's queue sends: valid beats beside one that is not a measurement,
    # and every one of them also arriving live. `kept` is what the store did not have, and
    # `known` is what it already did -- the count the Nova deletes on.
    t0 = instant(at(9))

    beats = [
      %{"bpm" => 71, "at" => epoch(t0), "source" => "nova", "rr_ms" => [840]},
      %{"bpm" => 73, "at" => epoch(DateTime.add(t0, 1, :second)), "source" => "nova"},
      %{"bpm" => 0, "at" => epoch(DateTime.add(t0, 2, :second))}
    ]

    {samples, refused} = BotArmyFitness.HeartBackfill.take(beats)
    assert refused == 1

    assert {:ok, 2} = Series.keep_all(@tenant, samples)
    assert {:ok, 2} = Series.rows(@tenant, @date)

    # The queue flushes again after a dropped connection: nothing is doubled.
    assert {:ok, 0} = Series.keep_all(@tenant, samples)
    assert {:ok, 2} = Series.rows(@tenant, @date)

    # And the same beats arriving live, through the single-row door, are the same rows.
    assert :ok = keep(t0, 71, [840])
    assert {:ok, 2} = Series.rows(@tenant, @date)
  end

  test "the release task finds the series migrations and runs them" do
    # The shared runner only looks in `priv/repo/migrations`, so before 2026-12-24 the
    # series cluster was never migrated by a deploy: `hr_samples` existed because it had
    # been created by hand, and a rebuilt cluster would have come up without it.
    assert :ok = FitnessBot.Release.migrate_series()
  end

  # A fixed wall-clock time on the fixture day, as the household's own day window sees it.
  defp instant(seconds_after_midnight) do
    @date
    |> NaiveDateTime.new!(~T[00:00:00])
    |> NaiveDateTime.add(seconds_after_midnight, :second)
    |> DateTime.from_naive!("Etc/UTC")
  end

  defp at(hour, minute \\ 0), do: hour * 3600 + minute * 60

  # The wire's `at`: epoch seconds, fractional, as the phone sends it.
  defp epoch(%DateTime{} = at), do: DateTime.to_unix(at, :millisecond) / 1000

  defp keep(at, bpm, rr) do
    {:ok, sample} =
      HeartDay.sample(%{"bpm" => bpm, "at" => DateTime.to_unix(at, :millisecond), "rr_ms" => rr})

    Series.keep(@tenant, sample)
  end

  defp dump(uuid), do: Ecto.UUID.dump!(uuid)

  defp opts do
    case System.get_env("SERIES_DB_URL") do
      nil ->
        [
          hostname: "localhost",
          port: 30_001,
          username: "postgres",
          password: "postgres",
          database: "ergon_fitness",
          pool_size: 2
        ]

      url ->
        uri = URI.parse(url)

        [port: uri.port] ++
          [
            hostname: uri.host,
            username: uri.user,
            password: uri.password,
            database: String.trim_leading(uri.path || "", "/")
          ]
    end
  end
end
