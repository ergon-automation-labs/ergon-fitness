defmodule BotArmyFitness.Handlers.TelemetryHandlerTest do
  @moduledoc """
  The five telemetry controls as the lens presses them, and the session that closes itself.
  """
  use ExUnit.Case
  @moduletag :handlers

  import Mox

  alias BotArmyFitness.Handlers.{TelemetryHandler, MarkerHandler}
  alias BotArmyFitness.{HouseStop, Session, SessionServer}

  @registry BotArmyFitness.SessionRegistry
  @twenty_minutes 20 * 60 * 1000

  setup :set_mox_global
  setup :verify_on_exit!

  setup do
    stub(BotArmyFitness.HrStoreMock, :append, fn _ -> :ok end)
    stub(BotArmyFitness.HrStoreMock, :zone_seconds, fn _, _, _ -> {:ok, 0} end)
    stub(BotArmyFitness.HouseStopMock, :call, fn -> :ok end)
    TelemetryHandler.handle_logout(%{})
    on_exit(fn -> Enum.each(SessionServer.open_telemetry_ids(), &stop/1) end)
    :ok
  end

  defp said(reply) when is_binary(reply), do: Jason.decode!(reply)

  defp start do
    assert %{"ok" => true, "data" => %{"status" => "ON", "session_id" => id}} =
             said(TelemetryHandler.handle_toggle(%{"on" => "true"}))

    id
  end

  defp pid(id) do
    [{pid, _}] = Registry.lookup(@registry, id)
    pid
  end

  defp stop(id),
    do: DynamicSupervisor.terminate_child(BotArmyFitness.SessionSupervisor, pid(id))

  defp held(id), do: :sys.get_state(pid(id))

  describe "Training" do
    test "on opens one session, and on again answers with the same one" do
      id = start()
      assert start() == id
      assert SessionServer.open_telemetry_ids() == [id]
    end

    test "off closes it, and off again is still ok" do
      start()

      assert %{"ok" => true, "data" => %{"status" => "OFF", "closed" => 1}} =
               said(TelemetryHandler.handle_toggle(%{"on" => "false"}))

      assert %{"ok" => true, "data" => %{"status" => "OFF", "closed" => 0}} =
               said(TelemetryHandler.handle_toggle(%{"on" => "false"}))
    end

    test "an envelope is read like a plain body" do
      assert %{"data" => %{"status" => "ON"}} =
               said(TelemetryHandler.handle_toggle(%{"payload" => %{"on" => true}}))
    end
  end

  describe "Log Out" do
    test "ends the session and writes no workout" do
      # No :create expectation: a workout written here would fail the test.
      id = start()

      assert %{"ok" => true, "data" => %{"status" => "OFF", "closed" => 1}} =
               said(TelemetryHandler.handle_logout(%{}))

      assert SessionServer.open_telemetry_ids() == []
      assert held(id).logged["workout_id"] == nil
    end

    test "ends the second session too, not the one already closed" do
      first = start()
      TelemetryHandler.handle_logout(%{})
      second = start()
      refute second == first

      assert %{"data" => %{"closed" => 1}} = said(TelemetryHandler.handle_logout(%{}))
      assert held(second).logged
      assert SessionServer.open_telemetry_ids() == []
    end

    test "calls the stop even with no session open, and Training off does not" do
      expect(BotArmyFitness.HouseStopMock, :call, 1, fn -> :ok end)
      TelemetryHandler.handle_toggle(%{"on" => "false"})
      assert %{"data" => %{"house" => "stopped"}} = said(TelemetryHandler.handle_logout(%{}))
    end

    test "never says it worked when the house did not hear, and still ends the session" do
      start()
      stub(BotArmyFitness.HouseStopMock, :call, fn -> {:error, :timeout} end)

      assert %{"ok" => false, "error" => "the house did not hear the stop" <> _} =
               said(TelemetryHandler.handle_logout(%{}))

      assert SessionServer.open_telemetry_ids() == []
    end

    test "only a reply that says the stop is in place counts as heard" do
      yes = %{"ok" => true, "data" => %{"window" => %{"paused" => true}}}
      assert HouseStop.heard({:ok, yes}) == :ok
      assert HouseStop.heard({:ok, %{body: Jason.encode!(yes)}}) == :ok

      for no <- [
            {:ok, %{"ok" => true, "data" => %{"window" => %{"paused" => false}}}},
            {:ok, %{"ok" => false, "error" => "x"}},
            {:ok, "not json"},
            {:error, :timeout},
            {:timeout, 3_000}
          ] do
        assert {:error, _} = HouseStop.heard(no)
      end
    end

    test "works while paused" do
      start()
      TelemetryHandler.handle_pause(%{})

      assert %{"ok" => true, "data" => %{"closed" => 1}} =
               said(TelemetryHandler.handle_logout(%{}))
    end

    test "closes every open session, and leaves a workout alone" do
      start()

      {:ok, _, _} =
        SessionServer.start_session(%{
          "type" => "telemetry",
          "minutes" => 5,
          "zone" => %{"lo" => 60, "hi" => 100}
        })

      {:ok, workout, _} =
        SessionServer.start_session(%{"minutes" => 5, "zone" => %{"lo" => 130, "hi" => 150}})

      assert %{"data" => %{"closed" => 2}} = said(TelemetryHandler.handle_logout(%{}))
      assert held(workout).logged == nil
      stop(workout)
    end

    test "with nothing open is ok, never a refusal" do
      assert %{"ok" => true, "data" => %{"status" => "OFF", "closed" => 0}} =
               said(TelemetryHandler.handle_logout(%{}))
    end
  end

  describe "the status" do
    defp status, do: said(TelemetryHandler.handle_status(%{}))

    test "is OFF before a session, ON during it, and OFF after Log Out" do
      assert %{"ok" => true, "data" => %{"status" => "OFF", "soma" => "off"}} = status()
      id = start()

      assert %{"data" => %{"status" => "ON", "session_id" => ^id, "paused" => false}} = status()

      TelemetryHandler.handle_logout(%{})
      assert %{"data" => %{"status" => "OFF"}} = status()
    end

    test "says paused and SOMA as they are set, and looking changes neither" do
      start()
      TelemetryHandler.handle_pause(%{})
      TelemetryHandler.handle_state(%{"key" => "cannabis"})

      for _ <- 1..2 do
        assert %{"data" => %{"paused" => true, "soma" => "on"}} = status()
      end
    end
  end

  describe "Pause" do
    test "turns on, then off" do
      start()
      assert %{"data" => %{"paused" => true}} = said(TelemetryHandler.handle_pause(%{}))
      assert %{"data" => %{"paused" => false}} = said(TelemetryHandler.handle_pause(%{}))
    end

    test "with nothing open says so" do
      assert %{"ok" => false, "error" => "no active telemetry session"} =
               said(TelemetryHandler.handle_pause(%{}))
    end
  end

  describe "SOMA" do
    test "turns on, then off" do
      start()
      press = %{"key" => "cannabis", "value" => "on"}
      assert %{"data" => %{"value" => true}} = said(TelemetryHandler.handle_state(press))
      assert %{"data" => %{"value" => false}} = said(TelemetryHandler.handle_state(press))
    end

    test "with nothing open, or an unknown key, is refused" do
      assert %{"ok" => false} = said(TelemetryHandler.handle_state(%{"key" => "cannabis"}))

      assert %{"ok" => false, "error" => "unknown state key"} =
               said(TelemetryHandler.handle_state(%{"key" => "other"}))
    end
  end

  describe "the markers" do
    test "land on the open session" do
      id = start()

      assert %{"ok" => true, "data" => %{"session_id" => ^id, "marker" => marker}} =
               said(MarkerHandler.handle_mark(%{"label" => "chastity_thought"}))

      assert marker["label"] == "chastity_thought"
      assert [%{label: "chastity_thought"}] = held(id).markers
    end

    test "are refused once the session is closed, or without a label" do
      id = start()
      assert %{"ok" => false} = said(MarkerHandler.handle_mark(%{}))
      TelemetryHandler.handle_logout(%{})

      assert %{"ok" => false} = said(MarkerHandler.handle_mark(%{"label" => "x"}))

      assert %{"ok" => false} =
               said(MarkerHandler.handle_mark(%{"label" => "x", "session_id" => id}))
    end
  end

  describe "through the consumer, with the plain bodies the lens sends" do
    defp press(subject, body) do
      state = %{subscriptions: [], conn: nil, opts: [], reconnect_attempt: 0}
      msg = %{topic: subject, body: Jason.encode!(body), headers: [], reply_to: nil}
      assert {:noreply, ^state} = BotArmyFitness.NATS.Consumer.handle_info({:msg, msg}, state)
    end

    test "every control reaches the session" do
      press("fitness.telemetry.toggle", %{"on" => "true"})
      assert [id] = SessionServer.open_telemetry_ids()

      press("fitness.telemetry.pause", %{})
      press("fitness.telemetry.state", %{"key" => "cannabis", "value" => "on"})
      press("fitness.session.mark", %{"label" => "cage_focus"})

      assert %{session: %{paused: true, cannabis: true}, markers: [%{label: "cage_focus"}]} =
               held(id)

      press("fitness.telemetry.logout", %{})
      assert SessionServer.open_telemetry_ids() == []
    end
  end

  describe "the auto-close" do
    defp backdate(id, fields), do: :sys.replace_state(pid(id), &Map.merge(&1, fields))

    defp check(id) do
      send(pid(id), :check_sleep)
      held(id).logged
    end

    test "closes a session no heartbeat ever reached" do
      id = start()
      backdate(id, %{opened_at: Session.now_ms() - @twenty_minutes})
      assert check(id)
      assert SessionServer.open_telemetry_ids() == []
    end

    test "closes twenty minutes after the last heartbeat" do
      id = start()
      backdate(id, %{last_beat: %{bpm: 70, at: Session.now_ms() - @twenty_minutes}})
      assert check(id)
    end

    test "leaves a new session, and an old one still beating, open" do
      id = start()
      refute check(id)

      backdate(id, %{opened_at: Session.now_ms() - 5 * @twenty_minutes})
      SessionServer.beat_all(70)
      refute check(id)
    end
  end
end
