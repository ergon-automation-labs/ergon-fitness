defmodule BotArmyFitness.TimedPlanTest do
  @moduledoc """
  The clock a coach card is written into.

  The card says *what* to do and this module says *when*, so the interesting failures are
  arithmetic: a ten-minute session whose four parts do not add up, or a round that cannot
  start before the cool-down opens.

  Measured on air 2026-12-24: `fitness.session.start {"minutes": 10}` answered `steps: null`
  for a coach card with six slots, because a round of six movements needs six minutes at the
  tight shape and the work window is four. The whole plan was refused, so the glass had no
  session -- which is worse than a shorter round.
  """

  use ExUnit.Case, async: true

  alias BotArmyFitness.TimedPlan

  defp session(slots) do
    %{
      "label" => "Push A",
      "value" => "push_a",
      "slots" => Enum.map(slots, fn options -> %{"options" => options} end)
    }
  end

  defp opts(minutes, extra \\ %{}) do
    Map.merge(
      %{"minutes" => minutes, "zone" => %{"lo" => 120, "hi" => 140}, "available" => nil},
      extra
    )
  end

  defp kinds(plan), do: Enum.map(plan["steps"], & &1["kind"])

  defp total(plan), do: Enum.reduce(plan["steps"], 0, &(&1["seconds"] + &2))

  describe "build/2 -- the three phases" do
    test "a six-slot card and ten minutes is a round of four, not a refusal" do
      # Six movements at 30/30 need 360 s and the work window for ten minutes is 240 s.
      six = session([["push_up"], ["dip"], ["kb_swing"], ["goblet_squat"], ["row"], ["plank"]])

      assert {:ok, plan} = TimedPlan.build(six, opts(10))

      assert plan["minutes"] == 10
      assert plan["provenance"] == "default"
      assert length(plan["moves"]) == 4
      assert total(plan) <= 600

      assert kinds(plan) |> Enum.uniq() |> Enum.sort() == ["cooldown", "rest", "warmup", "work"]
      assert List.first(kinds(plan)) == "warmup"
      assert List.last(kinds(plan)) == "cooldown"
    end

    test "the warm-up climbs, it does not sit at one heart rate" do
      # A warm-up at one number for three minutes is a wait. Five windows, each starting
      # where the last ended, and the last one ending at the bottom of the work window.
      plan = build!(session([["push_up"], ["dip"]]), 20)
      warmup = Enum.filter(plan["steps"], &(&1["kind"] == "warmup"))

      assert length(warmup) == 5
      assert Enum.map(warmup, & &1["zone"]["lo"]) == [90, 96, 102, 108, 114]
      assert List.last(warmup)["zone"]["hi"] == 120

      Enum.chunk_every(warmup, 2, 1, :discard)
      |> Enum.each(fn [a, b] -> assert a["zone"]["hi"] == b["zone"]["lo"] end)
    end

    test "every warm-up block is a movement somebody can do, and a person can read" do
      # "mobility" and "easy cardio" told nobody what to do with their body (Abby,
      # 2026-12-24). The warm-up is a march, three small pieces, and a faster march.
      plan = build!(session([["push_up"], ["dip"]]), 20)
      warmup = Enum.filter(plan["steps"], &(&1["kind"] == "warmup"))

      assert Enum.map(warmup, & &1["value"]) ==
               ~w(march arm_circles cat_cow hip_hinge fast_march)

      assert Enum.map(warmup, & &1["name"]) ==
               ["March in place", "Arm circles", "Cat-cow", "Hip hinges", "Fast march"]

      # Thirds: the march and the fast march are a third each, the middle is split in three.
      assert Enum.map(warmup, & &1["seconds"]) == [60, 20, 20, 20, 60]
      assert Enum.sum(Enum.map(warmup, & &1["seconds"])) == 180
    end

    test "the cool-down is three movements, and its windows fall" do
      plan = build!(session([["push_up"], ["dip"]]), 20)
      coda = Enum.filter(plan["steps"], &(&1["kind"] == "cooldown"))

      assert Enum.map(coda, & &1["value"]) == ~w(slow_walk childs_pose knee_hug)
      assert Enum.map(coda, & &1["name"]) == ["Slow walk", "Child pose", "Knee hug"]
      assert Enum.sum(Enum.map(coda, & &1["seconds"])) == 180

      # A way down, not a third work block: each window is at or below the one before it.
      Enum.chunk_every(coda, 2, 1, :discard)
      |> Enum.each(fn [a, b] -> assert b["zone"]["hi"] <= a["zone"]["hi"] end)

      assert List.first(coda)["zone"]["hi"] == 120
      assert List.last(coda)["zone"]["lo"] == 90
    end

    test "every work block carries the movement it asks for, and a rest carries none" do
      plan = build!(session([["push_up"], ["kb_swing"]]), 20)

      work = Enum.filter(plan["steps"], &(&1["kind"] == "work"))
      rest = Enum.filter(plan["steps"], &(&1["kind"] == "rest"))

      assert Enum.all?(work, &is_binary(&1["value"]))
      assert Enum.map(work, & &1["value"]) == ["push_up", "kb_swing"]
      assert Enum.map(work, & &1["name"]) == ["Push-up", "Two-hand swing"]

      # A rest is the absence of a movement: the key is absent, not null.
      assert Enum.all?(rest, &(not Map.has_key?(&1, "value")))
    end

    test "a longer session keeps every movement at the standing shape" do
      six = session([["push_up"], ["dip"], ["kb_swing"], ["goblet_squat"], ["row"], ["plank"]])

      assert {:ok, plan} = TimedPlan.build(six, opts(30))

      assert length(plan["moves"]) == 6
      work = Enum.filter(plan["steps"], &(&1["kind"] == "work"))
      rest = Enum.filter(plan["steps"], &(&1["kind"] == "rest"))
      assert Enum.all?(work, &(&1["seconds"] == 45))
      assert Enum.all?(rest, &(&1["seconds"] == 60))
    end

    test "eight minutes is the shortest session that is still three phases" do
      assert {:ok, _plan} = TimedPlan.build(session([["push_up"], ["dip"]]), opts(8))

      assert {:error, {:too_short, 7}} =
               TimedPlan.build(session([["push_up"], ["dip"]]), opts(7))
    end
  end

  describe "build/2 -- the coach's pick" do
    test "a slot that already names its pick is obeyed, machine position and all" do
      # `Coach.plan/3` picked this with the MaxPRO on the floor: the pulldown needs the wall,
      # so the row is what the room can do. Re-picking from the equipment alone would put the
      # pulldown back -- the bug Abby hit mid-session on 2026-12-24.
      card = %{
        "label" => "Pull A",
        "slots" => [
          %{
            "slot" => "a vertical pull",
            "options" => ["lat_pulldown", "pull_up"],
            "pick" => "kb_row"
          },
          %{"slot" => "a row", "options" => ["kb_row"], "pick" => "kb_row"}
        ]
      }

      assert {:ok, plan} = TimedPlan.build(card, opts(20))
      assert plan["moves"] == ["Single-arm row", "Single-arm row"]
    end

    test "a slot the coach could not fill is dropped, not filled with something else" do
      card = %{
        "label" => "Pull A",
        "slots" => [
          %{"slot" => "a vertical pull", "options" => ["lat_pulldown"], "pick" => nil},
          %{"slot" => "a row", "options" => ["kb_row"], "pick" => "kb_row"},
          %{"slot" => "biceps", "options" => ["kb_curl"], "pick" => "kb_curl"}
        ]
      }

      assert {:ok, plan} = TimedPlan.build(card, opts(20))
      assert plan["moves"] == ["Single-arm row", "Kettlebell curl"]
    end

    test "a hand-made session is checked against the room and the machine here" do
      # No `"pick"` key: nobody asked the coach, so the room and the position decide.
      card =
        session([["lat_pulldown", "kb_row"], ["cable_row", "kb_row"]])
        |> Map.put("gear", %{"maxpro" => "floor"})

      room = %{"available" => ["kettlebell", "maxpro", "floor"]}

      assert {:ok, plan} = TimedPlan.build(card, opts(20, room))
      assert plan["moves"] == ["Single-arm row", "Single-arm row"]

      wall = %{card | "gear" => %{"maxpro" => "wall"}}
      assert {:ok, plan} = TimedPlan.build(wall, opts(20, room))
      assert plan["moves"] == ["Lat pulldown", "Seated cable row"]
    end
  end

  describe "build/2 -- the room" do
    test "a room with two movements left is the floor, and one is refused" do
      # Louiza's room: the bell and the floor, and nothing that hangs on a bar.
      card = session([["kb_swing"], ["push_up"]])

      room = %{"available" => ["kettlebell", "floor"]}
      assert {:ok, plan} = TimedPlan.build(card, opts(20, room))
      assert length(plan["moves"]) == 2

      assert {:error, :no_moves_for_place} =
               TimedPlan.build(
                 session([["push_up"], ["dip"]]),
                 opts(20, %{"available" => ["kettlebell", "floor"]})
               )
    end

    test "an unknown place is refused rather than defaulted" do
      assert {:error, {:bad_place, "gym"}} =
               TimedPlan.build(session([["push_up"], ["dip"]]), opts(20, %{"place" => "gym"}))
    end
  end

  defp build!(card, minutes) do
    {:ok, plan} = TimedPlan.build(card, opts(minutes))
    plan
  end
end
