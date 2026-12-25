defmodule BotArmyFitness.RingDayTest do
  use ExUnit.Case, async: true

  alias BotArmyFitness.Handlers.RingHandler
  alias BotArmyFitness.RingDay

  # 2026-12-25 03:34:52 MST, the first sync the ring ever answered.
  @read_at 1_798_194_892
  @sync %{
    "read_at" => @read_at,
    "battery" => 85,
    "bpm" => 92,
    "at" => 1_798_194_688,
    "midnight" => 1_798_182_000,
    "hours" => [
      %{"hour" => 1, "avg" => 78, "max" => 83, "min" => 75},
      %{"hour" => 3, "avg" => 74, "max" => 92, "min" => 68}
    ]
  }

  setup do
    # The guard against tomorrow reads the clock, and this fixture has a date.
    if System.os_time(:second) < @read_at, do: flunk("this machine's clock is before the fixture")
    :ok
  end

  test "a reading is filed when it was measured, and an hour where it began" do
    sync = RingDay.sync(@sync)

    assert sync.reading == %{at: ~U[2026-12-25 10:31:28Z], bpm: 92}
    assert sync.battery == 85
    assert Enum.map(sync.hours, & &1.at) == [~U[2026-12-25 08:00:00Z], ~U[2026-12-25 10:00:00Z]]
  end

  test "a wrong clock, a zero and an impossible hour are not measurements" do
    assert RingDay.sync(%{@sync | "at" => @read_at + 9_000}).reading == nil
    assert RingDay.sync(%{@sync | "bpm" => 0}).reading == nil

    assert RingDay.sync(%{@sync | "read_at" => System.os_time(:second) + 9_000}) == nil

    late = %{"hour" => 9, "avg" => 70, "max" => 80, "min" => 60}
    crossed = %{"hour" => 1, "avg" => 90, "max" => 80, "min" => 60}
    assert RingDay.sync(%{@sync | "hours" => [late, crossed, "x"]}).hours == []
  end

  test "one bad sync is counted and the rest are taken" do
    empty = %{"read_at" => @read_at, "battery" => 80}
    assert {[_], 3} = RingDay.take([@sync, empty, "x", %{}])
  end

  test "the door refuses what it cannot read, and says so" do
    assert %{"ok" => false, "code" => "missing_fields"} = decode(RingHandler.handle_sync(%{}))

    assert %{"ok" => false, "code" => "validation_error"} =
             decode(RingHandler.handle_sync(%{"syncs" => "x"}))

    many = List.duplicate(@sync, RingDay.max_syncs() + 1)
    assert %{"error" => error} = decode(RingHandler.handle_sync(%{"syncs" => many}))
    assert error =~ "nothing was kept"

    assert %{"ok" => false} = decode(RingHandler.handle_day(%{"date" => "25-12-2026"}))
  end

  defp decode(reply) when is_binary(reply), do: Jason.decode!(reply)
  defp decode(reply), do: reply |> Jason.encode!() |> Jason.decode!()
end
