defmodule BotArmyFitness.Modules.HeartRateTest do
  use ExUnit.Case, async: true

  alias BotArmyFitness.Modules.HeartRate

  # The module exists because a caller watching a pulse could not ask "now": every read of
  # the heart was shaped as a session, a curve, or a day. These tests pin the two things
  # that make it usable -- one shape, and a way to find it -- and the three ways a strap
  # can be honest about not having a reading.

  describe "describe/0" do
    test "names itself as a capability the registry can index" do
      described = HeartRate.describe()

      assert described["module"] == "heart_rate"
      assert "heart_rate" in described["capabilities"]
      assert HeartRate.subject() in described["subjects"]
    end

    test "states the answer it will give, so a cache knows what it is caching" do
      answer = HeartRate.describe()["answer"]

      for field <-
            ~w(module version window_s unit bpm beats expected_beats last_beat_at age_s stale source) do
        assert Map.has_key?(answer, field), "describe/0 forgot #{field}"
      end
    end

    test "list/0 is the module list, not a copy of one module's answer" do
      assert [described] = HeartRate.list()
      assert described["module"] == "heart_rate"
    end
  end

  describe "shape/2 with a strap that is reporting" do
    test "answers the average, the range, and how long ago it last spoke" do
      reading = %{
        "beats" => 58,
        "avg" => 78.34,
        "min" => 66.0,
        "max" => 94.5,
        "last_beat_at" => "2026-12-30T18:24:00Z",
        "age_s" => 4.4
      }

      shaped = HeartRate.shape(reading, 60)

      assert shaped["bpm"] == %{"avg" => 78.3, "min" => 66.0, "max" => 94.5}
      assert shaped["beats"] == 58
      assert shaped["age_s"] == 4
      assert shaped["stale"] == false
      assert shaped["source"] == "strap"
      assert shaped["last_beat_at"] == "2026-12-30T18:24:00Z"
    end

    test "expected_beats is the window itself, so a dropout is visible as a number" do
      # 12 beats in 60 seconds is a strap notifying at 0.2 Hz, or a dropout. An average
      # alone would have hidden that; the two counts side by side cannot.
      shaped =
        HeartRate.shape(
          %{"beats" => 12, "age_s" => 2, "avg" => 70.0, "min" => 68.0, "max" => 72.0},
          60
        )

      assert shaped["beats"] == 12
      assert shaped["expected_beats"] == 60
    end

    test "an old reading is history, not a pulse" do
      shaped =
        HeartRate.shape(
          %{"beats" => 60, "age_s" => 20.0, "avg" => 70.0, "min" => 68.0, "max" => 72.0},
          60
        )

      assert shaped["stale"] == true
      assert shaped["age_s"] == 20
    end

    test "fifteen seconds of silence is the boundary, and it is not stale" do
      shaped =
        HeartRate.shape(
          %{"beats" => 45, "age_s" => 15.0, "avg" => 70.0, "min" => 68.0, "max" => 72.0},
          60
        )

      assert shaped["stale"] == false
    end
  end

  describe "shape/2 with no strap on a body" do
    test "an empty window is an answer, not a refusal" do
      shaped =
        HeartRate.shape(
          %{
            "beats" => 0,
            "avg" => nil,
            "min" => nil,
            "max" => nil,
            "last_beat_at" => nil,
            "age_s" => nil
          },
          60
        )

      assert shaped == %{
               "bpm" => nil,
               "beats" => 0,
               "expected_beats" => 60,
               "last_beat_at" => nil,
               "age_s" => nil,
               "stale" => true,
               "source" => "none"
             }
    end
  end

  describe "snapshot/1 argument handling" do
    test "a window that is not a number is refused before anything is read" do
      assert {:error, {:bad_window, "soon"}} = HeartRate.snapshot(%{"window_s" => "soon"})
      assert {:error, {:bad_window, 0}} = HeartRate.snapshot(%{"window_s" => 0})
      assert {:error, {:bad_window, -5}} = HeartRate.snapshot(%{"window_s" => -5})
    end
  end
end
