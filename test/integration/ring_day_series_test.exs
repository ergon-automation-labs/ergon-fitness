defmodule BotArmyFitness.RingDaySeriesIntegrationTest do
  @moduledoc "The ring's store against a real series cluster (`SERIES_DB_URL`)."
  use ExUnit.Case
  @moduletag :integration

  alias BotArmyFitness.RingDay.Series
  alias BotArmyFitness.SeriesRepo

  @tenant "00000000-0000-0000-0000-00000000000e"
  @date ~D[2026-08-14]
  @noon ~U[2026-08-14 18:00:00Z]

  setup_all do
    start_supervised!({SeriesRepo, opts()})

    [{migration, _} | _] =
      Code.compile_file("priv/series/migrations/20261225040000_create_ring_tables.exs")

    Ecto.Migrator.up(SeriesRepo, 20_261_225_040_000, migration, log: false)
    :ok
  end

  setup do
    on_exit(fn ->
      for table <- ~w(ring_readings ring_hours) do
        SeriesRepo.query!("DELETE FROM #{table} WHERE tenant_id = $1::uuid", [
          Ecto.UUID.dump!(@tenant)
        ])
      end
    end)
  end

  defp sync(minute, avg) do
    read_at = DateTime.add(@noon, minute * 60, :second)

    %{
      read_at: read_at,
      battery: 90 - minute,
      reading: %{at: @noon, bpm: 70},
      hours: [%{at: @noon, avg: avg, max: 90, min: 60}]
    }
  end

  test "the hour she is in follows the latest look, whatever order they arrive in" do
    assert :ok = Series.keep(@tenant, [sync(10, 70), sync(40, 75)])
    assert :ok = Series.keep(@tenant, [sync(20, 71)])

    assert {:ok, day} = Series.day(@tenant, @date)
    assert [%{"avg" => 75}] = day["hours"]
    assert [%{"bpm" => 70}] = day["readings"]
    assert day["battery"] == 50
  end

  test "what was forgotten stays forgotten when the ring says it again" do
    assert :ok = Series.keep(@tenant, [sync(10, 70)])
    half_past = DateTime.add(@noon, 1800, :second)
    before = DateTime.add(@noon, -60, :second)
    assert {:ok, 2} = Series.forget(@tenant, before, half_past)

    assert :ok = Series.keep(@tenant, [sync(40, 75)])
    assert {:ok, %{"hours" => [], "readings" => [], "last" => nil}} = Series.day(@tenant, @date)
    assert {:ok, 0} = Series.forget(@tenant, before, half_past)
  end

  defp opts do
    url =
      System.get_env(
        "SERIES_DB_URL",
        "postgres://postgres:postgres@localhost:30001/ergon_fitness"
      )

    [url: url, pool_size: 2]
  end
end
