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
      # A warm-up at one number for three minutes is a wait. Three windows, each starting
      # where the last ended, and the last one ending at the bottom of the work window.
      plan = build!(session([["push_up"], ["dip"]]), 20)
      warmup = Enum.filter(plan["steps"], &(&1["kind"] == "warmup"))

      assert length(warmup) == 3
      assert Enum.map(warmup, & &1["zone"]["lo"]) == [90, 100, 110]
      assert List.last(warmup)["zone"]["hi"] == 120

      Enum.chunk_every(warmup, 2, 1, :discard)
      |> Enum.each(fn [a, b] -> assert a["zone"]["hi"] == b["zone"]["lo"] end)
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
