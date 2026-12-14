defmodule BotArmyFitness.Handlers.WorkoutRefusalTest do
  @moduledoc """
  `fitness.workout.log` answered a missing field with `"missing required field: <name>"`
  under `:validation_error` — a code that says the value was bad when there was no value
  at all, and a sentence that named the field without saying what the door needs.

  Now the fields live in `@requires` and the refusal is the fleet's: `code:
  "missing_fields"`, a `missing` list, one sentence naming the contract, and the `origin`
  the consumer recorded. This test asks the handler directly, with no broker, because the
  consumer publishes what the handler returns.
  """
  use ExUnit.Case

  import Mox

  setup :set_mox_global

  setup do
    stub(BotArmyFitness.WorkoutStoreMock, :create, fn _payload ->
      {:ok, %{"id" => UUID.uuid4(), "title" => "test workout"}}
    end)

    :ok
  end

  alias BotArmyFitness.Handlers.WorkoutHandler

  defp log(fields) do
    %{
      "event" => "fitness.workout.log",
      "tenant_id" => "00000000-0000-0000-0000-000000000001",
      "user_id" => "user-1"
    }
    |> Map.merge(fields)
    |> WorkoutHandler.handle_log()
    |> Jason.decode!()
  end

  describe "a workout that lacks a field is refused by name" do
    test "no fields at all names both, in the order the door needs them" do
      body = log(%{})

      assert body["ok"] == false
      assert body["code"] == "missing_fields"
      assert body["missing"] == ["workout_type", "duration_minutes"]

      assert body["error"] ==
               "fitness.workout.log needs workout_type, duration_minutes; " <>
                 "missing: workout_type, duration_minutes"
    end

    test "one field present names only the other" do
      body = log(%{"workout_type" => "running"})

      assert body["missing"] == ["duration_minutes"]
    end

    test "a blank or whitespace value is missing, not a workout" do
      for value <- [nil, "", "   ", "\n\t"] do
        body = log(%{"workout_type" => value, "duration_minutes" => 30})

        assert body["code"] == "missing_fields", "workout_type #{inspect(value)} was accepted"
        assert body["missing"] == ["workout_type"]
      end
    end

    test "a workout that names its fields is logged, not refused" do
      body = log(%{"workout_type" => "running", "duration_minutes" => 30})

      assert body["ok"] == true
      refute Map.has_key?(body, "missing")
    end
  end

  describe "the refusal says who asked" do
    test "an undeclared sender is null, never a guess" do
      assert log(%{})["origin"] == %{"bot" => nil, "node" => nil}
    end

    test "a sender the consumer already recorded is named" do
      BotArmyLibraryRuntime.Correlation.remember([
        {"x-source-bot", "surface_discord"},
        {"x-source-node", "air"}
      ])

      on_exit(fn -> BotArmyLibraryRuntime.Correlation.remember([]) end)

      assert log(%{})["origin"] == %{"bot" => "surface_discord", "node" => "air"}
    end
  end

  describe "the advertised contract" do
    test "the door publishes the fields it refuses without" do
      assert WorkoutHandler.required_fields("fitness.workout.log") == [
               "workout_type",
               "duration_minutes"
             ]

      assert WorkoutHandler.required_fields("fitness.goal.set") == []
    end
  end
end
