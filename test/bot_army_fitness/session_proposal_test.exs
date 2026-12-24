defmodule BotArmyFitness.SessionProposalTest do
  @moduledoc """
  What the bot starts when the caller did not say.

  The rule under test is not "a default exists" -- it is that the answer never claims a
  number is yours when it came from somewhere else. A window taken from last Tuesday's
  beats is what you *did*, and a surface that shows it as a target is lying with a number.
  """
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog
  import Mox

  alias BotArmyFitness.HrStoreMock
  alias BotArmyFitness.Session
  alias BotArmyFitness.SessionProposal
  alias BotArmyFitness.WorkoutStoreMock

  @tenant "11111111-1111-1111-1111-111111111111"

  setup :verify_on_exit!

  defp opts do
    [workout_store: WorkoutStoreMock, hr_store: HrStoreMock, tenant_id: @tenant]
  end

  defp opts(extra), do: Keyword.merge(opts(), extra)

  # A coach session the plan can be written from: two slots, each with two movements any
  # room has, so the room filter is not what a test about the clock is measuring.
  defp session do
    %{
      "label" => "Push A",
      "slots" => [
        %{"options" => ["push_up", "dip"]},
        %{"options" => ["kb_swing", "goblet_squat"]}
      ],
      "available" => nil
    }
  end

  defp no_history do
    stub(WorkoutStoreMock, :list, fn _ -> {:ok, []} end)
    stub(HrStoreMock, :latest_session, fn -> {:ok, nil} end)
  end

  defp row(attrs) do
    Map.merge(
      %{
        "id" => Ecto.UUID.generate(),
        "date" => "2026-12-22",
        "title" => "EMOM 5 (4 min at target, score 90)",
        "duration_minutes" => 5,
        "zone_seconds" => 240,
        "score" => 90,
        "plan" => %{"minutes" => 5, "zone" => %{"lo" => 130, "hi" => 150}},
        "created_at" => "2026-12-22T06:00:00Z"
      },
      attrs
    )
  end

  describe "what the caller said" do
    test "both numbers given are kept as they are, and called yours" do
      no_history()

      {:ok, params, from} =
        SessionProposal.fill(%{"minutes" => 8, "zone" => %{"lo" => 120, "hi" => 145}},
          workout_store: WorkoutStoreMock,
          hr_store: HrStoreMock,
          tenant_id: @tenant
        )

      assert params["minutes"] == 8
      assert params["zone"] == %{"lo" => 120, "hi" => 145}
      assert from["minutes_source"] == "given"
      assert from["zone_source"] == "given"
    end

    test "a window handed in is passed through even when it is inverted" do
      # The model owns the refusal; a proposal that quietly replaced an inverted window
      # would start a session nobody asked for.
      {:ok, params, from} =
        SessionProposal.fill(%{"minutes" => 5, "zone" => %{"lo" => 160, "hi" => 140}}, opts())

      assert from["zone_source"] == "given"
      assert {:error, text} = Session.new(params)
      assert text =~ "hi must exceed lo"
    end
  end

  describe "the last plan" do
    test "is repeated exactly, and reported as a repeat" do
      stub(WorkoutStoreMock, :list, fn @tenant -> {:ok, [row(%{})]} end)
      stub(HrStoreMock, :latest_session, fn -> {:ok, nil} end)

      {:ok, params, from} = SessionProposal.fill(%{}, opts())

      assert params["minutes"] == 5
      assert params["zone"] == %{"lo" => 130, "hi" => 150}
      assert from["minutes_source"] == "last_plan"
      assert from["zone_source"] == "last_plan"
      assert from["last"]["date"] == "2026-12-22"
      assert from["last"]["score"] == 90
      assert {:ok, session} = Session.new(params)
      assert session.lo == 130 and session.hi == 150
    end

    test "brings its movements, so a repeat is the same session and not just the same clock" do
      stub(WorkoutStoreMock, :list, fn _ ->
        {:ok,
         [row(%{"plan" => Map.merge(row(%{})["plan"], %{"a" => "TGU 5/side", "b" => "Plyo 10"})})]}
      end)

      stub(HrStoreMock, :latest_session, fn -> {:ok, nil} end)

      {:ok, params, from} = SessionProposal.fill(%{}, opts())

      assert params["a"] == "TGU 5/side"
      assert params["b"] == "Plyo 10"
      assert from["movements_source"] == "last_plan"
    end

    test "a movement you named is not replaced by last time's" do
      stub(WorkoutStoreMock, :list, fn _ ->
        {:ok,
         [row(%{"plan" => Map.merge(row(%{})["plan"], %{"a" => "TGU 5/side", "b" => "Plyo 10"})})]}
      end)

      {:ok, params, from} = SessionProposal.fill(%{"a" => "row 500"}, opts())

      assert params["a"] == "row 500"
      assert from["movements_source"] == "given"
    end

    test "is the newest plan, not the newest row" do
      older =
        row(%{
          "created_at" => "2026-12-20T06:00:00Z",
          "plan" => %{"minutes" => 20, "zone" => %{"lo" => 110, "hi" => 130}}
        })

      newer = row(%{"created_at" => "2026-12-22T06:00:00Z"})

      by_hand =
        row(%{
          "created_at" => "2026-12-23T06:00:00Z",
          "plan" => nil,
          "title" => "Walk (logged by hand)"
        })

      stub(WorkoutStoreMock, :list, fn _ -> {:ok, [older, by_hand, newer]} end)
      stub(HrStoreMock, :latest_session, fn -> {:ok, nil} end)

      {:ok, params, _} = SessionProposal.fill(%{}, opts())

      assert params["minutes"] == 5
      assert params["zone"] == %{"lo" => 130, "hi" => 150}
    end

    test "a plan with no window falls through to the beats, one source at a time" do
      stub(WorkoutStoreMock, :list, fn _ -> {:ok, [row(%{"plan" => %{"minutes" => 5}})]} end)
      stub(HrStoreMock, :latest_session, fn -> {:ok, "s-1"} end)
      stub(HrStoreMock, :series, fn "s-1" -> {:ok, %{"bpm" => %{"min" => 100, "max" => 130}}} end)

      {:ok, params, from} = SessionProposal.fill(%{}, opts())

      assert from["minutes_source"] == "last_plan"
      assert from["zone_source"] == "observed"
      assert params["zone"] == %{"lo" => 95, "hi" => 135}
    end
  end

  describe "the band your last session sat in" do
    test "is widened, because the exact edges you held are a target nobody can miss" do
      no_history()
      stub(HrStoreMock, :latest_session, fn -> {:ok, "s-1"} end)
      stub(HrStoreMock, :series, fn "s-1" -> {:ok, %{"bpm" => %{"min" => 68, "max" => 77}}} end)

      {:ok, params, from} = SessionProposal.fill(%{}, opts())

      assert from["zone_source"] == "observed"
      assert from["observed"] == %{"min" => 68, "max" => 77}
      assert params["zone"] == %{"lo" => 63, "hi" => 82}
      assert params["minutes"] == 10
      assert from["minutes_source"] == "default"
    end

    test "is widened to a window a person can aim at when a minute barely moved" do
      no_history()
      stub(HrStoreMock, :latest_session, fn -> {:ok, "s-1"} end)
      stub(HrStoreMock, :series, fn "s-1" -> {:ok, %{"bpm" => %{"min" => 70, "max" => 72}}} end)

      {:ok, params, from} = SessionProposal.fill(%{}, opts())

      assert from["zone_source"] == "observed"
      assert params["zone"]["hi"] - params["zone"]["lo"] >= 15
      assert params["zone"]["lo"] <= 70 and params["zone"]["hi"] >= 72
    end

    test "is never read when the caller said what they wanted" do
      # A store that would raise if it were touched. Every field is given here, movements
      # included, because a card that names the work and the window has nothing to ask for.
      defmodule ExplodingStore do
        def list(_), do: raise("the workout store was read for a plan that was given")
        def latest_session, do: raise("the beat store was read for a window that was given")
      end

      log =
        capture_log(fn ->
          {:ok, params, from} =
            SessionProposal.fill(
              %{
                "minutes" => 5,
                "zone" => %{"lo" => 120, "hi" => 140},
                "a" => "TGU 5/side",
                "b" => "Plyo 10"
              },
              workout_store: ExplodingStore,
              hr_store: ExplodingStore,
              tenant_id: @tenant
            )

          assert from["zone_source"] == "given"
          assert from["movements_source"] == "given"
          # Not `null`: absence is "nobody looked", and nobody needed to.
          refute Map.has_key?(from, "last")
          refute Map.has_key?(from, "observed")
          assert params["zone"] == %{"lo" => 120, "hi" => 140}
        end)

      refute log =~ "Session proposal:"
    end

    test "is read for the movements alone when only the numbers were given" do
      stub(WorkoutStoreMock, :list, fn _ ->
        {:ok, [row(%{"plan" => Map.put(row(%{})["plan"], "a", "TGU 5/side")})]}
      end)

      {:ok, params, from} =
        SessionProposal.fill(%{"minutes" => 5, "zone" => %{"lo" => 120, "hi" => 140}}, opts())

      assert params["a"] == "TGU 5/side"
      assert from["movements_source"] == "last_plan"
      assert from["minutes_source"] == "given"
      # The window was given, so the beats were never asked -- but the log was.
      refute Map.has_key?(from, "observed")
      assert from["last"]["date"] == "2026-12-22"
    end
  end

  describe "when no store can be read" do
    test "the default is used and the reason is said out loud" do
      stub(WorkoutStoreMock, :list, fn _ -> {:error, :timeout} end)
      stub(HrStoreMock, :latest_session, fn -> {:error, :not_running} end)

      log =
        capture_log(fn ->
          {:ok, params, from} = SessionProposal.fill(%{}, opts())

          assert params["minutes"] == 10
          assert params["zone"] == %{"lo" => 110, "hi" => 140}
          assert from["minutes_source"] == "default"
          assert from["zone_source"] == "default"
          assert from["last"] == nil
          assert from["observed"] == nil
        end)

      # A fall-through nobody can explain is indistinguishable from a default nobody chose.
      assert log =~ "cannot read workouts"
      assert log =~ "cannot read beats"
    end

    test "a store that raises is a fall-through, not a failed start" do
      stub(WorkoutStoreMock, :list, fn _ -> raise "the database went away" end)
      stub(HrStoreMock, :latest_session, fn -> {:error, :not_running} end)

      capture_log(fn ->
        assert {:ok, params, _from} = SessionProposal.fill(%{}, opts())
        assert params["zone"] == %{"lo" => 110, "hi" => 140}
      end)
    end

    test "a node with no tenant reads no plan at all" do
      stub(HrStoreMock, :latest_session, fn -> {:ok, nil} end)

      {:ok, _params, from} =
        SessionProposal.fill(%{}, workout_store: WorkoutStoreMock, hr_store: HrStoreMock)

      assert from["minutes_source"] == "default"
    end
  end

  describe "the routine" do
    test "a session with no blocks and no pair is written as a plan of phases" do
      no_history()

      {:ok, params, from} =
        SessionProposal.fill(
          %{"minutes" => 20, "zone" => %{"lo" => 120, "hi" => 140}},
          opts(coach_session: session())
        )

      assert [%{"kind" => "warmup"} | _] = params["steps"]
      assert List.last(params["steps"])["kind"] == "cooldown"
      assert from["steps_source"] == "default"
      # A routine answers its own movements, so the pair is not also set: two plans in one
      # answer is two workouts under one name.
      refute Map.has_key?(params, "a")
      assert from["movements_source"] == nil
    end

    test "a last plan of two movements does not stop today's plan from being written" do
      # Measured live on 0.21.2: her newest workout was an EMOM, its two movements were
      # inherited, and the door then read the inherited pair as one the caller had asked
      # for -- so the plan was never built and every session was an EMOM for ever.
      no_history()

      {:ok, params, from} =
        SessionProposal.fill(
          %{"minutes" => 20, "zone" => %{"lo" => 120, "hi" => 140}},
          Keyword.put(
            opts(coach_session: session()),
            :last_plan,
            %{"minutes" => 20, "zone" => %{"lo" => 120, "hi" => 140}, "a" => "TGU", "b" => "Plyo"}
          )
        )

      assert is_list(params["steps"])
      assert from["steps_source"] == "default"
      refute Map.has_key?(params, "a")
    end

    test "two movements the caller named are an EMOM and win over a plan" do
      no_history()

      {:ok, params, from} =
        SessionProposal.fill(
          %{"minutes" => 20, "a" => "TGU", "b" => "Plyo"},
          opts(coach_session: session())
        )

      refute Map.has_key?(params, "steps")
      assert from["movements_source"] == "given"
      assert from["steps_source"] == nil
    end
  end
end
