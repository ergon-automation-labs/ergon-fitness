defmodule BotArmyFitness.ExternalHealthStoreTest do
  @moduledoc """
  The parts of the external-health writer a test run can see without a database.

  The interesting behaviours — a repeat is `:already_stored`, the newest wins by
  `measured_at` — need the real table's unique index, so they live in
  `test/integration/external_health_store_test.exs`. What is here is the refusal:
  a publication that names no metric must answer, not raise, because it arrives
  from another bot over a bus where a raise is a dead handler.
  """
  use ExUnit.Case
  @moduletag :unit

  alias BotArmyFitness.Schemas.ExternalHealth
  alias BotArmyFitness.ExternalHealthStore

  describe "record/1 with no metric" do
    test "refuses a payload that names nothing" do
      assert {:error, :no_metric} = ExternalHealthStore.record(%{"value" => %{"steps" => 4}})
    end

    test "refuses an empty publication rather than raising on a clause" do
      assert {:error, :no_metric} = ExternalHealthStore.record(%{})
    end
  end

  describe "the schema" do
    test "requires a tenant, a metric, a value and a time" do
      changeset = ExternalHealth.changeset(%ExternalHealth{}, %{})

      refute changeset.valid?

      assert %{tenant_id: ["can't be blank"], metric: ["can't be blank"]} =
               errors_on(changeset)
    end

    test "keeps the upstream payload unchanged" do
      value = %{"bucket" => [%{"start" => "2026-12-30T00:00:00Z", "minutes" => 431}]}

      changeset =
        ExternalHealth.changeset(%ExternalHealth{}, %{
          tenant_id: Ecto.UUID.generate(),
          metric: "sleep",
          source: "google_health",
          value: value,
          measured_at: ~U[2026-12-30 06:00:00.000000Z]
        })

      assert changeset.valid?
      assert Ecto.Changeset.get_field(changeset, :value) == value
    end

    test "a metric name is bounded, so one payload cannot make an unbounded key" do
      changeset =
        ExternalHealth.changeset(%ExternalHealth{}, %{
          tenant_id: Ecto.UUID.generate(),
          metric: String.duplicate("m", 65),
          value: %{},
          measured_at: ~U[2026-12-30 06:00:00.000000Z]
        })

      refute changeset.valid?
      assert %{metric: ["should be at most 64 character(s)"]} = errors_on(changeset)
    end
  end

  defp errors_on(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {message, opts} ->
      Regex.replace(~r"%{(\w+)}", message, fn _, key ->
        opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
      end)
    end)
  end
end
