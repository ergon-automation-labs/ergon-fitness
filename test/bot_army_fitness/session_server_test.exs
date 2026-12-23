defmodule BotArmyFitness.SessionServerTest do
  @moduledoc """
  The session as a process: it writes the workout once, ends on the clock, and reads its
  own run back from the log.
  """
  use ExUnit.Case
  @moduletag :handlers

  import Mox

  alias BotArmyFitness.Session
  alias BotArmyFitness.SessionServer

  setup :set_mox_global
  setup :verify_on_exit!

  defp open(overrides \\ %{}) do
    params =
      Map.merge(
        %{
          "minutes" => 1,
          "zone" => %{"lo" => 130, "hi" => 150},
          "a" => "TGU 5/side",
          "b" => "Plyo 10"
        },
        overrides
      )

    {:ok, id, session} = SessionServer.start_session(params)
    {id, session}
  end

  describe "the clock ends it" do
    test "the first read past the plan writes the workout and reports the summary once" do
      test_pid = self()
      started = Session.now_ms()

      expect(BotArmyFitness.WorkoutStoreMock, :create, fn payload ->
        send(test_pid, {:created, payload})
        {:ok, %{"id" => "w-1", "title" => payload["title"]}}
      end)

      expect(BotArmyFitness.WorkoutStoreMock, :list, fn _tenant ->
        {:ok, [%{"date" => Date.utc_today()}]}
      end)

      {id, _} = open(%{"minutes" => 1, "started_at" => started - 61_000})

      assert {:ok, %{finished: finished}} = SessionServer.state(id, 140)
      assert finished["workout_id"] == "w-1"
      assert finished["minutes"] == 1
      assert finished["streak"] == 1
      assert_received {:created, payload}
      assert payload["duration_minutes"] == 1
      assert payload["exercise_type"] == "hiit"
      assert payload["title"] =~ "EMOM 1"

      # What the session measured and the table now has a column for: the score is a
      # number other surfaces can sum, not a phrase inside the title.
      assert payload["zone_seconds"] == finished["zone_s"]
      assert payload["score"] == finished["score"]

      # A second read does not write a second row.
      assert {:ok, %{finished: again}} = SessionServer.state(id, 140)
      assert again["workout_id"] == "w-1"
    end

    test "a plan still running reports a state and no summary" do
      {id, _} = open()

      assert {:ok, %{finished: nil, snapshot: snapshot}} = SessionServer.state(id, 140)
      assert snapshot["round"] == 1
      assert snapshot["of"] == 1
      assert snapshot["verdict"] == "HOLD THIS"
    end
  end

  describe "leaving early" do
    test "finish writes what the session actually did" do
      started = Session.now_ms()
      test_pid = self()

      expect(BotArmyFitness.WorkoutStoreMock, :create, fn payload ->
        send(test_pid, {:created, payload})
        {:ok, %{"id" => "w-2", "title" => payload["title"]}}
      end)

      expect(BotArmyFitness.WorkoutStoreMock, :list, fn _ -> {:ok, []} end)

      {id, _} = open(%{"minutes" => 10, "started_at" => started - 180_000})
      assert {:ok, summary} = SessionServer.finish(id)

      assert summary["workout_id"] == "w-2"
      assert summary["minutes"] == 10
      assert_received {:created, payload}
      assert payload["title"] =~ "EMOM 10"
    end
  end

  describe "the run comes from the log" do
    test "a streak is the bot's own history, not a number the lens kept" do
      today = BotArmyFitness.HouseholdDay.today()
      yesterday = Date.add(today, -1)

      expect(BotArmyFitness.WorkoutStoreMock, :create, fn payload ->
        {:ok, %{"id" => "w-3", "title" => payload["title"]}}
      end)

      expect(BotArmyFitness.WorkoutStoreMock, :list, fn _ ->
        {:ok, [%{"date" => today}, %{"date" => yesterday}, %{"date" => Date.add(today, -5)}]}
      end)

      {id, _} = open(%{"minutes" => 1, "started_at" => Session.now_ms() - 61_000})
      assert {:ok, %{finished: finished}} = SessionServer.state(id, 140)

      assert finished["streak"] == 2
      assert finished["best"] == 2
      assert finished["sessions"] == 3
    end
  end

  describe "the beat and the session" do
    test "a beat credits the interval, and no session means no answer" do
      assert {:error, :not_found} = SessionServer.state("nope", 140)
      assert SessionServer.beat_all(148) == :ok
      assert SessionServer.beat_all(nil) == :ok
    end

    test "a beat is kept, a poll is not, and the clock names the beats after the workout" do
      # The defect this pins: `fitness.session.state` also carries a bpm, so appending from
      # the tick would keep a row for every look the lens took and inflate `zone_seconds`
      # by however often a page refreshed. Only the beat door writes.
      Application.put_env(:bot_army_fitness, :hr_store, BotArmyFitness.HrStoreMock)

      on_exit(fn ->
        Application.put_env(:bot_army_fitness, :hr_store, BotArmyFitness.HrStore.Null)
      end)

      # Collected rather than asserted per call: `beat_all` reaches every session on the
      # node, including ones a previous test left open, so the filter is the session id.
      {:ok, kept} = Agent.start_link(fn -> [] end)

      stub(BotArmyFitness.HrStoreMock, :append, fn beat ->
        Agent.update(kept, &[beat | &1])
        :ok
      end)

      stub(BotArmyFitness.HrStoreMock, :zone_seconds, fn _id, lo, hi ->
        assert {lo, hi} == {130, 150}
        {:ok, 40}
      end)

      expect(BotArmyFitness.WorkoutStoreMock, :create, fn p ->
        {:ok, %{"id" => "w-9", "title" => p["title"]}}
      end)

      expect(BotArmyFitness.WorkoutStoreMock, :list, fn _ -> {:ok, []} end)

      expect(BotArmyFitness.HrStoreMock, :attach_workout, fn _session_id, workout_id ->
        assert workout_id == "w-9"
        {:ok, 2}
      end)

      # Ten minutes and just started: the clock must not end it between the two beats, or
      # the second beat is heard by a session that has already logged and is dropped.
      {id, _} = open(%{"minutes" => 10, "started_at" => Session.now_ms()})
      SessionServer.beat_all(140)
      SessionServer.beat_all(141)
      _ = SessionServer.state(id, 145)

      mine = Agent.get(kept, fn all -> all |> Enum.filter(&(&1.session_id == id)) end)
      assert mine |> Enum.map(& &1.bpm) |> Enum.sort() == [140, 141]
      assert Enum.all?(mine, &match?(%DateTime{}, &1.at))

      assert {:ok, summary} = SessionServer.finish(id)
      # Forty seconds from the beats, not from the one poll that happened to land in the window.
      assert summary["zone_s"] == 40
    end

    test "a poll that brings no reading is answered with the beat the session holds" do
      # The defect this pins: the page and the bot reach the strap by different roads. On
      # 2026-12-23 the beats were on 4222 and in the store while `fleet fit` could not
      # reach the bridge for a tick, so the page said `NO BEAT` about a session with a
      # beat in it. "No bpm in the question" is not "no bpm in the room".
      Application.put_env(:bot_army_fitness, :hr_store, BotArmyFitness.HrStoreMock)

      on_exit(fn ->
        Application.put_env(:bot_army_fitness, :hr_store, BotArmyFitness.HrStore.Null)
      end)

      stub(BotArmyFitness.HrStoreMock, :append, fn _beat -> :ok end)

      {id, _} = open(%{"minutes" => 10, "started_at" => Session.now_ms()})
      SessionServer.beat_all(138)
      # A call to the session's own process is a barrier: when this answers, the beat above
      # has been handled.
      _ = SessionServer.state(id, 139)

      assert {:ok, %{snapshot: held}} = SessionServer.state(id, nil)
      assert held["bpm"] == 138

      # A caller that did bring a reading is still believed over the one in memory.
      assert {:ok, %{snapshot: live}} = SessionServer.state(id, 151)
      assert live["bpm"] == 151
    end

    test "a beat older than the strap's own interval is not repeated as if it were live" do
      # A stopped strap must not keep drawing a heart rate: the same rule the bridge applies
      # to its own `stale` flag. Ten seconds is the window; eleven is silence, not a memory.
      Application.put_env(:bot_army_fitness, :hr_store, BotArmyFitness.HrStoreMock)

      on_exit(fn ->
        Application.put_env(:bot_army_fitness, :hr_store, BotArmyFitness.HrStore.Null)
      end)

      stub(BotArmyFitness.HrStoreMock, :append, fn _beat -> :ok end)

      {id, _} = open(%{"minutes" => 10, "started_at" => Session.now_ms()})
      SessionServer.beat_all(138)
      _ = SessionServer.state(id, 139)

      later = Session.now_ms() + 11_000
      assert {:ok, %{snapshot: cold}} = SessionServer.state(id, nil, later)
      assert is_nil(cold["bpm"])
    end

    test "a store that refuses the beat says so once, and the session goes on" do
      # A beat the store will not keep is not a reason to end the workout -- but it was
      # silent for two sessions on 2026-12-22, at `:debug`, which is how a whole feature
      # stayed invisible. Once per session, at a level somebody reads.
      import ExUnit.CaptureLog

      Application.put_env(:bot_army_fitness, :hr_store, BotArmyFitness.HrStoreMock)

      on_exit(fn ->
        Application.put_env(:bot_army_fitness, :hr_store, BotArmyFitness.HrStore.Null)
      end)

      stub(BotArmyFitness.HrStoreMock, :append, fn _beat -> {:error, :series_error} end)

      {id, _} = open(%{"minutes" => 10, "started_at" => Session.now_ms()})

      log =
        capture_log(fn ->
          SessionServer.beat_all(140)
          SessionServer.beat_all(141)
          # A cast is fire-and-forget, so the log has not been written when `beat_all`
          # returns. The poll is a call to the same process: when it answers, both beats
          # have been handled.
          _ = SessionServer.state(id, 140)
        end)

      mine = log |> String.split("\n") |> Enum.filter(&String.contains?(&1, id))
      assert length(mine) == 1
      assert hd(mine) =~ "beats are not being kept"
      assert hd(mine) =~ "series_error"

      # The session is still a session: the beat still counts toward the interval.
      assert {:ok, %{snapshot: snapshot}} = SessionServer.state(id, 140)
      assert snapshot["session_id"] == id
      refute snapshot["done"]
    end

    test "a session that ended is no longer findable, so the lens cannot paint a round" do
      expect(BotArmyFitness.WorkoutStoreMock, :create, fn p ->
        {:ok, %{"id" => "w-4", "title" => p["title"]}}
      end)

      expect(BotArmyFitness.WorkoutStoreMock, :list, fn _ -> {:ok, []} end)

      {id, _} = open(%{"minutes" => 1, "started_at" => Session.now_ms() - 61_000})
      assert {:ok, _} = SessionServer.state(id, 140)

      # The process stays up so the second read is idempotent, but `finish` answers with
      # the same summary rather than a fresh one.
      assert {:ok, summary} = SessionServer.finish(id)
      assert summary["workout_id"] == "w-4"
    end
  end

  describe "the plan it ran" do
    test "is kept on the row, so the next session can repeat it exactly" do
      test_pid = self()

      expect(BotArmyFitness.WorkoutStoreMock, :create, fn payload ->
        send(test_pid, {:created, payload})
        {:ok, %{"id" => "w-p", "title" => payload["title"]}}
      end)

      expect(BotArmyFitness.WorkoutStoreMock, :list, fn _ -> {:ok, []} end)

      {id, _} = open(%{"minutes" => 1, "started_at" => Session.now_ms() - 61_000})
      assert {:ok, _} = SessionServer.state(id, 140)

      assert_received {:created, payload}
      assert payload["plan"] == %{
               "minutes" => 1,
               "zone" => %{"lo" => 130, "hi" => 150},
               "a" => "TGU 5/side",
               "b" => "Plyo 10"
             }

      refute Map.has_key?(payload["plan"], "steps")
    end

    test "a circuit keeps its steps and titles itself one" do
      test_pid = self()
      steps = [%{"name" => "TGU 5/side", "seconds" => 30}, %{"name" => "rest", "seconds" => 30}]

      expect(BotArmyFitness.WorkoutStoreMock, :create, fn payload ->
        send(test_pid, {:created, payload})
        {:ok, %{"id" => "w-c", "title" => payload["title"]}}
      end)

      expect(BotArmyFitness.WorkoutStoreMock, :list, fn _ -> {:ok, []} end)

      {id, _} =
        open(%{"minutes" => 1, "steps" => steps, "started_at" => Session.now_ms() - 61_000})

      assert {:ok, _} = SessionServer.state(id, 140)

      assert_received {:created, payload}
      assert payload["plan"]["steps"] == steps
      assert payload["title"] =~ "Circuit 1"
    end
  end

  describe "how it compared" do
    test "the last time the same plan ran is named, with the differences" do
      test_pid = self()

      expect(BotArmyFitness.WorkoutStoreMock, :create, fn payload ->
        send(test_pid, {:created, payload})
        {:ok, %{"id" => "w-new", "title" => payload["title"]}}
      end)

      plan = %{"minutes" => 1, "zone" => %{"lo" => 130, "hi" => 150}}

      previous = %{
        "id" => "w-old",
        "date" => "2026-12-22",
        "duration_minutes" => 1,
        "zone_seconds" => 30,
        "score" => 50,
        "plan" => plan,
        "created_at" => "2026-12-22T06:00:00Z"
      }

      expect(BotArmyFitness.WorkoutStoreMock, :list, fn _ ->
        {:ok, [previous, %{"id" => "w-new", "date" => Date.utc_today(), "created_at" => "2026-12-23T06:00:00Z"}]}
      end)

      {id, _} = open(%{"minutes" => 1, "started_at" => Session.now_ms() - 61_000})
      assert {:ok, %{finished: finished}} = SessionServer.state(id, 140)

      assert finished["compare"]["date"] == "2026-12-22"
      assert finished["compare"]["zone_s"] == 30
      assert finished["compare"]["score"] == 50
      assert finished["compare"]["score_delta"] == finished["score"] - 50
      assert finished["compare"]["zone_s_delta"] == finished["zone_s"] - 30
    end

    test "a different window is a different session, not a comparison" do
      expect(BotArmyFitness.WorkoutStoreMock, :create, fn payload ->
        {:ok, %{"id" => "w-new2", "title" => payload["title"]}}
      end)

      other = %{
        "id" => "w-other",
        "date" => "2026-12-22",
        "duration_minutes" => 1,
        "zone_seconds" => 60,
        "score" => 100,
        "plan" => %{"minutes" => 1, "zone" => %{"lo" => 110, "hi" => 120}},
        "created_at" => "2026-12-22T06:00:00Z"
      }

      expect(BotArmyFitness.WorkoutStoreMock, :list, fn _ -> {:ok, [other]} end)

      {id, _} = open(%{"minutes" => 1, "started_at" => Session.now_ms() - 61_000})
      assert {:ok, %{finished: finished}} = SessionServer.state(id, 140)

      refute Map.has_key?(finished, "compare")
    end

    test "a row with no plan is not evidence that it ran the same one" do
      expect(BotArmyFitness.WorkoutStoreMock, :create, fn payload ->
        {:ok, %{"id" => "w-new3", "title" => payload["title"]}}
      end)

      # Logged by hand from Discord: same length, no window anywhere on the row.
      hand = %{
        "id" => "w-hand",
        "date" => "2026-12-22",
        "duration_minutes" => 1,
        "zone_seconds" => 0,
        "score" => 0,
        "plan" => nil,
        "created_at" => "2026-12-22T06:00:00Z"
      }

      expect(BotArmyFitness.WorkoutStoreMock, :list, fn _ -> {:ok, [hand]} end)

      {id, _} = open(%{"minutes" => 1, "started_at" => Session.now_ms() - 61_000})
      assert {:ok, %{finished: finished}} = SessionServer.state(id, 140)

      refute Map.has_key?(finished, "compare")
    end
  end
end
