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
         {:ok, started_at} <- start_ms(field(params, :started_at)) do
      {:ok,
       %__MODULE__{
         id: field(params, :id) || new_id(),
         lo: lo,
         hi: hi,
         minutes: minutes,
         started_at: started_at,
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

  @doc "Which round of the plan this is, 1-based, capped at the last one."
  def round(%__MODULE__{} = s, now), do: min(s.minutes, div(elapsed_ms(s, now), 60_000) + 1)

  @doc "Seconds left in this round."
  def left_s(%__MODULE__{} = s, now), do: 60 - rem(div(elapsed_ms(s, now), 1_000), 60)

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
    %{
      "session_id" => s.id,
      "minutes" => s.minutes,
      "zone" => %{"lo" => s.lo, "hi" => s.hi},
      "round" => round(s, now),
      "of" => s.minutes,
      "left_s" => left_s(s, now),
      "chain" => chain(s, now),
      "movement" => movement(s.a, s.b, round(s, now)),
      "next" => movement(s.a, s.b, round(s, now) + 1),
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
      "movement" => movement(s.a, s.b, round(s, now))
    }
  end

  defp title(%__MODULE__{title: title}, _zone_min, _score) when is_binary(title), do: title

  defp title(%__MODULE__{} = s, zone_min, score) do
    details =
      [if(zone_min > 0, do: "#{zone_min} min at target"), "score #{score}"]
      |> Enum.reject(&is_nil/1)
      |> Enum.join(", ")

    "EMOM #{s.minutes} (#{details})"
  end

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
