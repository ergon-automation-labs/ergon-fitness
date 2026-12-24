defmodule BotArmyFitness.SessionTest do
  @moduledoc """
  The pure model: a window, a clock, and the score.

  No broker, no store, no process. If these fail, the arithmetic is wrong; if they pass
  and a lens shows something else, the lens is wrong.
  """
  use ExUnit.Case, async: true

  alias BotArmyFitness.Session

  @t0 1_000_000

  defp session(overrides \\ %{}) do
    params =
      Map.merge(
        %{
          "minutes" => 10,
          "zone" => %{"lo" => 130, "hi" => 150},
          "a" => "TGU 5/side",
          "b" => "Plyo 10"
        },
        overrides
      )

    {:ok, s} = Session.new(params)
    %{s | started_at: @t0}
  end

  describe "new/1" do
    test "refuses a window that is empty, because a page cannot draw it" do
      assert {:error, text} =
               Session.new(%{"minutes" => 10, "zone" => %{"lo" => 150, "hi" => 150}})

      assert text =~ "hi must exceed lo"
    end

    test "refuses a plan with no minutes" do
      assert {:error, text} = Session.new(%{"zone" => %{"lo" => 130, "hi" => 150}})
      assert text =~ "minutes"
    end

    test "accepts a zone as a pair, which is what a page already holds" do
      assert {:ok, s} = Session.new(%{"minutes" => 5, "zone" => [120.0, 140.0]})
      assert s.lo == 120.0
      assert s.hi == 140.0
    end

    test "mints an id the beat table's key column can hold" do
      # The defect this pins, measured 2026-12-22: `hr_beats.session_id` is a `uuid`, and
      # the id was four random bytes -- `03d7984a`. Every `insert_all` raised, the rescue
      # logged it at `:debug`, and a one-minute session wrote a score of 98 while keeping
      # zero beats. An id is only an id if the column that names it can take it.
      id = Session.new_id()

      assert {:ok, id} == Ecto.UUID.cast(id)
      assert String.contains?(id, "-")
    end
  end

  describe "closeness/2 -- the thing the score is made of" do
    test "one inside the window, and one at its edges" do
      s = session()
      assert Session.closeness(s, 140) == 1.0
      assert Session.closeness(s, 130) == 1.0
      assert Session.closeness(s, 150) == 1.0
    end

    test "falls linearly to zero at the edge of the strip, which is 20 bpm away" do
      s = session()
      assert Session.closeness(s, 160) == 0.5
      assert Session.closeness(s, 170) == 0.0
      assert Session.closeness(s, 120) == 0.5
      assert Session.closeness(s, 110) == 0.0
    end

    test "past the strip is still zero, not negative -- a body beyond the scale scores nothing" do
      s = session()
      assert Session.closeness(s, 230) == 0.0
      assert Session.closeness(s, 40) == 0.0
    end

    test "no reading is unmeasured, not far away" do
      assert Session.closeness(session(), nil) == nil
    end
  end

  describe "credit/3 -- two numbers, two questions" do
    test "an inside minute banks time at target and full quality" do
      s = %{session() | last_tick: @t0}
      s = Session.credit(s, 140, @t0 + 60_000)

      assert Session.zone_s(s) == 60
      assert s.quality_ms == 60_000
    end

    test "ten bpm over banks quality but not time at target" do
      s = %{session() | last_tick: @t0}
      s = Session.credit(s, 160, @t0 + 60_000)

      assert Session.zone_s(s) == 0
      assert s.quality_ms == 30_000
    end

    test "no reading banks nothing at all" do
      s = %{session() | last_tick: @t0}
      s = Session.credit(s, nil, @t0 + 60_000)

      assert Session.zone_s(s) == 0
      assert s.quality_ms == 0
    end

    test "a gap longer than a minute is not credited: a laptop that slept did not train" do
      s = %{session() | last_tick: @t0}
      s = Session.credit(s, 140, @t0 + 90_000)

      assert s.zone_ms == 0
      assert s.quality_ms == 0
    end

    test "the first reading banks nothing, because there is no interval before it" do
      s = Session.credit(session(), 140, @t0)
      assert s.zone_ms == 0
    end
  end

  describe "the score" do
    test "a plan held at target scores 100" do
      s = session(%{"minutes" => 1}) |> Map.put(:last_tick, @t0)
      s = Session.credit(s, 140, @t0 + 60_000)

      assert Session.score(s) == 100
    end

    test "half the plan inside and the rest forty beats above scores half" do
      s = session(%{"minutes" => 2}) |> Map.put(:last_tick, @t0)
      s = Session.credit(s, 140, @t0 + 30_000)
      s = Session.credit(s, 190, @t0 + 90_000)

      assert Session.zone_s(s) == 30
      assert Session.score(s) == 25
    end

    test "hovering just over the top is a near miss and scores like one" do
      s = session(%{"minutes" => 1}) |> Map.put(:last_tick, @t0)
      s = Session.credit(s, 155, @t0 + 60_000)

      assert Session.score(s) == 75
    end
  end

  describe "the clock" do
    test "a session ends on the clock, not on a key press" do
      s = session(%{"minutes" => 1})
      refute Session.done?(s, @t0 + 59_999)
      assert Session.done?(s, @t0 + 60_000)
    end

    test "the round cannot run past the plan" do
      s = session(%{"minutes" => 3})
      assert Session.round(s, @t0 + 10 * 60_000) == 3
    end

    test "the round restarts its countdown every minute" do
      s = session()
      assert Session.left_s(s, @t0) == 60
      assert Session.left_s(s, @t0 + 30_000) == 30
      assert Session.left_s(s, @t0 + 60_000) == 60
    end
  end

  describe "one beat -- the verdict and the cue" do
    test "a missing reading says so, and does not pretend to be a low heart" do
      assert Session.top_line(session(), @t0, nil) == "NO BEAT"
    end

    test "inside the window the instruction is to hold it" do
      assert Session.top_line(session(), @t0, 140) == "HOLD THIS"
    end

    test "a single spike is a wrist, not a body: no warning without the dwell" do
      s = session() |> Map.put(:above_since, @t0 - 5_000)
      assert Session.verdict(s, @t0, 165) == "HOLD THIS"
    end

    test "twenty seconds above the top is a warning, and the cue rides on it" do
      s =
        session()
        |> Map.put(:above_since, @t0 - 25_000)
        |> Map.put(:last_band, :ok)
        |> Session.beat(170, @t0)

      assert Session.verdict(s, @t0, 170) == "EASE OFF"
      assert s.cue in ["ease off", "back it down", "let it come to you"]
      assert Session.top_line(s, @t0, 170) == "EASE OFF #{String.upcase(s.cue)}"
    end

    test "the cue holds for twelve seconds and then quiets, leaving the instruction" do
      s =
        session()
        |> Map.put(:above_since, @t0 - 25_000)
        |> Map.put(:last_band, :ok)
        |> Session.beat(170, @t0)

      assert Session.top_line(s, @t0 + 11_000, 170) =~ String.upcase(s.cue)
      assert Session.top_line(s, @t0 + 12_001, 170) == "EASE OFF"
    end
  end

  describe "the run -- read from the log, never counted" do
    test "consecutive days ending today" do
      today = ~D[2026-12-22]
      dates = [~D[2026-12-20], ~D[2026-12-21], ~D[2026-12-22]]
      assert Session.current_run(dates, today) == 3
    end

    test "yesterday's session still counts: the clock rolling over is not a missed day" do
      assert Session.current_run([~D[2026-12-21]], ~D[2026-12-22]) == 1
    end

    test "two sessions in one day are one day" do
      today = ~D[2026-12-22]
      assert Session.current_run([~D[2026-12-22], ~D[2026-12-22]], today) == 1
    end

    test "a missed day ends the run, and the best survives it" do
      today = ~D[2026-12-22]
      dates = [~D[2026-12-01], ~D[2026-12-02], ~D[2026-12-03], ~D[2026-12-19]]

      assert Session.current_run(dates, today) == 0
      assert Session.longest_run(dates) == 3
    end

    test "an empty log is a run of zero, not an error" do
      assert Session.current_run([], ~D[2026-12-22]) == 0
      assert Session.longest_run([nil, "not a date"]) == 0
    end

    test "dates arrive as the store's shapes and are read whichever they are" do
      today = ~D[2026-12-22]
      assert Session.current_run(["2026-12-21", ~D[2026-12-22]], today) == 2
    end
  end

  describe "the summary" do
    test "carries the score and the zone time in the title the workout keeps" do
      # Ten one-minute ticks, because an interval longer than a minute is refused:
      # six minutes in the window, then four at 175 -- twenty-five over the top, past
      # the strip, so those minutes are measured and score nothing.
      s = session(%{"minutes" => 10}) |> Map.put(:last_tick, @t0)

      s =
        Enum.reduce(1..6, s, fn n, acc -> Session.credit(acc, 140, @t0 + n * 60_000) end)

      s = Enum.reduce(7..10, s, fn n, acc -> Session.credit(acc, 175, @t0 + n * 60_000) end)

      summary = Session.summary(s, @t0 + 600_000)

      assert summary["minutes"] == 10
      assert summary["zone_s"] == 360
      assert summary["score"] == 60
      assert summary["title"] =~ "6 min at target"
      assert summary["title"] =~ "score 60"
    end
  end

  describe "a routine with steps" do
    @steps [
      %{"name" => "TGU 5/side", "seconds" => 60},
      %{"name" => "rest", "seconds" => 30}
    ]

    defp circuit(overrides \\ %{}) do
      session(
        Map.merge(
          %{"minutes" => 5, "zone" => %{"lo" => 130, "hi" => 150}, "steps" => @steps},
          overrides
        )
      )
    end

    test "the block you are in comes from the clock, not from a page's idea of it" do
      s = circuit()

      assert Session.step(s, @t0)["step"] == 1
      assert Session.step(s, @t0)["left_s"] == 60
      assert Session.step(s, @t0 + 45_000)["left_s"] == 15
      assert Session.step(s, @t0 + 60_000)["step"] == 2
      assert Session.step(s, @t0 + 60_000)["left_s"] == 30
      # The cycle wraps: 60 + 30 is one pass of the routine.
      assert Session.step(s, @t0 + 90_000)["step"] == 1
      assert Session.step(s, @t0 + 90_000)["left_s"] == 60
    end

    test "a round is a pass of the cycle, so a 90-second routine has 90-second rounds" do
      s = circuit()

      assert Session.rounds(s) == 3
      assert Session.round(s, @t0) == 1
      assert Session.round(s, @t0 + 90_000) == 2
      assert Session.round(s, @t0 + 5 * 60_000) == 3
    end

    test "the tick names the step and the one after it" do
      s = circuit()
      snap = Session.snapshot(s, @t0 + 61_000, 140)

      assert snap["movement"] == "rest"
      assert snap["next"] == "TGU 5/side"
      assert snap["step"] == 2
      assert snap["of_steps"] == 2
      assert snap["of"] == 3
      # A page cannot tell a two-block circuit from an EMOM by counting blocks, so the
      # session says which it is rather than letting the surface guess.
      assert snap["kind"] == "circuit"
    end

    test "the snapshot carries the whole plan, not just where you are" do
      # A briefing that names only the blocks it can see in `movement` and `next` warns a
      # person about two of the things coming. The list is the bot's own, so the page that
      # is about to start reads the same plan the clock will run.
      snap = Session.snapshot(circuit(), @t0, 140)

      assert snap["plan"] == ["TGU 5/side", "rest"]

      emom = Session.snapshot(session(), @t0, 140)
      assert emom["plan"] == ["TGU 5/side", "Plyo 10"]
    end

    test "the EMOM keeps its own shape: two blocks, a minute each" do
      snap = Session.snapshot(session(), @t0 + 61_000, 140)

      assert snap["round"] == 2
      assert snap["step"] == 2
      assert snap["of_steps"] == 2
      assert snap["left_s"] == 59
      assert snap["movement"] == "Plyo 10"
      assert snap["kind"] == "emom"
    end

    test "a routine titles itself as one" do
      summary = Session.summary(circuit(), @t0 + 60_000)

      assert summary["title"] =~ "Circuit 5"
    end

    test "the plan round-trips through the log" do
      plan = Session.plan(circuit())
      assert plan["minutes"] == 5
      assert plan["zone"] == %{"lo" => 130, "hi" => 150}
      assert plan["steps"] == @steps

      {:ok, again} = Session.new(plan)
      assert Session.plan(again) == plan
      assert again.steps == @steps
    end

    test "an EMOM's plan has no steps key at all" do
      plan = Session.plan(session())

      refute Map.has_key?(plan, "steps")
      {:ok, again} = Session.new(plan)
      assert again.steps == nil
    end

    test "the movements are part of the plan, or a repeat has nothing to do in it" do
      plan = Session.plan(session())

      assert plan["a"] == "TGU 5/side"
      assert plan["b"] == "Plyo 10"

      {:ok, again} = Session.new(plan)
      assert again.a == "TGU 5/side"
      assert again.b == "Plyo 10"
    end

    test "a session opened with no movements keeps no movements" do
      {:ok, bare} =
        Session.new(%{"minutes" => 5, "zone" => %{"lo" => 130, "hi" => 150}})

      plan = Session.plan(bare)
      refute Map.has_key?(plan, "a")
      refute Map.has_key?(plan, "b")
    end

    test "a step that cannot be run is refused, not guessed" do
      # A routine half-understood ticks a person through the wrong movements.
      assert {:error, "step 1 needs a name"} =
               Session.new(%{
                 "minutes" => 5,
                 "zone" => %{"lo" => 130, "hi" => 150},
                 "steps" => [%{"seconds" => 30}]
               })

      assert {:error, "step 1 needs a length in seconds"} =
               Session.new(%{
                 "minutes" => 5,
                 "zone" => %{"lo" => 130, "hi" => 150},
                 "steps" => [%{"name" => "row"}]
               })

      assert {:error, "step 1 is longer than 5 minutes"} =
               Session.new(%{
                 "minutes" => 5,
                 "zone" => %{"lo" => 130, "hi" => 150},
                 "steps" => [%{"name" => "row", "seconds" => 301}]
               })

      assert {:error, "steps must be a list, not 5"} =
               Session.new(%{"minutes" => 5, "zone" => %{"lo" => 130, "hi" => 150}, "steps" => 5})

      assert {:error, "a routine is at most 12 steps"} =
               Session.new(%{
                 "minutes" => 5,
                 "zone" => %{"lo" => 130, "hi" => 150},
                 "steps" => List.duplicate(%{"name" => "row", "seconds" => 30}, 13)
               })
    end

    test "an empty list of steps is an EMOM, not a routine with nothing in it" do
      {:ok, s} =
        Session.new(%{"minutes" => 5, "zone" => %{"lo" => 130, "hi" => 150}, "steps" => []})

      assert s.steps == nil
      assert Session.step(s, @t0)["of_steps"] == 2
    end
  end

  describe "the movement, and what to do with the body" do
    # A plan whose blocks carry their movement's value, the way `TimedPlan` writes one.
    @valued [
      %{
        "name" => "March in place",
        "value" => "march",
        "seconds" => 60,
        "kind" => "warmup",
        "zone" => %{"lo" => 100, "hi" => 110}
      },
      %{"name" => "Two-hand swing", "value" => "kb_swing", "seconds" => 30, "kind" => "work"},
      %{"name" => "rest", "seconds" => 30, "kind" => "rest"},
      %{"name" => "Push-up", "value" => "push_up", "seconds" => 30, "kind" => "work"},
      %{"name" => "rest", "seconds" => 30, "kind" => "rest"},
      %{
        "name" => "Slow walk",
        "value" => "slow_walk",
        "seconds" => 60,
        "kind" => "cooldown",
        "zone" => %{"lo" => 90, "hi" => 110}
      }
    ]

    defp valued, do: session(%{"minutes" => 6, "steps" => @valued})

    test "the block's value travels with its name, so a page need not match a label" do
      snap = Session.snapshot(valued(), @t0, 100)

      assert snap["phase"] == "warmup"
      assert snap["movement"] == "March in place"
      assert snap["value"] == "march"
      assert snap["next"] == "Two-hand swing"
      assert snap["next_value"] == "kb_swing"
    end

    test "a rest carries no value of its own, and still names the movement it is for" do
      snap = Session.snapshot(valued(), @t0 + 100_000, 140)

      assert snap["phase"] == "rest"
      assert snap["value"] == nil
      assert snap["movement"] == "rest"
      assert snap["next"] == "Push-up"
      assert snap["next_value"] == "push_up"
    end

    test "the snapshot carries the whole clock, so a page joining late sees the session" do
      # A page that joined at minute four could otherwise draw only the two blocks in
      # `movement` and `next`, which is a briefing that leaves the rest a surprise.
      snap = Session.snapshot(valued(), @t0 + 70_000, 140)

      assert snap["steps"] == @valued
    end
  end

  # ----------------------------------------------------------------------------
  # a phased plan: what each phase asks, and a rest that is held rather than grown
  # ----------------------------------------------------------------------------

  @phased [
    %{
      "name" => "easy cardio",
      "seconds" => 60,
      "kind" => "warmup",
      "zone" => %{"lo" => 100, "hi" => 110}
    },
    %{"name" => "swing", "seconds" => 30, "kind" => "work"},
    %{"name" => "rest", "seconds" => 30, "kind" => "rest"},
    %{"name" => "squat", "seconds" => 30, "kind" => "work"},
    %{"name" => "rest", "seconds" => 30, "kind" => "rest"},
    %{
      "name" => "easy walk",
      "seconds" => 60,
      "kind" => "cooldown",
      "zone" => %{"lo" => 95, "hi" => 110}
    }
  ]

  # Six minutes: a one-minute warm-up, a two-minute cycle that plays twice, and a
  # one-minute cool-down that starts at 300 s on the wall clock whatever the plan thinks.
  defp phased(overrides \\ %{}) do
    session(Map.merge(%{"minutes" => 6, "steps" => @phased}, overrides))
  end

  # Every second for `seconds`, one reading each second -- what a strap actually sends.
  defp run(s, seconds, bpm) do
    Enum.reduce(0..seconds, s, fn at, s -> Session.beat(s, bpm, @t0 + at * 1_000) end)
  end

  describe "a rest that is held, not grown" do
    test "a heart over the top holds the plan at the rest's end, and never walks back into the set" do
      # The defect this replaces: `hold/3` added fifteen seconds to `holds_ms` on the first
      # reading of the rest, which put the plan fifteen seconds back inside the set the rest
      # was interrupting. A heart that stayed high then repeated the set until the session
      # ran out -- no rest, no cool-down, 405 s of holds.
      s = run(phased(), 359, 155)

      # One rest, held for its two minutes. The rests after it are cut by the cool-down.
      assert s.holds_ms == 120_000

      # At the wall second the rest would have ended, the rest is still what is shown, and
      # the seconds standing still are the real ones.
      held = run(phased(), 130, 155)
      snap = Session.snapshot(held, @t0 + 130_000, 155)
      assert snap["phase"] == "rest"
      assert snap["left_s"] == 0
      assert snap["held_s"] == 10

      # Once the hold is over the plan goes on to the movement that follows the rest, not
      # back to the one before it.
      after_hold = run(phased(), 241, 155)
      assert Session.step(after_hold, @t0 + 241_000)["name"] == "squat"
      assert Session.step(after_hold, @t0 + 241_000)["kind"] == "work"
    end

    test "the plan never moves backwards, whatever the heart does" do
      # The property, one reading a second: a plan position that went back would be a
      # session ticking a person through a set they already did.
      {positions, _} =
        Enum.map_reduce(0..359, phased(), fn at, s ->
          now = @t0 + at * 1_000
          # Over the top in every rest, inside it in every work block: the worst case.
          bpm = if Session.step(s, now)["kind"] == "rest", do: 158, else: 140
          s = Session.beat(s, bpm, now)
          {Session.plan_ms(s, now), s}
        end)

      assert positions == Enum.sort(positions)
      assert Enum.max(positions) <= 6 * 60_000
    end

    test "a stretch is measured in real seconds, not counted per reading" do
      # A strap sends a reading a second and a page polls more often than that. A step per
      # reading would size the stretch by however often somebody looked.
      s = run(phased(), 120, 155)
      # Forty readings 200 ms apart after the rest's end: eight seconds, not forty.
      s = Enum.reduce(1..40, s, fn i, s -> Session.beat(s, 155, @t0 + 120_000 + i * 200) end)

      assert s.hold_ms == 8_000
      assert s.holds_ms == 8_000
    end

    test "the cool-down keeps its length, because real time decides when it begins" do
      # Held time is taken out of the cycles, never out of the cool-down: at
      # `minutes - cool-down` on the wall clock the cool-down starts, whatever the plan has
      # left. Plan time would have started it late and the session's own end would have cut
      # it in the middle.
      s = run(phased(), 359, 155)

      for at <- [300, 320, 340, 359] do
        snap = Session.snapshot(s, @t0 + at * 1_000, 100)
        assert snap["phase"] == "cooldown", "at #{at}s the session was in #{snap["phase"]}"
      end

      assert Session.done?(s, @t0 + 360_000)
      refute Session.done?(s, @t0 + 299_000)
    end

    test "a hold never keeps the cool-down waiting" do
      # The rest that would end exactly where the cool-down begins is not held: the hold is
      # over the moment real time reaches the cool-down.
      s = run(phased(), 300, 155)

      assert Session.step(s, @t0 + 300_000)["kind"] == "cooldown"
      assert s.hold_pin == nil
    end
  end

  describe "what each phase asks" do
    test "a warm-up inside its own window is told to hold, not to push" do
      # 105 sits inside the warm-up's own 100-110 block. Judged against the work window it
      # was 25 beats low, so the page said PUSH at half a minute into a warm-up that was
      # doing exactly what it was told.
      s = run(phased(), 31, 105)
      assert Session.verdict(s, @t0 + 31_000, 105) == "HOLD THIS"
      assert Session.snapshot(s, @t0 + 31_000, 105)["phase_zone"] == %{"lo" => 100, "hi" => 110}
    end

    test "a cool-down is judged by its own window too" do
      s = run(phased(), 310, 100)
      assert Session.verdict(s, @t0 + 310_000, 100) == "HOLD THIS"
    end

    test "a rest is never told to push: it settles, or while over the top it comes down" do
      resting = run(phased(), 100, 120)
      assert Session.step(resting, @t0 + 100_000)["kind"] == "rest"
      # Below the work window, for a minute: a rest working, not a person slacking.
      assert Session.verdict(resting, @t0 + 100_000, 120) == "REST"

      hot = run(phased(), 100, 158)
      assert Session.verdict(hot, @t0 + 100_000, 158) == "LET IT DROP"
    end

    test "work below the window still owes a push in ten seconds" do
      s = run(phased(), 71, 120)
      assert Session.step(s, @t0 + 71_000)["kind"] == "work"
      assert Session.verdict(s, @t0 + 71_000, 120) == "PUSH"
    end
  end

  describe "what comes next" do
    test "the last warm-up block names the first movement, not the first warm-up" do
      s = phased()
      snap = Session.snapshot(s, @t0 + 30_000, 105)
      assert snap["phase"] == "warmup"
      assert snap["next"] == "swing"

      last = Session.snapshot(s, @t0 + 59_000, 105)
      assert last["next"] == "swing"
    end

    test "the last rest before the cool-down names the cool-down" do
      # Plan time says the next block is a movement; real time says the cool-down begins the
      # moment the rest ends. The page must not promise a set that is not coming.
      s = phased()
      snap = Session.snapshot(s, @t0 + 275_000, 140)

      assert snap["phase"] == "rest"
      assert snap["next"] == "easy walk"
      assert snap["next_kind"] == "cooldown"
    end

    test "a block the cool-down will cut never plays, so it is not what comes next" do
      # The residual eir measured in 0.21.8 (30 of 300 random sessions): at 275 the page was
      # in a rest with 25 seconds left, said "next: swing", and the cool-down started at 300
      # on the wall clock. The block after that rest begins exactly where the cool-down does,
      # so it is not a block that plays at all.
      snap = Session.snapshot(phased(), @t0 + 275_000, 140)

      assert snap["phase"] == "rest"
      assert snap["left_s"] == 25
      assert snap["next"] == "easy walk"
      assert snap["next_kind"] == "cooldown"
    end

    test "a held rest early on still names the movement the hold is making room for" do
      # The other half of the same fact: while the plan has time left, a held rest is waiting
      # for the heart and the movement really is next. The cool-down is only next when the
      # clock has already reached it.
      s = run(phased(), 130, 155)

      assert s.hold_ms > 0
      snap = Session.snapshot(s, @t0 + 130_000, 155)

      assert snap["phase"] == "rest"
      assert snap["left_s"] == 0
      assert snap["held_s"] > 0
      assert snap["next"] == "squat"
      assert snap["next_kind"] == "work"
    end

    test "the last block of the plan names nothing, because nothing comes" do
      s = phased()
      snap = Session.snapshot(s, @t0 + 350_000, 100)

      assert snap["phase"] == "cooldown"
      assert snap["next"] == nil
      assert snap["next_kind"] == nil
    end
  end
end
