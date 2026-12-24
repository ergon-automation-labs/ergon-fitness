defmodule BotArmyFitness.Handlers.HeartHandlerTest do
  @moduledoc """
  The all-day heart doors, read as the bytes a caller receives.

  Everything asserted here is a refusal or a decision that needs no cluster: the switch's
  own state and the day's arithmetic are tested beside their modules. What matters at the
  door is that a caller who asks for something impossible is told which part was
  impossible, in a shape a page can read.
  """

  use ExUnit.Case, async: true
  @moduletag :handlers

  alias BotArmyFitness.Handlers.HeartHandler

  @tenant "00000000-0000-0000-0000-000000000001"

  describe "handle_forget/1 -- both ends or nothing" do
    test "a window with no ends names both missing fields" do
      reply = decode(HeartHandler.handle_forget(request("fitness.heart.forget", %{})))

      assert reply["ok"] == false
      assert reply["code"] == "missing_fields"
      assert reply["missing"] == ["from", "to"]
      assert reply["error"] =~ "fitness.heart.forget needs"
    end

    test "one end is still missing the other" do
      reply =
        decode(
          HeartHandler.handle_forget(
            request("fitness.heart.forget", %{"from" => "2026-12-24T00:00:00Z"})
          )
        )

      assert reply["code"] == "missing_fields"
      assert reply["missing"] == ["to"]
    end

    test "a window that runs backwards is refused in words a person can act on" do
      reply =
        decode(
          HeartHandler.handle_forget(
            request("fitness.heart.forget", %{
              "from" => "2026-12-25T00:00:00Z",
              "to" => "2026-12-24T00:00:00Z"
            })
          )
        )

      assert reply["ok"] == false
      assert reply["code"] == "validation_error"
      assert reply["error"] == "from must be before to"
    end

    test "an end that is not an instant is named, not guessed at" do
      reply =
        decode(
          HeartHandler.handle_forget(
            request("fitness.heart.forget", %{"from" => "yesterday", "to" => 1_766_610_000})
          )
        )

      assert reply["code"] == "validation_error"
      assert reply["error"] == "from must be an ISO-8601 instant or epoch seconds"
    end
  end

  describe "handle_day/1 -- a day must parse" do
    test "a typo is refused rather than answered with today's numbers" do
      reply =
        decode(HeartHandler.handle_day(request("fitness.heart.day", %{"date" => "24-12-2026"})))

      assert reply["ok"] == false
      assert reply["code"] == "validation_error"
      assert reply["error"] == ~s(date must be YYYY-MM-DD, not "24-12-2026")
    end
  end

  describe "handle_keep/1 -- the switch takes a boolean" do
    test "a string is not a pause" do
      reply = decode(HeartHandler.handle_keep(request("fitness.heart.keep", %{"on" => "yes"})))

      assert reply["ok"] == false
      assert reply["code"] == "validation_error"
      assert reply["error"] == ~s(on must be true or false, not "yes")
    end
  end

  @doc "The required fields each verb declares, so a page can ask before it sends."
  test "each heart verb declares what it cannot answer without" do
    assert HeartHandler.required_fields("fitness.heart.forget") == ["from", "to"]
    assert HeartHandler.required_fields("fitness.heart.day") == []
    assert HeartHandler.required_fields("fitness.heart.keep") == []
  end

  describe "handle_backfill/1 -- the beats a phone held" do
    test "a batch larger than a call is refused whole, and says the number" do
      # Trimmed batches would delete beats the caller still holds: it is the only copy.
      beats = for n <- 1..301, do: %{"bpm" => 72, "at" => 1_798_131_000 + n / 10}

      reply =
        decode(
          HeartHandler.handle_backfill(request("fitness.heart.backfill", %{"beats" => beats}))
        )

      assert reply["ok"] == false
      assert reply["code"] == "validation_error"
      assert reply["error"] =~ "at most 300"
      assert reply["error"] =~ "nothing was kept"
    end

    test "a payload that is not a batch is named, not read as empty" do
      reply =
        decode(HeartHandler.handle_backfill(request("fitness.heart.backfill", %{"beats" => %{}})))

      assert reply["ok"] == false
      assert reply["code"] == "validation_error"
      assert reply["error"] =~ "beats must be a list of beats"
    end

    test "the door says it needs a batch" do
      assert HeartHandler.required_fields("fitness.heart.backfill") == ["beats"]
    end
  end

  defp request(subject, payload) do
    %{
      "event" => subject,
      "tenant_id" => @tenant,
      "user_id" => "00000000-0000-0000-0000-000000000002",
      "payload" => payload
    }
  end

  defp decode(encoded) when is_binary(encoded), do: Jason.decode!(encoded)
  defp decode(map) when is_map(map), do: map
end
