defmodule BotArmyFitness.MovementGuideTest do
  @moduledoc """
  Two facts that must stay true as the coach grows: every movement it can name says what to
  do with the body, and Louiza's room can do every session it is offered.

  Abby, mid-session on 2026-12-24: "mobility, warmup does not tell us anything useful."
  A name is only useful to somebody who already knows the movement, so a movement without a
  `how` is a movement the lens cannot teach -- and the lens is the only screen there is.

  The second fact is the room. Louiza's place is a kettlebell, a sturdy chair and the floor;
  a plan that leads with a lat pulldown there is a plan she cannot start.
  """
  use ExUnit.Case, async: true

  alias BotArmyFitness.{Coach, ExerciseCatalog, Gear, MovementGuide, TimedPlan}

  # The blocks at either end of a session. They are movements, not menu entries: nobody logs
  # a set of marching, so they are named here rather than in the gym's catalog.
  @ends ~w(march arm_circles cat_cow hip_hinge fast_march slow_walk childs_pose knee_hug)

  @lens_chars 88

  describe "every movement can be taught" do
    test "every option in every coach slot has a line to read" do
      options =
        for session <- Coach.sessions(),
            slot <- session["slots"],
            value <- List.wrap(slot["options"]),
            uniq: true,
            do: value

      assert length(options) > 40

      assert Enum.reject(options, &is_binary(MovementGuide.how(&1))) == []
    end

    test "every block at the ends of a session has a line and a name" do
      for value <- @ends do
        assert is_binary(MovementGuide.how(value)), "#{value} has no how"
        assert is_binary(MovementGuide.name(value)), "#{value} has no name"
      end
    end

    test "a line fits the glass, and is one sentence a person can follow" do
      for value <- Enum.uniq(@ends ++ coach_options()) do
        how = MovementGuide.how(value)

        assert String.length(how) <= @lens_chars,
               "#{value} is #{String.length(how)} characters: #{how}"

        refute how =~ "\n", "#{value} carries a newline; the lens wraps, the guide does not"
      end
    end

    test "a movement the guide does not know answers nil, never a guess" do
      assert MovementGuide.how("not_a_movement") == nil
      assert MovementGuide.name("not_a_movement") == nil
    end
  end

  describe "Louiza's room" do
    test "is a kettlebell, a chair and the floor" do
      assert Gear.room_equipment("louiza") == ["kettlebell", "chair", "floor"]
    end

    test "home is the whole gym, because the rack is in it" do
      assert Gear.room_equipment("home") == ExerciseCatalog.equipment_values()
      assert Gear.room_equipment(nil) == ExerciseCatalog.equipment_values()
    end

    test "every session the coach offers can be done there, and no slot is left holding a bar" do
      # The same room filter the door uses, on the raw card: no `"pick"` on any slot, so
      # `TimedPlan` asks the room and the machine's position itself.
      available = Gear.room_equipment("louiza")

      for session <- Coach.sessions() do
        card = %{"label" => session["label"], "slots" => session["slots"]}

        assert {:ok, plan} =
                 TimedPlan.build(
                   card,
                   %{
                     "minutes" => 20,
                     "zone" => %{"lo" => 120, "hi" => 140},
                     "place" => "louiza",
                     "available" => available
                   }
                 )

        movements =
          plan["steps"]
          |> Enum.filter(&(&1["kind"] == "work"))
          |> Enum.map(& &1["value"])
          |> Enum.uniq()

        assert length(movements) >= 2, "#{session["value"]} has fewer than two movements there"

        for movement <- movements do
          assert ExerciseCatalog.available?(movement, available),
                 "#{movement} in #{session["value"]} is not in Louiza's room"

          refute movement in ~w(lat_pulldown pull_up chin_up dip dip_bar_push_up inverted_row),
                 "#{movement} needs bars, and there are no bars there"
        end
      end
    end

    test "the chair is enough for a split squat, a press and a squat" do
      # The three movements the chair buys back: the back foot on the seat, the hands on the
      # seat, and a bottom that knows where to stop.
      available = Gear.room_equipment("louiza")

      for value <- ~w(bulgarian_split_squat incline_push_up chair_squat) do
        assert ExerciseCatalog.available?(value, available)
        assert is_binary(MovementGuide.how(value))
      end

      # A chair is not a bench of dumbbells: the bell is what loads these.
      assert ExerciseCatalog.pieces_for("bulgarian_split_squat") == ["dumbbells", "chair"]
      assert ExerciseCatalog.pieces_for("incline_push_up") == ["chair"]
      assert ExerciseCatalog.pieces_for("chair_squat") == ["chair"]
    end

    test "no chair dips: the shoulders are the reason the chair is not a dip station" do
      # The movement the room must never be offered. `dip` needs the bars, and it stays that
      # way however many chairs the flat owns.
      assert ExerciseCatalog.pieces_for("dip") == ["dip_bars"]
      refute ExerciseCatalog.available?("dip", Gear.room_equipment("louiza"))
    end
  end

  defp coach_options do
    for session <- Coach.sessions(),
        slot <- session["slots"],
        value <- List.wrap(slot["options"]),
        uniq: true,
        do: value
  end
end
