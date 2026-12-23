defmodule BotArmyFitness.HrStoreSeriesIntegrationTest do
  @moduledoc """
  The beat store against a real TimescaleDB.

  Excluded from `make test`, because it needs the series cluster:

      mix test --include integration test/integration/hr_store_series_test.exs

  It exists because the failure it pins is invisible to every other test: `hr_beats` has
  no Ecto schema, so on 2026-12-22 a 36-character session id went to Postgrex raw, the
  insert raised `Postgrex expected a binary of 16 bytes`, the rescue logged at `:debug`,
  and two sessions were scored 98 and 100 while keeping zero beats. A unit test with a
  mock repo cannot see the wire. This one writes, reads back, and counts.

  Override the connection with `SERIES_DB_URL` (`postgres://user:pass@host:port/db`).
  """
  use ExUnit.Case
  @moduletag :integration

  alias BotArmyFitness.HrStore
  alias BotArmyFitness.HrStore.Series
  alias BotArmyFitness.SeriesRepo

  setup_all do
    start_supervised!({SeriesRepo, opts()})
    :ok
  end

  setup do
    # A session id per test, so two runs and a leftover row cannot be mistaken for each
    # other -- and so the delete at the end removes exactly what this test wrote.
    session = Ecto.UUID.generate()

    on_exit(fn ->
      SeriesRepo.query!("DELETE FROM hr_beats WHERE session_id = $1::uuid", [dump(session)])
    end)

    %{session: session}
  end

  test "a beat written through the store is a beat the store can read back", %{session: session} do
    t0 = ~U[2026-12-22 10:00:00Z]

    for {second, bpm} <- [{1, 121.5}, {4, 126.0}, {25, 148.0}] do
      beat = HrStore.beat(session, tenant(), bpm, at: DateTime.add(t0, second, :second))
      assert {:ok, beat} = beat
      assert :ok = Series.append(beat)
    end

    assert {:ok, series} = Series.series(session)
    assert series["beats"] == 3
    assert series["bpm"] == %{"min" => 122, "max" => 148, "avg" => 132}
    # 24 seconds from the first beat to the last, whatever the bucket width.
    assert series["sample_seconds"] == 24

    # 1 s at target (the beat at 10:00:01 holds until 10:00:04), then 21 s, then the last
    # beat holds for nothing measurable. Counting rows would say 3.
    assert {:ok, 24} = Series.zone_seconds(session, 120, 150)

    assert {:ok, points} = Series.points(session, 10)

    assert points == [
             %{"at" => "2026-12-22T10:00:00Z", "bpm" => 123.75},
             %{"at" => "2026-12-22T10:00:20Z", "bpm" => 148.0}
           ]

    # Two buckets out of three windows: the hole at 10:00:10 is absent from the answer
    # rather than filled with an average, which is what lets the graph break its line.
    assert length(points) == 2
  end

  test "seconds at target are the intervals, not the rows", %{session: session} do
    # The defect this pins, measured 2026-12-22: a phone bridge delivered 42 beats across
    # 61 s (0.7 Hz). Counting rows recorded 42 s at target against 61 s measured by the
    # session, so the workout row disagreed with the score printed in its own title.
    t0 = ~U[2026-12-22 13:00:00Z]

    # 7 beats, 1.4 s apart: six intervals, 8.4 s held.
    for i <- 0..6 do
      ms = t0 |> DateTime.add(round(i * 1.4 * 1000), :millisecond)
      {:ok, beat} = HrStore.beat(session, tenant(), 110.0, at: ms)
      :ok = Series.append(beat)
    end

    assert {:ok, 8} = Series.zone_seconds(session, 100, 120)

    # A reading outside the window is credited for nothing -- but the reading before it
    # holds until it arrives, so the in-zone beat at 8.4 s now holds 1.6 s.
    {:ok, beat} = HrStore.beat(session, tenant(), 170.0, at: DateTime.add(t0, 10, :second))
    :ok = Series.append(beat)
    assert {:ok, 10} = Series.zone_seconds(session, 100, 120)

    # Twenty seconds out of touch is still a body reading; twenty seconds is credited.
    {:ok, beat} = HrStore.beat(session, tenant(), 110.0, at: DateTime.add(t0, 30, :second))
    :ok = Series.append(beat)
    assert {:ok, 10} = Series.zone_seconds(session, 100, 120)

    # Five minutes out of touch is not: `Session.credit/3` refuses a gap past a minute,
    # and an hour nobody was watching must not become an hour at target.
    {:ok, beat} = HrStore.beat(session, tenant(), 110.0, at: DateTime.add(t0, 330, :second))
    :ok = Series.append(beat)
    assert {:ok, 10} = Series.zone_seconds(session, 100, 120)
  end

  test "the last session is named by its id, not by its bytes", %{session: session} do
    # Now, not a fixed date: the newest session is the one with the latest beat, and the
    # cluster may already hold a run from earlier in the day.
    {:ok, beat} = HrStore.beat(session, tenant(), 90.0, at: DateTime.utc_now())
    :ok = Series.append(beat)

    assert {:ok, id} = Series.latest_session()
    # A 16-byte binary here would go out on the wire and reach a page as a broken string.
    assert byte_size(id) == 36
    assert id == session
  end

  test "a beat finds its workout once the session logs one", %{session: session} do
    {:ok, beat} = HrStore.beat(session, tenant(), 90.0, at: ~U[2026-12-22 12:00:00Z])
    :ok = Series.append(beat)

    workout = Ecto.UUID.generate()
    assert {:ok, 1} = Series.attach_workout(session, workout)
    # Idempotent: a second finish must not renumber beats that already have a workout.
    assert {:ok, 0} = Series.attach_workout(session, Ecto.UUID.generate())
  end

  defp tenant, do: "00000000-0000-0000-0000-000000000001"

  defp dump(%DateTime{} = at), do: at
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
