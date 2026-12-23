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

  ## When it ends

  By the clock. `finish/1` exists for leaving early, and it is not the door the plan
  uses: a timer that waits for your hands is a timer that fails when your hands are
  full.
  """

  @above_ms 20_000
  @below_ms 30_000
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
  @max_steps 12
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
    zone_ms: 0,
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
         {:ok, started_at} <- start_ms(field(params, :started_at)) do
      {:ok,
       %__MODULE__{
         id: field(params, :id) || new_id(),
         lo: lo,
         hi: hi,
         minutes: minutes,
         started_at: started_at,
         steps: steps,
         a: field(params, :a),
         b: field(params, :b),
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
  defp steps(nil), do: {:ok, nil}
  defp steps([]), do: {:ok, nil}
  defp steps([_ | _] = list), do: steps(Enum.with_index(list), [])

  # Anything else is refused rather than guessed: a routine the bot half-understood would
  # tick a person through the wrong movements.
  defp steps(other), do: {:error, "steps must be a list, not #{inspect(other)}"}

  defp steps([], acc) do
    if length(acc) > @max_steps do
      {:error, "a routine is at most #{@max_steps} steps"}
    else
      {:ok, Enum.reverse(acc)}
    end
  end

  defp steps([{step, i} | rest], acc) when is_map(step) do
    name = Map.get(step, "name") || Map.get(step, :name)
    seconds = Map.get(step, "seconds") || Map.get(step, :seconds) || Map.get(step, "s")

    if not is_binary(name) or String.trim(name) == "" do
      {:error, "step #{i + 1} needs a name"}
    else
      case pos_int(seconds) do
        {:ok, seconds} when seconds <= @max_step_seconds ->
          steps(rest, [%{"name" => String.trim(name), "seconds" => seconds} | acc])

        {:ok, _} ->
          {:error, "step #{i + 1} is longer than #{div(@max_step_seconds, 60)} minutes"}

        {:error, _} ->
          {:error, "step #{i + 1} needs a length in seconds"}
      end
    end
  end

  defp steps([{step, i} | _rest], _acc),
    do: {:error, "step #{i + 1} must be a map, not #{inspect(step)}"}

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
  Which round of the plan this is, 1-based, capped at the last one.

  A round is a minute of an EMOM and one pass of the cycle when the plan has steps, so
  a 90-second circuit reports round 3 rather than a minute number nothing in it lines up
  with.
  """
  def round(%__MODULE__{steps: steps} = s, now) when is_list(steps),
    do: min(rounds(s), div(elapsed_ms(s, now), cycle_ms(steps)) + 1)

  def round(%__MODULE__{} = s, now), do: min(s.minutes, div(elapsed_ms(s, now), 60_000) + 1)

  @doc "How many rounds the plan holds: the minutes, or how many full cycles fit in them."
  def rounds(%__MODULE__{steps: steps} = s) when is_list(steps),
    do: max(1, div(s.minutes * 60_000, cycle_ms(steps)))

  def rounds(%__MODULE__{} = s), do: s.minutes

  @doc "Seconds left in this round's current block -- the step, or the minute."
  def left_s(%__MODULE__{} = s, now), do: step(s, now)["left_s"]

  @doc """
  Which block you are in: `step`, `of_steps`, its `name`, the `next` one, and `left_s`.

  Without steps this is the EMOM the plan has always been -- two movements, a minute each,
  alternating. With steps it is the cycle they describe. One function, because a surface
  that asks "what am I doing" must not have to know which kind of plan it is holding.
  """
  def step(%__MODULE__{steps: steps} = s, now) when is_list(steps) do
    into = rem(div(elapsed_ms(s, now), 1_000), cycle_s(steps))
    {index, left} = position(steps, into)
    current = Enum.at(steps, index)
    next = Enum.at(steps, rem(index + 1, length(steps)))

    %{
      "step" => index + 1,
      "of_steps" => length(steps),
      "name" => current["name"],
      "next" => next["name"],
      "left_s" => left
    }
  end

  def step(%__MODULE__{} = s, now) do
    r = round(s, now)

    %{
      "step" => rem(r - 1, 2) + 1,
      "of_steps" => 2,
      "name" => movement(s.a, s.b, r),
      "next" => movement(s.a, s.b, r + 1),
      "left_s" => 60 - rem(div(elapsed_ms(s, now), 1_000), 60)
    }
  end

  defp position(steps, into) do
    steps
    |> Enum.reduce_while({0, 0}, fn %{"seconds" => seconds}, {index, at} ->
      if into < at + seconds do
        {:halt, {index, at + seconds - into}}
      else
        {:cont, {index + 1, at + seconds}}
      end
    end)
  end

  defp cycle_s(steps), do: steps |> Enum.map(& &1["seconds"]) |> Enum.sum()
  defp cycle_ms(steps), do: cycle_s(steps) * 1_000

  @doc """
  The plan, as the log keeps it: length, window, steps. `steps` is absent for an EMOM
  rather than an empty list, so "no steps" and "steps that do nothing" stay different.
  """
  def plan(%__MODULE__{} = s) do
    plan = %{"minutes" => s.minutes, "zone" => %{"lo" => s.lo, "hi" => s.hi}}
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
    do: Enum.map(steps, & &1["name"])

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
  it not counting the hours nobody was watching.
  """
  def credit(%__MODULE__{} = s, bpm, now) do
    dt = if s.last_tick, do: now - s.last_tick, else: 0
    usable = dt > 0 and dt <= @max_gap_ms
    in_window = bpm != nil and bpm >= s.lo and bpm <= s.hi
    gained = if in_window and usable, do: dt, else: 0
    quality = if usable, do: round(dt * (closeness(s, bpm) || 0.0)), else: 0

    %{
      s
      | zone_ms: s.zone_ms + gained,
        quality_ms: s.quality_ms + quality,
        last_tick: now
    }
  end

  @doc "0-100: how close the heart stayed over the whole plan, whether or not it got there."
  def score(%__MODULE__{} = s) do
    min(100, div(s.quality_ms * 100, max(1, s.minutes * 60_000)))
  end

  @doc "Seconds strictly inside the window."
  def zone_s(%__MODULE__{zone_ms: ms}), do: div(ms, 1_000)

  @doc false
  def band(%__MODULE__{}, nil), do: :none

  def band(%__MODULE__{} = s, bpm) do
    cond do
      bpm > s.hi and s.above_since != nil -> :high
      bpm < s.lo and s.below_since != nil -> :low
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
    band = band(s, bpm)
    s = transition(s, band, now)
    %{s | last_band: band}
  end

  defp dwell(s, bpm, now) do
    cond do
      bpm == nil or bpm <= s.hi -> %{s | above_since: nil}
      s.above_since == nil -> %{s | above_since: now}
      true -> s
    end
    |> then(fn s ->
      cond do
        bpm == nil or bpm >= s.lo -> %{s | below_since: nil}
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

  def verdict(%__MODULE__{} = s, now, bpm) do
    case band(s, bpm) do
      :high -> if sustained?(s.above_since, now, @above_ms), do: "EASE OFF", else: "HOLD THIS"
      :low -> if sustained?(s.below_since, now, @below_ms), do: "PUSH", else: "HOLD THIS"
      _ -> "HOLD THIS"
    end
  end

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

    %{
      "session_id" => s.id,
      "minutes" => s.minutes,
      "zone" => %{"lo" => s.lo, "hi" => s.hi},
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
      "chain" => chain(s, now),
      "movement" => here["name"],
      "next" => here["next"],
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
