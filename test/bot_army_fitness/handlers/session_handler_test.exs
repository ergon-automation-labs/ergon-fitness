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
    end

    test "refuses a body with no window, and names the field" do
      assert %{"ok" => false, "code" => "missing_fields", "missing" => missing} =
               decode(SessionHandler.handle_start(%{"minutes" => 5}))

      assert missing == ["zone"]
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
      assert SessionHandler.required_fields("fitness.session.start") == ["minutes", "zone"]
      assert SessionHandler.required_fields("fitness.session.state") == ["session_id"]
      assert SessionHandler.required_fields("fitness.session.finish") == ["session_id"]
    end
  end
end
