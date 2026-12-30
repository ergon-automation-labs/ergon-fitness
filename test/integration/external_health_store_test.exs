defmodule BotArmyFitness.ExternalHealthStoreIntegrationTest do
  @moduledoc """
  The external-health table against a real Postgres.

  Excluded from `make test`, because it needs a database:

      mix test --include integration test/integration/external_health_store_test.exs

  It exists for two behaviours a pure test cannot see, both of them about the
  database rather than about Elixir:

    * the unique index on `(tenant_id, metric, source, measured_at)` is what
      turns a 6-hourly re-poll into `:already_stored` instead of four rows for
      one night of sleep;
    * `get_latest/1` orders by `measured_at`, so a backfilled day lands where it
      happened rather than where it was inserted.
  """
  use ExUnit.Case
  @moduletag :integration

  alias BotArmyFitness.ExternalHealthStore
  alias BotArmyFitness.Repo

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
    Ecto.Adapters.SQL.Sandbox.mode(Repo, {:shared, self()})
    :ok
  end

  test "a repeat is already_stored, not a second row" do
    at = "2026-12-30T06:00:00Z"
    payload = %{"metric" => "sleep", "value" => %{"minutes" => 431}, "timestamp" => at}

    assert {:ok, :stored} = ExternalHealthStore.record(payload)
    assert {:ok, :already_stored} = ExternalHealthStore.record(payload)
    assert {:ok, :already_stored} = ExternalHealthStore.record(payload)

    assert [only] =
             ExternalHealthStore.list("sleep", ~U[2026-12-29 00:00:00Z], ~U[2026-12-31 00:00:00Z])

    assert only.value == %{"minutes" => 431}
  end

  test "a different source is a different fact" do
    at = "2026-12-30T06:00:00Z"

    assert {:ok, :stored} =
             ExternalHealthStore.record("weight", %{"kg" => 61.2},
               measured_at: at,
               source: "google_health"
             )

    assert {:ok, :stored} =
             ExternalHealthStore.record("weight", %{"kg" => 61.4},
               measured_at: at,
               source: "manual"
             )
  end

  test "get_latest answers by measured_at, so a backfill lands where it happened" do
    assert {:ok, :not_found} = ExternalHealthStore.get_latest("steps")

    assert {:ok, :stored} =
             ExternalHealthStore.record("steps", %{"count" => 9000},
               measured_at: "2026-12-30T00:00:00Z"
             )

    assert {:ok, :stored} =
             ExternalHealthStore.record("steps", %{"count" => 1100},
               measured_at: "2026-12-28T00:00:00Z"
             )

    assert {:ok, newest} = ExternalHealthStore.get_latest("steps")
    assert newest.value == %{"count" => 9000}
  end

  test "a scalar value is wrapped, not refused" do
    assert {:ok, :stored} =
             ExternalHealthStore.record("resting_hr", 54, measured_at: "2026-12-30T05:00:00Z")

    assert {:ok, row} = ExternalHealthStore.get_latest("resting_hr")
    assert row.value == %{"value" => 54}
  end
end
