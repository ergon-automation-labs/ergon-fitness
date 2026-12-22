defmodule BotArmyFitness.Handlers.LensGreetingHandlerTest do
  use ExUnit.Case
  @moduletag :handlers

  import Mox

  alias BotArmyFitness.Handlers.LensGreetingHandler
  alias BotArmyFitness.LensGreetingStoreMock

  setup :set_mox_global
  setup :verify_on_exit!

  @tenant "00000000-0000-0000-0000-000000000001"
  @today ~D[2026-12-22]
  @yesterday ~D[2026-12-21]

  setup do
    Application.put_env(:bot_army_fitness, :lens_greeting_store, LensGreetingStoreMock)
    on_exit(fn -> Application.delete_env(:bot_army_fitness, :lens_greeting_store) end)
    :ok
  end

  describe "handle_greeting/1" do
    test "a house that has never been greeted is owed a welcome, and says it has no day" do
      # `day: nil` is not `day: "1970-01-01"`: there is no previous morning to name, and a
      # surface that printed one would be inventing a first hello that never happened.
      expect(LensGreetingStoreMock, :owed?, fn @tenant -> {:ok, %{owed: true, day: nil}} end)

      reply = decode(LensGreetingHandler.handle_greeting(request("fitness.lens.greeting")))

      assert reply["ok"] == true
      assert reply["data"] == %{"owed" => true, "day" => nil}
    end

    test "a morning already greeted is not owed again, and names the day it was given" do
      expect(LensGreetingStoreMock, :owed?, fn @tenant ->
        {:ok, %{owed: false, day: @today}}
      end)

      reply = decode(LensGreetingHandler.handle_greeting(request("fitness.lens.greeting")))

      assert reply["data"] == %{"owed" => false, "day" => "2026-12-22"}
    end

    test "yesterday's greeting is owed again, because the hello is daily" do
      # This is the line that makes it a training buddy rather than a manual.
      expect(LensGreetingStoreMock, :owed?, fn @tenant ->
        {:ok, %{owed: true, day: @yesterday}}
      end)

      reply = decode(LensGreetingHandler.handle_greeting(request("fitness.lens.greeting")))

      assert reply["data"] == %{"owed" => true, "day" => "2026-12-21"}
    end

    test "a log that could not be read is a refusal, never a fresh morning" do
      # An outage drawn as "not greeted yet" greets her twice in a day, and the row exists
      # to stop exactly that. The refusal is a sentence a caller could print.
      expect(LensGreetingStoreMock, :owed?, fn @tenant -> {:error, :database_error} end)

      reply = decode(LensGreetingHandler.handle_greeting(request("fitness.lens.greeting")))

      assert reply["ok"] == false
      assert reply["code"] == "read_failed"
      refute Map.has_key?(reply, "data")
      assert reply["error"] =~ "greeting"
    end
  end

  describe "handle_greeted/1" do
    test "the build travels with the greeting, and the answer is the state it wrote" do
      expect(LensGreetingStoreMock, :mark, fn @tenant, "0.1.22" ->
        {:ok, %{owed: false, day: @today}}
      end)

      reply = decode(LensGreetingHandler.handle_greeted(payload(%{"build" => "0.1.22"})))

      assert reply["data"] == %{"owed" => false, "day" => "2026-12-22"}
    end

    test "a caller that names no build records none, rather than the empty string" do
      expect(LensGreetingStoreMock, :mark, fn @tenant, nil ->
        {:ok, %{owed: false, day: @today}}
      end)

      reply = decode(LensGreetingHandler.handle_greeted(payload(%{})))

      assert reply["ok"] == true
    end

    test "a write that fails is a failure the caller can see" do
      expect(LensGreetingStoreMock, :mark, fn _tenant, _build -> {:error, :database_error} end)

      reply = decode(LensGreetingHandler.handle_greeted(payload(%{"build" => "0.1.22"})))

      assert reply["ok"] == false
      assert reply["code"] == "read_failed"
    end
  end

  describe "handle_ungreeted/1" do
    test "the re-arm is owed again, and names the day it fell back to" do
      expect(LensGreetingStoreMock, :undo, fn @tenant -> {:ok, %{owed: true, day: @yesterday}} end)

      reply = decode(LensGreetingHandler.handle_ungreeted(request("fitness.lens.ungreeted")))

      assert reply["data"] == %{"owed" => true, "day" => "2026-12-21"}
    end
  end

  # The day compared is the house's day, not Greenwich's. Pinning it here is what keeps
  # this suite from changing meaning at six in the evening, which is the whole reason
  # `HouseholdDay` has a seam.
  describe "the day it means" do
    test "HouseholdDay answers the pinned day when a test pins one" do
      Application.put_env(:bot_army_fitness, :household_today, fn -> ~D[2026-01-01] end)
      on_exit(fn -> Application.delete_env(:bot_army_fitness, :household_today) end)

      assert BotArmyFitness.HouseholdDay.today() == ~D[2026-01-01]
    end
  end

  defp request(subject) do
    %{
      "event" => subject,
      "tenant_id" => @tenant,
      "user_id" => "00000000-0000-0000-0000-000000000002",
      "payload" => %{}
    }
  end

  defp payload(body) do
    %{
      "event" => "fitness.lens.greeted",
      "tenant_id" => @tenant,
      "user_id" => "00000000-0000-0000-0000-000000000002",
      "payload" => body
    }
  end

  defp decode(encoded) when is_binary(encoded), do: Jason.decode!(encoded)
end
