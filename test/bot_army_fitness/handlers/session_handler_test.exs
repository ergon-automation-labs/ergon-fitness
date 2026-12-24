defmodule BotArmyFitness.Handlers.SessionHandlerTest do
  @moduledoc """
  The three verbs as a caller sees them: what they need, and what they say when refused.
  """
  use ExUnit.Case
  @moduletag :handlers

  import Mox

  alias BotArmyFitness.Handlers.SessionHandler

  setup :set_mox_global
  setup :verify_on_exit!

  # START now proposes the plan as well as the numbers, and the plan is the coach's session
  # for the room: one day count, one history read, one room. A test that starts a session
  # therefore says what the coach would have read, even when it is nothing.
  setup do
    stub(BotArmyFitness.WorkoutStoreMock, :list, fn _tenant -> {:ok, []} end)
    stub(BotArmyFitness.WorkoutSetStoreMock, :distinct_days, fn _tenant -> {:ok, []} end)

    stub(BotArmyFitness.WorkoutSetStoreMock, :newest_per_exercise, fn _tenant, _movements ->
      {:ok, %{}}
    end)

    stub(BotArmyFitness.GearSetupStoreMock, :get, fn _tenant, _place -> {:ok, "floor"} end)
    stub(BotArmyFitness.GearSetupStoreMock, :equipment, fn _tenant, _place -> {:ok, nil} end)
    stub(BotArmyFitness.HrStoreMock, :latest_session, fn -> {:ok, nil} end)
    :ok
  end

  defp decode(reply) when is_binary(reply), do: Jason.decode!(reply)

  describe "fitness.session.start" do
    test "answers with the id and the window it opened" do
      assert %{"ok" => true, "data" => data} =
               decode(
                 SessionHandler.handle_start(%{
                   "minutes" => 5,
                   "zone" => %{"lo" => 130, "hi" => 150}
                 })
               )

      assert data["session_id"]
      assert data["zone"] == %{"lo" => 130, "hi" => 150}
      assert data["minutes"] == 5
      assert data["zone_source"] == "given"
      assert data["minutes_source"] == "given"
    end

    test "a body with no window starts on a proposed one, and says where it came from" do
      # The TRAIN card carries the minutes and nothing else. A door that refused it made
      # the one action on the screen a dead key.
      assert %{"ok" => true, "data" => data} =
               decode(SessionHandler.handle_start(%{"minutes" => 10}))

      assert data["zone"]["hi"] > data["zone"]["lo"]
      assert data["zone_source"] in ["last_plan", "observed", "default"]
      assert data["minutes"] == 10
      assert data["minutes_source"] == "given"
      assert Map.has_key?(data, "last")
      assert Map.has_key?(data, "observed")
    end

    test "answers with the clock it will tick: a warm-up, a cycle and a cool-down" do
      reply = decode(SessionHandler.handle_start(%{"minutes" => 20}))
      steps = reply["data"]["steps"]

      # The three phases, in the one order that is not a preference: the ends are once
      # each and the middle repeats, so the list has to begin with the warm-up and end with
      # the cool-down for `Session` to read it as a cycle at all.
      assert [%{"kind" => "warmup"} | _] = steps
      assert List.last(steps)["kind"] == "cooldown"
      assert Enum.any?(steps, &(&1["kind"] == "work"))
      assert Enum.any?(steps, &(&1["kind"] == "rest"))

      # Every block carries the seconds it is worth, and a zone: the page draws the window
      # it is given rather than computing one.
      assert Enum.all?(steps, &(is_integer(&1["seconds"]) and &1["seconds"] > 0))
      # The ends carry their own window -- a ramp is not a heart rate a person can be told
      # to hit -- while the work and rest blocks belong to the session's window.
      ends = Enum.filter(steps, &(&1["kind"] in ["warmup", "cooldown"]))
      assert Enum.all?(ends, &is_map(&1["zone"]))
      assert reply["data"]["steps_source"] == "default"
      assert reply["data"]["place"] == "home"
      assert reply["data"]["title"]
    end

    test "a routine the caller wrote is passed through, not replaced by a made-up plan" do
      steps = [
        %{"name" => "swing", "seconds" => 40},
        %{"name" => "rest", "seconds" => 20, "kind" => "rest"},
        %{"name" => "press", "seconds" => 40}
      ]

      reply =
        decode(
          SessionHandler.handle_start(%{
            "minutes" => 5,
            "zone" => %{"lo" => 120, "hi" => 140},
            "steps" => steps
          })
        )

      assert reply["data"]["steps_source"] == "given"
      assert Enum.map(reply["data"]["steps"], & &1["name"]) == ["swing", "rest", "press"]
    end

    test "two movements named is an EMOM, and no routine is built over it" do
      reply =
        decode(
          SessionHandler.handle_start(%{"minutes" => 5, "a" => "TGU 5/side", "b" => "Plyo 10"})
        )

      assert reply["data"]["steps"] == nil
      refute Map.has_key?(reply["data"], "steps_source")
    end

    test "a place this bot does not know is refused before a session exists" do
      reply = decode(SessionHandler.handle_start(%{"minutes" => 10, "place" => "gym"}))

      assert reply["ok"] == false
      assert reply["error"] =~ "home, louiza"
    end

    test "a body with nothing at all still starts, and none of it is claimed as yours" do
      assert %{"ok" => true, "data" => data} = decode(SessionHandler.handle_start(%{}))

      assert data["minutes"] > 0
      assert data["minutes_source"] in ["last_plan", "default"]
      assert data["zone_source"] in ["last_plan", "observed", "default"]
    end

    test "refuses an inverted window in a sentence a page can show" do
      reply =
        decode(
          SessionHandler.handle_start(%{
            "minutes" => 5,
            "zone" => %{"lo" => 160, "hi" => 140}
          })
        )

      assert reply["ok"] == false
      assert reply["error"] =~ "hi must exceed lo"
    end
  end

  describe "fitness.session.state" do
    test "asks for a session id, because a round number without one is fiction" do
      assert %{"ok" => false, "missing" => ["session_id"]} =
               decode(SessionHandler.handle_state(%{}))
    end

    test "a session the bot does not hold is a word, not a crash" do
      reply = decode(SessionHandler.handle_state(%{"session_id" => "nope"}))
      assert reply["ok"] == false
      assert reply["code"] == "not_found"
      assert reply["error"] =~ "no live session nope"
    end

    test "a reading is taken from the body, at the body's own clock" do
      {:ok, id, _session} =
        BotArmyFitness.SessionServer.start_session(%{
          "minutes" => 10,
          "zone" => %{"lo" => 130, "hi" => 150}
        })

      reply = decode(SessionHandler.handle_state(%{"session_id" => id, "bpm" => "142"}))

      assert reply["ok"] == true
      assert reply["data"]["bpm"] == 142
      assert reply["data"]["round"] == 1
      assert reply["data"]["verdict"] == "HOLD THIS"
    end
  end

  describe "fitness.session.finish" do
    test "needs a session id" do
      assert %{"ok" => false, "missing" => ["session_id"]} =
               decode(SessionHandler.handle_finish(%{}))
    end

    test "an unknown session is refused in the bot's own words" do
      reply = decode(SessionHandler.handle_finish(%{"session_id" => "gone"}))
      assert reply["ok"] == false
      assert reply["code"] == "not_found"
    end
  end

  describe "the fields each verb declares" do
    test "are the fields the refusals name, so the door and the answer cannot drift" do
      # Nothing: an empty body is a session on a proposed plan, not a refusal.
      assert SessionHandler.required_fields("fitness.session.start") == []
      assert SessionHandler.required_fields("fitness.session.state") == ["session_id"]
      assert SessionHandler.required_fields("fitness.session.finish") == ["session_id"]
    end
  end
end
