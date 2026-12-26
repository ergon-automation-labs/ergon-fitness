defmodule BotArmyFitness.Session do
  @moduledoc """
  One live session: a window, a clock, and the score.

  A session is the fitness bot's own object, not the lens's. The glasses show numbers
  and the pad shows the plan, but *what a session is worth* -- how long the heart held
  the window, how close it stayed when it did not -- is a fitness fact, and it belongs
  next to the log it is written into. The lens is a client: it asks for the state, it
  paints it, and it posts a beat.

  ## What is measured

  Two numbers, on purpose:

    * `zone_ms` -- time strictly inside `[lo, hi]`. This is the plan's own question and
      the one a person asks out loud: *how many minutes did I hold it?*
    * `quality_ms` -- that same time weighted by `closeness/2`, so a session spent
      hovering three beats over the top and one spent forty beats over it do not score
      the same. `score/1` is this as a percentage of the plan, 0-100.

  ## What is refused

  A reading that is not a number banks nothing; a gap longer than a minute banks
  nothing either. A laptop that slept did not train, and a strap that fell off did not
  record a body at rest.

  ## Phases

  A step may carry a `kind` -- `"warmup"`, `"work"`, `"rest"`, `"cooldown"` -- and its
  own `zone`. That is enough to say what a real session looks like without nesting a
  second tree on the wire:

    * leading `warmup` steps and trailing `cooldown` steps play **once**;
    * the middle (`work` + `rest`) cycles until the clock reaches the cool-down window;
    * a step with no `kind` is `work`, so every circuit written before this existed ticks
      exactly as it did.

  The cool-down **starts** at `minutes` minus its own length **on the wall clock**, so a
  session still ends on time. When a rest stretches (see below), the extra time comes out
  of the cycles that follow it, never out of the cool-down, because the cool-down is
  chosen by real time and the cycles are chosen by plan time.

  ## A rest that stretches, and no strap means no stretch

  A rest does not grow while you are resting in it. It is **held at its end**: when the
  rest is over and the reported heart is still over `hi`, the plan stops at the rest's last
  second and the real seconds keep going, up to `#{div(120_000, 1_000)} s` held for that rest.
  `holds_ms` is the real time the plan did not spend, and it is kept so that `plan_ms` is
  **pinned**, never moved backwards: the first version added fifteen seconds per reading,
  which put the plan fifteen seconds back inside the set the rest was supposed to interrupt,
  and a heart that stayed high through every rest then repeated the set until the session
  ran out with no cool-down at all. A pin cannot do that. The stretch is also measured in
  real time rather than per reading, because readings arrive once a second and a per-reading
  step is a step per second.

  With no reading (`nil`) there is no stretch at all: a strap that fell off is not a body
  at rest.

  ## When it ends

  By the clock. `finish/1` exists for leaving early, and it is not the door the plan
  uses: a timer that waits for your hands is a timer that fails when your hands are
  full.
  """

  alias BotArmyFitness.Gear

  @above_ms 20_000
  @below_ms 30_000
  # Under the window *during work*, a push is owed sooner than the generic dwell: the
  # difference between a minute at 125 and a minute at 118 is the difference between the
  # session and a stretch, and thirty seconds of it is a fifth of a 45-second block.
  @below_work_ms 10_000
  # A rest is held for two minutes at most, because a rest that can grow without a ceiling
  # is a session that never ends and a plan that cannot be kept.
  @max_hold_ms 120_000
  @kinds ~w(warmup work rest cooldown)
  @cue_hold_ms 12_000
  @cue_gap_ms 25_000
  # A gap longer than a minute is not credited at all -- the honesty of a score depends on
  # it not counting the hours nobody was watching. `HrStore.Series` reads the same limit
  # from here rather than spelling it twice: two numbers that mean "the strap is out of
  # touch" would drift, and the row would disagree with the score in its own title.
  @max_gap_ms 60_000

  @doc false
  def max_gap_seconds, do: div(@max_gap_ms, 1_000)

  # A routine is a cycle of blocks, not a list of everything you will do. Twelve steps is
  # already more than a person can hold in their head, which is the only reason this
  # surface exists; a block longer than five minutes is a workout, not a step.
  # Twelve is what a *cycle* may hold -- a person cannot keep more than that in her head,
  # which is the only reason this surface exists. A phased plan adds a warm-up and a
  # cool-down around that cycle, so the whole list gets more room while the part she has to
  # remember is unchanged.
  # The cycle's own cap, and the cap on the whole list once the once-only ends are added.
  @max_steps 12
  @max_steps_total 24
  @max_step_seconds 300

  # The score reaches zero where the strip on the lens stops drawing: the same 20 bpm
  # margin the gauge scales to, so the picture and the number cannot disagree.
  @reach 20

  @cues %{
    high: ["ease off", "back it down", "let it come to you"],
    low: ["push", "find it", "lift it"],
    back: ["there it is", "good pace", "that's the window"]
  }

  @enforce_keys [:id, :lo, :hi, :minutes, :started_at]
  defstruct [
    :id,
    :type,
    :cannabis,
    :paused,
    :lo,
    :hi,
    :minutes,
    :started_at,
    :steps,
    :a,
    :b,
    :title,
    :tenant_id,
    :user_id,
    :date,
    :place,
    zone_ms: 0,
    holds_ms: 0,
    hold_ms: 0,
    hold_ref: nil,
    hold_at: nil,
    hold_pin: nil,
    # The boundary instant last held. Every rest end may be held once, and the record is how
    # that is kept true: without it a released hold starts again on the next reading, because
    # the block after the rest still has a rest before it, and the two-minute cap becomes
    # two minutes per second.
    hold_seen: nil,
    quality_ms: 0,
    last_tick: nil,
    above_since: nil,
    below_since: nil,
    last_band: nil,
    cue: nil,
    cue_at: nil,
    cue_seq: 0
  ]

  @type t :: %__MODULE__{}

  # ----------------------------------------------------------------------------
  # building
  # ----------------------------------------------------------------------------

  @doc """
  A session from a request body.

  Requires `minutes` and a `zone` with `hi > lo`. The window is checked here rather than
  at the door so a page that asks for an inverted window hears one sentence about it
  instead of drawing nothing for ten minutes.
  """
  def new(params) when is_map(params) do
    with {:ok, minutes} <- pos_int(field(params, :minutes)),
         {:ok, {lo, hi}} <- zone(field(params, :zone)),
         {:ok, steps} <- steps(field(params, :steps)),
         {:ok, place} <- place(field(params, :place)),
         {:ok, started_at} <- start_ms(field(params, :started_at)) do
      {:ok,
       %__MODULE__{
         id: field(params, :id) || new_id(),
         type: field(params, :type) || "workout",
         lo: lo,
         hi: hi,
         minutes: minutes,
         started_at: started_at,
         steps: steps,
         a: field(params, :a),
         b: field(params, :b),
         place: place,
         title: field(params, :title),
         tenant_id: field(params, :tenant_id),
         user_id: field(params, :user_id),
         date: field(params, :date)
       }}
    end
  end

  def new(_), do: {:error, "a session needs minutes and a zone"}

  # A routine is a cycle of timed blocks. `reps` and `load` ride along as labels, because
  # the clock is the only thing this bot can hold a person to; a step whose length is
  # decided by counting reps would need a verb to advance it, which is a different
  # session (one the wearer drives), not this one.
  # A session may be run anywhere, so a missing place is not an error -- but a place the bot
  # cannot name is: the room decides which movements a plan may ask for, and a session in a
  # room that does not exist would be a session for another house.
  defp place(nil), do: {:ok, nil}

  defp place(place) when is_binary(place),
    do: if(Gear.place?(place), do: {:ok, place}, else: bad_place())

  defp place(_), do: bad_place()

  defp bad_place, do: {:error, "a place is one of: #{Enum.join(Gear.places(), ", ")}"}

  defp steps(nil), do: {:ok, nil}
  defp steps([]), do: {:ok, nil}
  defp steps([_ | _] = list), do: steps(Enum.with_index(list), [])

  # Anything else is refused rather than guessed: a routine the bot half-understood would
  # tick a person through the wrong movements.
  defp steps(other), do: {:error, "steps must be a list, not #{inspect(other)}"}

  defp steps([], acc) do
    acc = Enum.reverse(acc)

    if length(acc) > @max_steps_total do
      {:error, "a routine is at most #{@max_steps_total} steps, including its ends"}
    else
      check_cycle(acc)
    end
  end

  defp steps([{step, i} | rest], acc) when is_map(step) do
    name = Map.get(step, "name") || Map.get(step, :name)
    seconds = Map.get(step, "seconds") || Map.get(step, :seconds) || Map.get(step, "s")

    if not is_binary(name) or String.trim(name) == "" do
      {:error, "step #{i + 1} needs a name"}
    else
      with {:ok, seconds} <- step_seconds(seconds, i),
           {:ok, kind} <- step_kind(step, i),
           {:ok, zone} <- step_zone(step, i) do
        entry =
          %{"name" => String.trim(name), "seconds" => seconds}
          # The movement's own value rides along untouched: the name is what a person
          # reads, and the value is what a page looks the movement up by and what a log
          # records. A plan written by `TimedPlan` has one on every movement block; a
          # caller's own routine has none, and an absent key stays absent.
          |> put_unless_nil("value", Map.get(step, "value") || Map.get(step, :value))
          |> put_unless_nil("kind", kind)
          |> put_unless_nil("zone", zone)

        steps(rest, [entry | acc])
      end
    end
  end

  defp steps([{step, i} | _rest], _acc),
    do: {:error, "step #{i + 1} must be a map, not #{inspect(step)}"}

  # Two caps, because they bound different things: twelve blocks are as many as a person
  # holds in her head, and that is the *cycle* -- the warm-up and cool-down that play once
  # are extra room on the list, not extra things to remember.
  defp check_cycle(acc) do
    cond do
      length(regions(acc).cycle) > @max_steps ->
        {:error, "a routine is at most #{@max_steps} steps"}

      work?(acc) or not phased?(acc) ->
        {:ok, acc}

      true ->
        # A plan made only of a warm-up and a cool-down would tick a person through two
        # edges and no workout. Refused, because the alternative is a session that scores
        # zero by construction and nobody can tell until it is over.
        {:error, "a plan with a warm-up or a cool-down needs a work step too"}
    end
  end

  defp step_seconds(seconds, i) do
    case pos_int(seconds) do
      {:ok, seconds} when seconds <= @max_step_seconds ->
        {:ok, seconds}

      {:ok, _} ->
        {:error, "step #{i + 1} is longer than #{div(@max_step_seconds, 60)} minutes"}

      {:error, _} ->
        {:error, "step #{i + 1} needs a length in seconds"}
    end
  end

  # A step without a kind is a work step. That single default is what keeps every circuit
  # written before phases existed ticking byte-identically: no `kind` anywhere means no
  # warm-up, no cool-down, and a cycle of every block.
  defp step_kind(step, i) do
    case Map.get(step, "kind") || Map.get(step, :kind) do
      nil ->
        {:ok, nil}

      kind when kind in @kinds ->
        {:ok, kind}

      other ->
        {:error,
         "step #{i + 1}'s kind must be one of #{Enum.join(@kinds, ", ")}, not #{inspect(other)}"}
    end
  end

  defp step_zone(step, i) do
    case Map.get(step, "zone") || Map.get(step, :zone) do
      nil ->
        {:ok, nil}

      z ->
        case zone(z) do
          {:ok, {lo, hi}} -> {:ok, %{"lo" => lo, "hi" => hi}}
          {:error, why} -> {:error, "step #{i + 1}: #{why}"}
        end
    end
  end

  defp put_unless_nil(map, _key, nil), do: map
  defp put_unless_nil(map, key, value), do: Map.put(map, key, value)

  @doc """
  Whether this plan has a warm-up, a cool-down, or both.

  The one question a caller must ask before comparing two `zone_s` numbers: a phased plan
  counts only its work steps, and a plan without phases counts all of itself.
  """
  def phased?(%__MODULE__{steps: steps}), do: phased?(steps)
  def phased?(steps) when is_list(steps), do: Enum.any?(steps, &(&1["kind"] != nil))
  def phased?(_), do: false

  defp work?(steps), do: Enum.any?(steps, &(kind_of(&1) == "work"))

  @doc false
  # A step with no kind is work: the default lives in one function so the timeline, the
  # score and the refusal cannot disagree about which blocks count.
  def kind_of(%{"kind" => kind}) when is_binary(kind), do: kind
  def kind_of(_), do: "work"

  @doc false
  # The plan in its three regions. A warm-up plays once, a cool-down plays once, and the
  # middle cycles -- and the middle is where the clock counts, so a warm-up cannot repeat
  # until the session is over (which is what `rem(elapsed, cycle_s)` used to do to it).
  def regions(steps) when is_list(steps) do
    {prelude, rest} = Enum.split_while(steps, &(kind_of(&1) == "warmup"))
    # Read from the end: the leading run of cool-downs *in the reversed list* is the
    # trailing run of the plan, and what is left of the reversed list is the middle.
    {coda, body} = rest |> Enum.reverse() |> Enum.split_while(&(kind_of(&1) == "cooldown"))
    %{prelude: prelude, cycle: Enum.reverse(body), coda: Enum.reverse(coda)}
  end

  defp zone(%{"lo" => lo, "hi" => hi}), do: zone([lo, hi])
  defp zone(%{lo: lo, hi: hi}), do: zone([lo, hi])

  defp zone([lo, hi]) do
    with {:ok, lo} <- num(lo), {:ok, hi} <- num(hi) do
      if hi > lo, do: {:ok, {lo, hi}}, else: {:error, "the window is empty: hi must exceed lo"}
    end
  end

  defp zone(_), do: {:error, "a session needs a zone: {\"lo\": 130, \"hi\": 150}"}

  defp field(params, key), do: Map.get(params, to_string(key)) || Map.get(params, key)

  defp num(n) when is_number(n), do: {:ok, n}
  defp num(n) when is_binary(n), do: num(String.trim(n))
  defp num(_), do: {:error, "a zone edge must be a number"}

  defp pos_int(n) when is_integer(n) and n > 0, do: {:ok, n}
  defp pos_int(n) when is_binary(n), do: pos_int(String.trim(n))

  defp pos_int(n) do
    case Integer.parse(to_string(n)) do
      {n, ""} when n > 0 -> {:ok, n}
      _ -> {:error, "a session needs a whole number of minutes"}
    end
  end

  defp start_ms(nil), do: {:ok, now_ms()}
  defp start_ms(n) when is_integer(n), do: {:ok, n}
  defp start_ms(_), do: {:ok, now_ms()}

  @doc """
  A session id.

  A UUID and not the eight-character token this used to mint: `hr_beats.session_id` is a
  `uuid` column, so every beat from a short id was refused by the store -- and refused at
  `:debug`, which is why a session could open, score 98 and keep nothing, twice, before
  anyone noticed. An id a key column cannot hold is not an id. `Ecto.UUID.cast/1` in
  `session_test.exs` is the assertion that keeps this true.
  """
  def new_id, do: Ecto.UUID.generate()

  @doc "Epoch milliseconds. The one clock every surface agrees on."
  def now_ms, do: System.system_time(:millisecond)

  # ----------------------------------------------------------------------------
  # the clock
  # ----------------------------------------------------------------------------

  def elapsed_ms(%__MODULE__{started_at: started}, now), do: max(0, now - started)

  @doc """
  Where the plan thinks it is: the clock minus the rests that stretched.

  A stretched rest is time the plan did not spend, so the plan's own position stands still
  while the rest is held at its end -- never moves backwards, which is what the first
  version did when it added fifteen seconds per reading. Counting against
  `elapsed - holds_ms` is what makes the extra seconds come out of the cycles that follow
  rather than out of the cool-down, and while a hold is open the position is the pin
  itself, so a poll between two beats cannot see the plan creep forward either.
  """
  def plan_ms(%__MODULE__{hold_pin: pin}, _now) when is_integer(pin), do: pin
  def plan_ms(%__MODULE__{} = s, now), do: max(0, elapsed_ms(s, now) - s.holds_ms)

  @doc """
  Which round of the plan this is, 1-based, capped at the last one.

  A round is a minute of an EMOM and one pass of the cycle when the plan has steps, so
  a 90-second circuit reports round 3 rather than a minute number nothing in it lines up
  with. A warm-up and a cool-down are not rounds: they happen once, before and after.
  """
  def round(%__MODULE__{steps: steps} = s, now) when is_list(steps),
    do: min(rounds(s), div(cycle_into_ms(s, plan_ms(s, now)), cycle_ms(steps)) + 1)

  def round(%__MODULE__{} = s, now), do: min(s.minutes, div(elapsed_ms(s, now), 60_000) + 1)

  @doc """
  How many rounds the plan holds: the minutes, or how many full cycles fit in the work
  window (the plan minus its once-only ends).
  """
  def rounds(%__MODULE__{steps: steps} = s) when is_list(steps),
    do: max(1, div(work_window_ms(s), cycle_ms(steps)))

  def rounds(%__MODULE__{} = s), do: s.minutes

  @doc "Seconds left in this round's current block -- the step, or the minute."
  def left_s(%__MODULE__{} = s, now), do: step(s, now)["left_s"]

  @doc """
  Which block you are in: `step`, `of_steps`, its `name`, the `next` one, and `left_s`,
  plus its `kind` and its `zone` when it has one.

  Without steps this is the EMOM the plan has always been -- two movements, a minute each,
  alternating. With steps it is the region the plan is in: the warm-up, the cycling middle,
  or the cool-down. One function, because a surface that asks "what am I doing" must not
  have to know which kind of plan it is holding.
  """
  def step(%__MODULE__{steps: steps} = s, now) when is_list(steps) do
    into = plan_ms(s, now)
    wall = elapsed_ms(s, now)
    {region, in_region} = place(s, steps, into, wall)
    {index, left} = position(region, in_region)
    # A held rest is still the block being shown: the plan stands at its end and the real
    # seconds are counted in `held_s`. Without this a held rest would look like the set had
    # already begun, which is the lie the hold exists to prevent.
    {index, left} = held(s, region, index, left)
    current = Enum.at(region, index)
    # What really comes next: the plan at the instant this block ends, not the block after
    # it *inside the same region*. A warm-up that wraps back to its first block, or a rest
    # that names a movement when the cool-down is what comes, is a page telling a person to
    # expect the wrong thing next.
    ahead_ms = if s.hold_pin == nil, do: block_end(region, in_region) - in_region, else: 0
    # `into` is a position inside one region and the cool-down's start is a position in the
    # session, so the two cannot be compared: a region-local 1620 s is not the session's
    # 1620 s. `into + ahead_ms` is where the plan's own clock will be when this block ends,
    # which is the number the cool-down's start is measured against.
    {next_block, next_kind} = successor(s, steps, into, ahead_ms, wall)

    %{
      "step" => index + 1,
      "of_steps" => length(region),
      "name" => current["name"],
      # The movement's own value, so a page does not have to match a label back to a
      # movement to show what to do with the body. Absent on a rest, which has none.
      "value" => current["value"],
      "next" => next_block["name"],
      "next_value" => next_block["value"],
      "left_s" => left,
      "kind" => kind_of(current),
      # The block just before this one, so a rest that has just ended is recognisable: that
      # boundary is the only place a rest may be held.
      "prev_kind" => if(index > 0, do: kind_of(Enum.at(region, index - 1))),
      "next_kind" => next_kind,
      "zone" => current["zone"]
    }
  end

  def step(%__MODULE__{} = s, now) do
    r = round(s, now)

    %{
      "step" => rem(r - 1, 2) + 1,
      "of_steps" => 2,
      "name" => movement(s.a, s.b, r),
      # An EMOM's two movements arrived as names, not values, so there is no value to
      # carry and a page shows the name it was given.
      "value" => nil,
      "next" => movement(s.a, s.b, r + 1),
      "next_value" => nil,
      "left_s" => 60 - rem(div(elapsed_ms(s, now), 1_000), 60),
      "kind" => "work",
      "next_kind" => "work",
      "zone" => nil
    }
  end

  # Where a plan instant falls: the once-only warm-up, the cycling middle, or the
  # once-only cool-down -- and where inside that region.
  #
  # The cool-down is decided by the **wall** clock while everything else is decided by plan
  # time. That is deliberate: a rest that stretched has moved the plan backwards, and if the
  # cool-down waited for plan time to reach it, the held seconds would be taken out of the
  # cool-down -- the one part of a session that must keep its length. Real time decides when
  # the cool-down begins, so the stretch comes out of the cycles, as promised.
  defp place(s, steps, into, wall) do
    %{prelude: prelude, cycle: cycle, coda: coda} = regions(steps)
    prelude_ms = sum_ms(prelude)
    coda_ms = sum_ms(coda)

    cond do
      prelude != [] and into < prelude_ms ->
        {prelude, into}

      coda != [] and wall >= coda_at(s, steps) ->
        # Clamped rather than trusted: a plan that has been held into overtime still ends
        # on its last cool-down block instead of running off the list.
        {coda, min(wall - coda_at(s, steps), max(coda_ms - 1, 0))}

      true ->
        cycle = if cycle == [], do: steps, else: cycle
        {cycle, rem(max(into - prelude_ms, 0), max(sum_ms(cycle), 1))}
    end
  end

  # The real instant the cool-down begins, or `nil` when the plan has no cool-down. Read by
  # `place` (so the cool-down cannot slip) and by `hold` (so a hold cannot delay it).
  defp coda_at(s, steps) do
    %{prelude: prelude, coda: coda} = regions(steps)
    if coda == [], do: 0, else: max(sum_ms(prelude), s.minutes * 60_000 - sum_ms(coda))
  end

  # The block that begins where this one ends -- or `%{}` (no name, no value) when the plan
  # is over, because "nothing comes next" is not a block.
  defp successor(s, steps, into, ahead_ms, wall) do
    %{coda: coda} = regions(steps)
    # Where the plan's clock will be when this block ends: the block the page is standing on
    # is replaced by whatever the plan holds at that instant.
    at = into + ahead_ms

    cond do
      at >= s.minutes * 60_000 ->
        {%{}, nil}

      # The cool-down starts on the wall clock, not on the plan's, so a block that would
      # begin at or after that second never plays: the cool-down is what comes next. This is
      # not a transient -- it is the last block of the cycle being cut by the end of the
      # session, and naming the movement there promises a set nobody will be shown (eir,
      # 0.21.8: 30 of 300 random sessions at rest->cooldown).
      #
      # `holds_ms` is the conversion between the two clocks, because it is exactly how far
      # the plan sits behind real time: the plan will be at `at` when the wall clock reads
      # `at + holds_ms`. Comparing a plan position with a wall instant without it would
      # call a block "cut by the cool-down" whenever the session had held at all.
      coda != [] and at >= coda_at(s, steps) - s.holds_ms ->
        {List.first(coda), "cooldown"}

      true ->
        {region, in_region} = place(s, steps, at, wall + ahead_ms)
        {index, _left} = position(region, in_region)
        block = Enum.at(region, index)
        {block, kind_of(block)}
    end
  end

  # The block a hold is standing in: the rest whose end it is pinned at, with no seconds
  # left, because the rest is over and the plan is waiting for the heart to come down.
  defp held(%__MODULE__{hold_pin: nil}, _region, index, left), do: {index, left}

  defp held(%__MODULE__{hold_pin: _}, region, index, left) do
    case index do
      i when i > 0 ->
        if kind_of(Enum.at(region, i - 1)) == "rest", do: {i - 1, 0}, else: {index, left}

      _ ->
        {index, left}
    end
  end

  # Where the block containing `into` stops.
  defp block_end(region, into) do
    region
    |> Enum.reduce_while(0, fn %{"seconds" => seconds}, at ->
      stop = at + seconds * 1_000
      if into < stop, do: {:halt, stop}, else: {:cont, stop}
    end)
    |> case do
      stop when is_integer(stop) -> stop
      _ -> sum_ms(region)
    end
  end

  # How far into the cycling middle we are: past the warm-up and past however many whole
  # cycles have already played.
  defp cycle_into_ms(s, into) do
    prelude_ms = sum_ms(regions(s.steps).prelude)
    max(into - prelude_ms, 0)
  end

  # The minutes the cycle has to fill: the plan minus the ends that happen once.
  defp work_window_ms(%__MODULE__{steps: steps} = s) do
    %{prelude: prelude, coda: coda} = regions(steps)
    max(s.minutes * 60_000 - sum_ms(prelude) - sum_ms(coda), 1_000)
  end

  defp position(region, into) do
    region
    |> Enum.reduce_while({0, 0}, fn %{"seconds" => seconds}, {index, at} ->
      if into < at + seconds * 1_000 do
        {:halt, {index, div(at + seconds * 1_000 - into + 999, 1_000)}}
      else
        {:cont, {index + 1, at + seconds * 1_000}}
      end
    end)
    |> then(fn {index, left} -> {min(index, length(region) - 1), left} end)
  end

  defp sum_ms(steps), do: steps |> Enum.map(& &1["seconds"]) |> Enum.sum() |> Kernel.*(1_000)

  defp cycle_ms(steps), do: sum_ms(regions(steps).cycle)

  @doc """
  The plan, as the log keeps it: length, window, steps. `steps` is absent for an EMOM
  rather than an empty list, so "no steps" and "steps that do nothing" stay different.
  """
  def plan(%__MODULE__{} = s) do
    plan = %{"minutes" => s.minutes, "zone" => %{"lo" => s.lo, "hi" => s.hi}}
    plan = if s.place, do: Map.put(plan, "place", s.place), else: plan
    plan = if s.a, do: Map.put(plan, "a", s.a), else: plan
    plan = if s.b, do: Map.put(plan, "b", s.b), else: plan
    if s.steps, do: Map.put(plan, "steps", s.steps), else: plan
  end

  @doc """
  The movements the plan will ask for, in the order it will ask for them.

  An EMOM's plan is the two it alternates; a routine's is its blocks. This is the list a
  briefing reads from, so the first two blocks are not the only ones a person is warned
  about -- a card that previews two of twelve and calls it today is the shock it was
  supposed to prevent.
  """
  def movements(%__MODULE__{steps: steps}) when is_list(steps),
    do: steps |> Enum.reject(&(kind_of(&1) == "rest")) |> Enum.map(& &1["name"]) |> Enum.uniq()

  def movements(%__MODULE__{} = s), do: [movement(s.a, s.b, 1), movement(s.a, s.b, 2)]

  @doc "The plan is over. The clock ends a session; nothing else does."
  def done?(%__MODULE__{} = s, now), do: elapsed_ms(s, now) >= s.minutes * 60_000

  @doc "Minutes finished so far, derived from the clock so it cannot disagree with the round."
  def chain(%__MODULE__{} = s, now), do: min(s.minutes, div(elapsed_ms(s, now), 60_000))

  # ----------------------------------------------------------------------------
  # measurement
  # ----------------------------------------------------------------------------

  @doc """
  How close one reading was to the window: 1.0 inside it, 0.0 at the edge of the strip.

  `nil` is not "far away", it is *unmeasured*, and `credit/3` banks nothing for it.
  """
  def closeness(%__MODULE__{} = s, bpm) when is_number(bpm) do
    cond do
      bpm >= s.lo and bpm <= s.hi -> 1.0
      bpm > s.hi -> max(0.0, 1.0 - (bpm - s.hi) / @reach)
      true -> max(0.0, 1.0 - (s.lo - bpm) / @reach)
    end
  end

  def closeness(_s, _bpm), do: nil

  @doc """
  Bank the time since the last tick: strictly at target, and how close it was.

  A gap longer than a minute is not credited at all -- the honesty of a score depends on
  it not counting the hours nobody was watching. Nor is a warm-up or a cool-down: those
  are the ends of a session, not the part the window is asking about, and a warm-up that
  climbed through the work zone would otherwise inflate the score it was preparing you
  for.
  """
  def credit(%__MODULE__{} = s, bpm, now) do
    dt = if s.last_tick, do: now - s.last_tick, else: 0
    usable = dt > 0 and dt <= @max_gap_ms
    counts = work_now?(s, now, bpm)
    in_window = bpm != nil and bpm >= s.lo and bpm <= s.hi
    gained = if in_window and usable and counts, do: dt, else: 0
    quality = if usable and counts, do: round(dt * (closeness(s, bpm) || 0.0)), else: 0

    %{
      s
      | zone_ms: s.zone_ms + gained,
        quality_ms: s.quality_ms + quality,
        last_tick: now
    }
  end

  # A plan without phases counts all of itself (nothing changed for it); a phased plan
  # counts only its work steps.
  defp work_now?(%__MODULE__{steps: steps}, _now, _bpm) when not is_list(steps), do: true

  defp work_now?(%__MODULE__{steps: steps} = s, now, _bpm) do
    if phased?(steps), do: step(s, now)["kind"] == "work", else: true
  end

  @doc "0-100: how close the heart stayed over the plan's work window, whether or not it got there."
  def score(%__MODULE__{} = s) do
    planned =
      if is_list(s.steps) and phased?(s.steps), do: work_window_ms(s), else: s.minutes * 60_000

    min(100, div(s.quality_ms * 100, max(1, planned)))
  end

  @doc "Seconds strictly inside the window, counted during work."
  def zone_s(%__MODULE__{zone_ms: ms}), do: div(ms, 1_000)

  @doc false
  def band(%__MODULE__{}, _now, nil), do: :none

  def band(%__MODULE__{} = s, now, bpm) do
    {lo, hi} = zone_now(s, now)

    cond do
      bpm > hi and s.above_since != nil -> :high
      # In a rest, low is not a problem to warn about: it is the rest working.
      kind_now(s, now) == "rest" -> :ok
      bpm < lo and s.below_since != nil -> :low
      true -> :ok
    end
  end

  # ----------------------------------------------------------------------------
  # one beat
  # ----------------------------------------------------------------------------

  @doc """
  Take one reading: credit it, move the dwell timers, and open a cue if the instruction
  changed.

  A cue is a change of instruction, not a ticker: it fires on a transition, holds for
  `#{div(@cue_hold_ms, 1000)} s`, and then goes quiet. Two *warnings* never share
  `#{div(@cue_gap_ms, 1000)} s`; the nod when you come back is exempt, because it can
  only fire after a fresh dwell on the other side.
  """
  def beat(%__MODULE__{} = s, bpm, now) do
    s = credit(s, bpm, now)
    s = dwell(s, bpm, now)
    band = band(s, now, bpm)
    s = transition(s, band, now)
    s = hold(s, bpm, now)
    %{s | last_band: band}
  end

  # A rest is **held at its end**, never grown underneath the plan.
  #
  # The rest's own end is the only place a stretch may begin. There the plan stops moving and
  # the rest stays on the page with `left_s` 0, `held_s` counting the real seconds; `step/2`
  # reports that rest for as long as the pin is open, so the block that follows the rest is
  # never shown before the rest has actually been given up. The first version added fifteen
  # seconds per reading, which put the plan fifteen seconds back *inside the set the rest was
  # interrupting*; a heart that stayed high repeated the set until the session ran out, with
  # no cool-down at all. A pin cannot do that.
  #
  # Held time is capped per rest, measured from the wall clock rather than counted per
  # reading -- readings arrive once a second and any per-reading step sizes the stretch by
  # however often somebody polls -- and each rest end may be held once.
  defp hold(%__MODULE__{steps: steps} = s, bpm, now) when is_list(steps) do
    {_lo, hi} = zone_now(s, now)
    hot? = is_number(bpm) and bpm > hi
    # A hold never delays the cool-down: when real time reaches it, the hold is over. This
    # is the same condition `place/4` uses to choose the cool-down, so the two cannot
    # disagree about when the cool-down has begun.
    coda? = regions(steps).coda != [] and elapsed_ms(s, now) >= coda_at(s, steps)

    cond do
      s.hold_at != nil and hot? and not coda? and now - s.hold_at < @max_hold_ms ->
        # Pinned, not moved: `holds_ms` is whatever makes `plan_ms` equal the pin this
        # instant, so the plan stands still while the real seconds pass.
        %{s | holds_ms: elapsed_ms(s, now) - s.hold_pin, hold_ms: now - s.hold_at}

      s.hold_at != nil ->
        %{
          s
          | hold_at: nil,
            hold_pin: nil,
            hold_ref: nil,
            hold_ms: 0,
            holds_ms: max(s.holds_ms, elapsed_ms(s, now) - s.hold_pin)
        }

      hot? and at_rest_end?(s, steps, now) ->
        start_hold(s, now)

      true ->
        %{s | hold_ref: nil, hold_ms: 0}
    end
  end

  defp hold(s, _bpm, _now), do: s

  # The one instant a hold may begin: the plan has just crossed a rest's end.
  #
  # "The previous block is a rest" is not that instant — in a cycle of work and rest the
  # previous block is a rest for every work block after the first, so a guard written that
  # way opened a hold in the *middle* of a set and pinned the plan at the block's start,
  # which quietly took the set back. The test has to be about the clock: the work block has
  # only just begun. (Found by eir's 300-session property test; the same shape as RMSSD's
  # "adjacency is a question about the clock".)
  @just_started_ms 1_500

  defp at_rest_end?(s, steps, now) do
    into = plan_ms(s, now)
    {region, in_region} = place(s, steps, into, elapsed_ms(s, now))
    {index, left} = position(region, in_region)
    block = Enum.at(region, index)

    # `left` is whole seconds, rounded up, so this is "the block has just begun" rather than
    # a millisecond comparison of two different units -- the arithmetic that made the first
    # version of this guard silently never fire.
    index > 0 and kind_of(block) == "work" and kind_of(Enum.at(region, index - 1)) == "rest" and
      left >= block["seconds"] - div(@just_started_ms + 999, 1_000)
  end

  # Stop the plan where it is at the rest's end, and remember the real instant the hold began
  # so the stretch can be measured rather than counted.
  defp start_hold(%__MODULE__{steps: steps} = s, now) do
    into = plan_ms(s, now)
    wall = elapsed_ms(s, now)
    {region, in_region} = place(s, steps, into, wall)
    {index, _left} = position(region, in_region)
    # The boundary is where this block begins, translated into whole-plan time: a region's
    # `in_region` is relative to itself, and the cycle has already played some passes.
    boundary = into - in_region + sum_ms(Enum.take(region, index))
    # The pin is where the plan already is, not where the rest ended: moving the plan back
    # by the reading's own overshoot would be a decrease, and the whole point is that the
    # plan stops. `step/2` shows the rest for as long as the pin is open.
    pin = max(into, boundary)

    if boundary == s.hold_seen do
      # This rest end was already held as long as it may be. The plan goes on.
      %{s | hold_ref: nil, hold_ms: 0}
    else
      %{
        s
        | holds_ms: max(elapsed_ms(s, now) - pin, s.holds_ms),
          hold_ms: 0,
          hold_ref: {round(s, now), index + 1},
          hold_at: now,
          hold_pin: pin,
          hold_seen: boundary
      }
    end
  end

  defp dwell(s, bpm, now) do
    {lo, hi} = zone_now(s, now)
    # A rest is not a place to be pushed: below the window while resting is what a rest is
    # for, so no dwell starts there and no low cue is owed.
    resting? = kind_now(s, now) == "rest"

    cond do
      bpm == nil or bpm <= hi -> %{s | above_since: nil}
      s.above_since == nil -> %{s | above_since: now}
      true -> s
    end
    |> then(fn s ->
      cond do
        bpm == nil or resting? or bpm >= lo -> %{s | below_since: nil}
        s.below_since == nil -> %{s | below_since: now}
        true -> s
      end
    end)
  end

  defp transition(s, band, now) do
    changed? = s.last_band != nil and s.last_band != band

    dwelled? =
      now - (s.above_since || now) >= @above_ms or now - (s.below_since || now) >= @below_ms

    cond do
      band == :none -> %{s | cue: nil}
      # Back inside after a sustained excursion: the one nod that is always welcome.
      changed? and band == :ok and s.last_band in [:high, :low] -> put_cue(s, now, :back)
      # A warning needs both the crossing and the dwell; a single spike is a wrist.
      changed? and band in [:high, :low] and dwelled? -> put_cue(s, now, band)
      # Any other change of instruction clears the old cue rather than repeating it.
      changed? -> %{s | cue: nil}
      true -> s
    end
  end

  defp put_cue(s, now, kind) do
    if kind != :back and s.cue_at != nil and now - s.cue_at < @cue_gap_ms do
      %{s | cue_at: s.cue_at}
    else
      list = Map.fetch!(@cues, kind)

      %{
        s
        | cue: Enum.at(list, rem(s.cue_seq, length(list))),
          cue_at: now,
          cue_seq: s.cue_seq + 1
      }
    end
  end

  @doc "The instruction, in one verb. A cue only ever rides on top of it."
  def verdict(%__MODULE__{}, _now, nil), do: "NO BEAT"

  # The instruction is judged against **what this phase asks for**, not against the work
  # window in every phase. A warm-up at 105 sitting inside its own 100-110 block is doing
  # exactly what it was told, and calling that PUSH teaches a person to ignore the word.
  # A rest has two instructions and neither of them is PUSH: settle, or come down.
  def verdict(%__MODULE__{} = s, now, bpm) do
    {lo, hi} = zone_now(s, now)
    kind = kind_now(s, now)

    cond do
      bpm > hi and kind == "rest" -> "LET IT DROP"
      bpm > hi -> if sustained?(s.above_since, now, @above_ms), do: "EASE OFF", else: "HOLD THIS"
      kind == "rest" -> "REST"
      bpm >= lo -> "HOLD THIS"
      # A cool-down already below its own window is a body doing what was asked.
      kind == "cooldown" -> "HOLD THIS"
      true -> if sustained?(s.below_since, now, low_ms(s, now)), do: "PUSH", else: "HOLD THIS"
    end
  end

  # The window this phase is asking about: the step's own zone when it carries one, and the
  # session's work window otherwise. The page never computes this -- `phase_zone` is the
  # same answer on the wire.
  defp zone_now(%__MODULE__{steps: steps} = s, now) when is_list(steps) do
    case step(s, now)["zone"] do
      %{"lo" => lo, "hi" => hi} -> {lo, hi}
      _ -> {s.lo, s.hi}
    end
  end

  defp zone_now(%__MODULE__{} = s, _now), do: {s.lo, s.hi}

  defp kind_now(%__MODULE__{steps: steps} = s, now) when is_list(steps), do: step(s, now)["kind"]
  defp kind_now(%__MODULE__{}, _now), do: "work"

  # Under the window during a work block, a push is owed in ten seconds rather than thirty:
  # a warm-up is allowed to be a warm-up, a work block is not.
  defp low_ms(%__MODULE__{} = s, now),
    do: if(kind_now(s, now) == "work", do: @below_work_ms, else: @below_ms)

  defp sustained?(nil, _now, _ms), do: false
  defp sustained?(since, now, ms), do: now - since >= ms

  @doc "The top line: the verdict, with the cue beside it while the cue is fresh."
  def top_line(%__MODULE__{} = s, now, bpm) do
    if s.cue != nil and s.cue_at != nil and now - s.cue_at < @cue_hold_ms do
      upcase("#{verdict(s, now, bpm)} #{s.cue}")
    else
      upcase(verdict(s, now, bpm))
    end
  end

  defp upcase(text), do: String.upcase(text)

  # ----------------------------------------------------------------------------
  # what the client asks for
  # ----------------------------------------------------------------------------

  @doc """
  The state of the session, as data.

  Deliberately not a page: the lens decides which line goes where, and this module does
  not know what a container is. The numbers here are the ones the bot would stake its
  log on.
  """
  def snapshot(%__MODULE__{} = s, now, bpm) do
    here = step(s, now)
    phased = is_list(s.steps) and phased?(s.steps)

    %{
      "session_id" => s.id,
      "minutes" => s.minutes,
      "zone" => %{"lo" => s.lo, "hi" => s.hi},
      "place" => s.place,
      # Whether this is a cycle of blocks or two movements alternating. The page cannot
      # infer it: a two-block circuit and an EMOM both report `of_steps: 2`, and a page
      # that guessed would call a routine a metronome.
      "kind" => if(s.steps, do: "circuit", else: "emom"),
      # Every movement the plan will ask for, in the order it will ask for them. A page
      # that is about to start cannot reconstruct this from `movement` and `next`, and a
      # briefing that names only the first two blocks is a briefing that leaves the rest
      # a surprise.
      "plan" => movements(s),
      "round" => round(s, now),
      "of" => rounds(s),
      "step" => here["step"],
      "of_steps" => here["of_steps"],
      "left_s" => here["left_s"],
      # The phase is the bot's answer, never the page's inference: a warm-up block and a
      # work block both have a name and a length, and only the plan knows which is which.
      "phase" => if(phased, do: here["kind"]),
      "phase_zone" => here["zone"] || %{"lo" => s.lo, "hi" => s.hi},
      "phase_left_s" => here["left_s"],
      "next_kind" => here["next_kind"],
      # The seconds a rest has already stretched, so a page can show the rest growing
      # instead of wondering why the clock stopped.
      "held_s" => div(s.hold_ms, 1_000),
      "chain" => chain(s, now),
      "movement" => here["name"],
      # The movement's value beside its name: the label is what a person reads, the value is
      # what a page can look things up by and what a log records.
      "value" => here["value"],
      "next" => here["next"],
      "next_value" => here["next_value"],
      # The whole clock, block for block, in the same shape `session.start` answered with.
      # A page that joins a session already running cannot rebuild the blocks from
      # `movement` and `next`, and a briefing that names only the next two is a briefing
      # that leaves the rest a surprise.
      "steps" => s.steps,
      "bpm" => bpm,
      "closeness" => closeness(s, bpm),
      "verdict" => top_line(s, now, bpm),
      "cue" => if(s.cue_at != nil and now - s.cue_at < @cue_hold_ms, do: s.cue),
      "zone_s" => zone_s(s),
      "score" => score(s),
      "elapsed_s" => div(elapsed_ms(s, now), 1_000),
      "done" => done?(s, now)
    }
  end

  @doc false
  # Round odd is `a`, round even is `b`; the same alternation the plan is written in.
  def movement(nil, nil, _round), do: nil
  def movement(a, nil, _round), do: a
  def movement(nil, b, _round), do: b
  def movement(a, b, round), do: if(rem(round, 2) == 1, do: a, else: b)

  @doc """
  What the session did, for the log and the closing page.

  `title` carries the two numbers the workouts table has no column for. That is the
  honest place for them today: the log is readable, and the bot can say "7 min at
  target, score 59" without a schema change claiming it always has.
  """
  def summary(%__MODULE__{} = s, now) do
    zone_min = div(zone_s(s), 60)
    score = score(s)

    %{
      "session_id" => s.id,
      "minutes" => s.minutes,
      "zone_s" => zone_s(s),
      "score" => score,
      "elapsed_s" => div(elapsed_ms(s, now), 1_000),
      "title" => title(s, zone_min, score),
      "movement" => step(s, now)["name"]
    }
  end

  defp title(%__MODULE__{title: title}, _zone_min, _score) when is_binary(title), do: title

  defp title(%__MODULE__{} = s, zone_min, score) do
    details =
      [if(zone_min > 0, do: "#{zone_min} min at target"), "score #{score}"]
      |> Enum.reject(&is_nil/1)
      |> Enum.join(", ")

    "#{kind(s)} #{s.minutes} (#{details})"
  end

  # A routine of steps is a circuit; the two-movement plan keeps the name it has had since
  # the first session, because the log is read by humans who search for it.
  defp kind(%__MODULE__{steps: steps}) when is_list(steps), do: "Circuit"
  defp kind(%__MODULE__{}), do: "EMOM"

  # ----------------------------------------------------------------------------
  # the run: derived from the log, never counted by hand
  # ----------------------------------------------------------------------------

  @doc """
  The current run: consecutive days ending today or yesterday.

  Yesterday is allowed because a session finished at 23:50 and the clock rolling over
  did not make it a missed day. Two sessions in one day are still one day.
  """
  def current_run(dates, today) do
    days =
      dates |> Enum.map(&to_date/1) |> Enum.reject(&is_nil/1) |> Enum.uniq() |> Enum.sort(:desc)

    case days do
      [] ->
        0

      [newest | _] ->
        if Date.diff(today, newest) <= 1 do
          Enum.reduce_while(days, {1, newest}, fn day, {run, cursor} ->
            cond do
              day == cursor -> {:cont, {run, day}}
              Date.diff(cursor, day) == 1 -> {:cont, {run + 1, day}}
              true -> {:halt, {run, cursor}}
            end
          end)
          |> elem(0)
        else
          0
        end
    end
  end

  @doc "The longest run anywhere in the log. A reset keeps this."
  def longest_run(dates) do
    days = dates |> Enum.map(&to_date/1) |> Enum.reject(&is_nil/1) |> Enum.uniq() |> Enum.sort()

    days
    |> Enum.reduce({0, 0, nil}, fn day, {best, run, prev} ->
      run = if prev != nil and Date.diff(day, prev) == 1, do: run + 1, else: 1
      {max(best, run), run, day}
    end)
    |> elem(0)
  end

  @doc false
  def to_date(%Date{} = d), do: d
  def to_date(%DateTime{} = d), do: DateTime.to_date(d)

  def to_date(str) when is_binary(str) do
    case Date.from_iso8601(str) do
      {:ok, d} -> d
      _ -> nil
    end
  end

  def to_date(_), do: nil
end
