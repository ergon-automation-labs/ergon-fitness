defmodule BotArmyFitness.Handlers.HrGraphHandlerTest do
  @moduledoc """
  `fitness.hr.graph` as a caller sees it: what it needs, what it defaults, and what it
  says when the beats are not there.
  """
  use ExUnit.Case
  @moduletag :handlers

  import Mox

  alias BotArmyFitness.Handlers.HrGraphHandler
  alias BotArmyFitness.HrStoreMock

  setup :set_mox_global
  setup :verify_on_exit!

  @session "00000000-0000-4000-8000-0000000000aa"

  setup do
    previous = Application.get_env(:bot_army_fitness, :hr_store)
    Application.put_env(:bot_army_fitness, :hr_store, BotArmyFitness.HrStoreMock)
    on_exit(fn -> Application.put_env(:bot_army_fitness, :hr_store, previous) end)
    :ok
  end

  describe "the newest session" do
    test "is read when no id is given, so a laptop can ask what the last one looked like" do
      stub(HrStoreMock, :latest_session, fn -> {:ok, @session} end)

      expect(HrStoreMock, :points, fn @session, 10 ->
        {:ok, [beat(~U[2026-10-16 10:00:00Z], 118), beat(~U[2026-10-16 10:00:10Z], 126)]}
      end)

      reply = decode(HrGraphHandler.handle_graph(request(%{})))

      assert reply["ok"] == true
      assert reply["data"]["session_id"] == @session
      assert reply["data"]["bucket_s"] == 10
      assert reply["data"]["beats"] == 2

      assert reply["data"]["graph"]["points"] == [
               %{"label" => "0:00", "value" => 118},
               %{"label" => "0:10", "value" => 126}
             ]
    end
  end

  describe "a named session" do
    test "uses the id and the bucket width it was given" do
      expect(HrStoreMock, :points, fn @session, 30 ->
        {:ok, [beat(~U[2026-10-16 10:00:00Z], 130)]}
      end)

      reply =
        decode(
          HrGraphHandler.handle_graph(request(%{"session_id" => @session, "bucket_s" => 30}))
        )

      assert reply["data"]["session_id"] == @session
      assert reply["data"]["bucket_s"] == 30
    end

    test "a session with no beats is an answer, not a refusal" do
      expect(HrStoreMock, :points, fn @session, _bucket -> {:ok, []} end)

      reply = decode(HrGraphHandler.handle_graph(request(%{"session_id" => @session})))

      assert reply["ok"] == true
      assert reply["data"]["beats"] == 0
      assert reply["data"]["graph"]["points"] == []
    end

    test "a host with no series cluster says which kind of nothing this is" do
      expect(HrStoreMock, :points, fn @session, _bucket -> {:error, :not_running} end)

      reply = decode(HrGraphHandler.handle_graph(request(%{"session_id" => @session})))

      assert reply["ok"] == false
      assert reply["code"] == "series_unavailable"
      assert reply["error"] =~ "time-series cluster"
    end

    test "a store that failed while running is a read failure, not an empty curve" do
      expect(HrStoreMock, :points, fn @session, _bucket -> {:error, :series_error} end)

      reply = decode(HrGraphHandler.handle_graph(request(%{"session_id" => @session})))

      assert reply["code"] == "read_failed"
    end
  end

  describe "what it refuses" do
    test "a bucket width outside the range, naming the range" do
      reply = decode(HrGraphHandler.handle_graph(request(%{"bucket_s" => 0})))

      assert reply["ok"] == false
      assert reply["code"] == "validation_error"
      assert reply["error"] =~ "between 1 and 300"
    end

    test "an upside-down zone, rather than shading the wrong band" do
      reply =
        decode(HrGraphHandler.handle_graph(request(%{"zone" => %{"lo" => 160, "hi" => 140}})))

      assert reply["code"] == "validation_error"
      assert reply["error"] =~ "lo below its hi"
    end

    test "a session id that is not a string" do
      reply = decode(HrGraphHandler.handle_graph(request(%{"session_id" => 42})))

      assert reply["code"] == "validation_error"
      assert reply["error"] =~ "must be a uuid"
    end
  end

  describe "the zone" do
    test "is echoed in the shape it was sent, for a page to shade" do
      expect(HrStoreMock, :points, fn @session, _bucket -> {:ok, []} end)

      reply =
        decode(
          HrGraphHandler.handle_graph(
            request(%{"session_id" => @session, "zone" => %{"lo" => 118, "hi" => 140}})
          )
        )

      assert reply["data"]["zone"] == %{"lo" => 118, "hi" => 140}
    end

    test "may be the pair the session was started with" do
      expect(HrStoreMock, :points, fn @session, _bucket -> {:ok, []} end)

      reply =
        decode(
          HrGraphHandler.handle_graph(request(%{"session_id" => @session, "zone" => [118, 140]}))
        )

      assert reply["data"]["zone"] == %{"lo" => 118, "hi" => 140}
    end

    test "is absent when the caller did not send one" do
      expect(HrStoreMock, :points, fn @session, _bucket -> {:ok, []} end)

      reply = decode(HrGraphHandler.handle_graph(request(%{"session_id" => @session})))

      assert Map.has_key?(reply["data"], "zone")
      assert is_nil(reply["data"]["zone"])
    end
  end

  describe "parity with the published schema" do
    test "the refusal codes are the ones the handler utters" do
      path =
        Path.expand("../../../../../schemas/bot_army_schemas_fitness/schemas", __DIR__)
        |> Path.join("fitness.hr.graph.reply.json")

      [_ok, refused] = path |> File.read!() |> Jason.decode!() |> Map.fetch!("oneOf")

      assert refused["properties"]["code"]["enum"] == [
               "series_unavailable",
               "read_failed",
               "validation_error"
             ]
    end
  end

  defp beat(at, bpm), do: %{"at" => DateTime.to_iso8601(at), "bpm" => bpm}

  defp request(payload) do
    %{
      "event" => "fitness.hr.graph",
      "tenant_id" => "00000000-0000-0000-0000-000000000001",
      "user_id" => "00000000-0000-0000-0000-000000000002",
      "payload" => payload
    }
  end

  defp decode(encoded) when is_binary(encoded), do: Jason.decode!(encoded)
end
