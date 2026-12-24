defmodule BotArmyFitness.TimedPlan do
  @moduledoc """
  Today's session as **timed blocks**: a warm-up that climbs, a middle that cycles, a
  cool-down that lets go.

  `BotArmyFitness.Coach` answers what to do today — six slots, each with the movements
  the room can do and her own next number beside them. That answer is the *content* of a
  session; it is not a clock. This module is the clock: the same movements written as
  `{name, seconds, kind, zone}` blocks that `BotArmyFitness.Session` can tick, which is what
  the glasses and `fitness.session.start` both need.

  ## The movements are the coach's; only the durations are a default

  A generated plan says `"provenance": "default"`, and it means it: the *choice* of
  movements is the coach's rotation filtered by the room she is in, and the *lengths* are
  this module's standing shape (a tenth of the session warm-up, 45 s on and 60 s off,
  a tenth cool-down). Nothing here pretends to be read from her log — a card that said
  "your plan" over invented seconds would be a forecast dressed as a memory.

  ## A place is a room, and a room limits the movements

  `place` narrows the movements to what that room can do: `"home"` is the MaxPRO, the
  bars and the bell; the other place is the bell and the floor. A slot with nothing left
  in it is dropped rather than shown empty, and a plan with fewer than two movements left
  is **refused** — a circuit of one movement is not a session, and a session that quietly
  became one would be a shorter workout wearing the same name.

  ## Why the warm-up climbs and is not one block

  A warm-up that sits at one heart rate for five minutes is a wait. Three blocks with rising
  windows give the wearer something to walk into, and the lens draws the window it is
  given rather than computing a ramp it was never told about.
  """

  alias BotArmyFitness.{ExerciseCatalog, Gear}

  # The standing shape, stated once. A tenth of the session for each end, bounded so a
  # twenty-minute session is not all warm-up and an hour is not five minutes of it.
  @warmup_share 10
  @min_end_minutes 3
  @max_end_minutes 8
  # A work block is shorter than a rest on purpose: the rest is where the next block is
  # read, and a person holding a kettlebell is not reading a page.
  @work_seconds 45
  @rest_seconds 60
  # When the cycle does not fit the work window at the standing shape, one fallback and
  # then a refusal. Trimming a plan until it fits is how a session becomes a list of the
  # first thing that happened to fit.
  @tight_work_seconds 30
  @tight_rest_seconds 30
  # The warm-up's own floor: the bottom of the ramp, never below a resting heart.
  @warmup_floor 60
  # The shortest session that is still three phases: two ends at their own floor plus one
  # work-and-rest cycle. Shorter than this and the "warm-up" is the session.
  @min_minutes 8

  # The check-off list for a place -- or `nil` for a house that never checked anything off,
  # which is every piece in the gym. Stated as a type because the alternative is a caller
  # passing a bare string and this module quietly treating a room's name as its gear list.
  @type available :: [String.t()] | nil
  @type opts :: %{
          optional(String.t()) => term(),
          optional(atom()) => term()
        }

  @doc """
  Build a timed plan for `session` (the coach's map with `"slots"`), in `opts`.

  `opts` carries `minutes`, `zone` (`%{"lo", "hi"}`) and `place`. Returns
  `{:ok, plan}` with `"steps"`, or `{:error, reason}` for a request this module will not
  dress up as a plan.
  """
  def build(session, opts) when is_map(session) and is_map(opts) do
    with {:ok, minutes} <- minutes(opts),
         {:ok, {lo, hi}} <- zone(opts),
         {:ok, place} <- place(opts),
         {:ok, moves} <- moves(session, opts) do
      ends = Enum.min([@max_end_minutes, max(@min_end_minutes, round(minutes / @warmup_share))])
      work_minutes = minutes - ends * 2

      with {:ok, round, cycle} <- cycle(moves, work_minutes) do
        {:ok,
         %{
           "title" => title(session, minutes),
           "workout_type" => "strength",
           "minutes" => minutes,
           "zone" => %{"lo" => lo, "hi" => hi},
           "place" => place,
           "provenance" => "default",
           # The movements the plan actually holds, which is not always every movement the
           # room allows: a ten-minute session does four of them, and the answer must say so.
           "moves" => Enum.map(round, & &1["label"]),
           "steps" => warmup_steps(ends, lo) ++ cycle ++ cooldown_steps(ends, lo)
         }}
      end
    end
  end

  @spec build(map(), opts()) :: {:ok, map()} | {:error, atom() | tuple()}
  def build(_session, _opts), do: {:error, :no_session}

  @doc """
  The movements this room can do today, one per slot, in the coach's own order.

  A slot whose every movement needs a piece the room does not have is dropped. `available`
  is the check-off list for the place, or `nil` for a house that has never checked
  anything off — the whole gym, which is the state a new house is in.
  """
  @spec moves(map(), opts()) :: {:ok, [map()]} | {:error, atom()}
  def moves(session, opts) do
    slots = session["slots"]

    if is_list(slots) and slots != [] do
      available = Map.get(opts, "available")

      picks =
        slots
        |> Enum.map(&pick(&1, available))
        |> Enum.reject(&is_nil/1)

      # Two movements is the floor for a circuit: one movement is a timer, and the person
      # standing there already knows what a timer is.
      if length(picks) >= 2, do: {:ok, picks}, else: {:error, :no_moves_for_place}
    else
      {:error, :no_slots}
    end
  end

  defp pick(slot, available) do
    slot["options"]
    |> List.wrap()
    |> Enum.find(fn value -> here?(value, available) end)
    |> case do
      nil -> nil
      # `label/1` answers a string for anything it is handed (`to_string/1` for a movement
      # the menu does not know), so there is no `|| value` fallback here to get wrong.
      value -> %{"value" => value, "label" => ExerciseCatalog.label(value)}
    end
  end

  # `nil` means "never checked off", and it is a room with everything in it rather than a
  # room with nothing: that distinction is the whole reason the store answers `nil` at all.
  defp here?(_value, available) when is_nil(available), do: true

  defp here?(value, available) when is_list(available) do
    equipment = ExerciseCatalog.equipment_for(value)
    equipment == nil or equipment in available
  end

  defp here?(_value, _available), do: true

  # One pass of the middle: each movement, then a rest. `Session` repeats this until the
  # cool-down window opens, so the list here is one cycle and not the whole session.
  defp cycle(moves, work_minutes) do
    work_s = work_minutes * 60
    n = length(moves)

    cond do
      n * (@work_seconds + @rest_seconds) <= work_s ->
        {:ok, moves, cycle_steps(moves, @work_seconds, @rest_seconds)}

      n * (@tight_work_seconds + @tight_rest_seconds) <= work_s ->
        {:ok, moves, cycle_steps(moves, @tight_work_seconds, @tight_rest_seconds)}

      # The clock decides how many movements a round holds. A ten-minute session cannot do
      # six movements with rests between them: at the tight shape a round of six needs six
      # minutes and the work window is four. Refusing the whole plan there was a plan that
      # never shipped -- measured on air, 2026-12-24, `fitness.session.start {"minutes":10}`
      # answered `steps: null` because her coach card has six slots. So the round takes as
      # many of the coach's movements, in the coach's order, as the window can hold, and the
      # answer's own `moves` names them: nothing is invented and nothing is hidden.
      true ->
        round(work_s, moves)
    end
  end

  # Two movements is the floor, because one movement is a timer; below that the session is
  # its own warm-up and there is no plan to offer.
  defp round(work_s, moves) do
    fits = div(work_s, @tight_work_seconds + @tight_rest_seconds)

    if fits >= 2 do
      round = Enum.take(moves, fits)
      {:ok, round, cycle_steps(round, @tight_work_seconds, @tight_rest_seconds)}
    else
      {:error, :work_window_too_short}
    end
  end

  defp cycle_steps(moves, work, rest) do
    moves
    |> Enum.map(fn move ->
      [
        %{"name" => move["label"], "seconds" => work, "kind" => "work"},
        %{"name" => "rest", "seconds" => rest, "kind" => "rest"}
      ]
    end)
    |> List.flatten()
  end

  # Three rising windows, so the warm-up is something to walk into rather than a wait. The
  # last one ends at the bottom of the work window, which is where the first work block
  # starts: the ramp and the plan meet at the same number.
  defp warmup_steps(minutes, lo) do
    third = div(minutes * 60, 3)
    ramp = max(lo - 30, @warmup_floor)

    [
      %{
        "name" => "easy cardio",
        "seconds" => third,
        "kind" => "warmup",
        "zone" => %{"lo" => ramp, "hi" => ramp + 10}
      },
      %{
        "name" => "mobility",
        "seconds" => third,
        "kind" => "warmup",
        "zone" => %{"lo" => ramp + 10, "hi" => ramp + 20}
      },
      %{
        "name" => "ramp up",
        "seconds" => minutes * 60 - third * 2,
        "kind" => "warmup",
        "zone" => %{"lo" => ramp + 20, "hi" => lo}
      }
    ]
  end

  # The way back down, in two blocks: the work window's top first, the floor last. A
  # cool-down that asked for the work window would be a third work block with a nicer name.
  defp cooldown_steps(minutes, lo) do
    half = div(minutes * 60, 2)
    floor = max(lo - 30, @warmup_floor)

    [
      %{
        "name" => "easy walk",
        "seconds" => half,
        "kind" => "cooldown",
        "zone" => %{"lo" => lo - 15, "hi" => lo}
      },
      %{
        "name" => "floor stretch",
        "seconds" => minutes * 60 - half,
        "kind" => "cooldown",
        "zone" => %{"lo" => floor, "hi" => lo - 15}
      }
    ]
  end

  defp minutes(opts) do
    case Map.get(opts, "minutes") do
      n when is_integer(n) and n >= @min_minutes -> {:ok, n}
      n when is_integer(n) -> {:error, {:too_short, n}}
      _ -> {:error, :no_minutes}
    end
  end

  defp zone(opts) do
    case Map.get(opts, "zone") do
      %{"lo" => lo, "hi" => hi} when is_number(lo) and is_number(hi) and hi > lo ->
        {:ok, {lo, hi}}

      %{lo: lo, hi: hi} when is_number(lo) and is_number(hi) and hi > lo ->
        {:ok, {lo, hi}}

      _ ->
        {:error, :no_zone}
    end
  end

  defp place(opts) do
    case Map.get(opts, "place") do
      nil -> {:ok, "home"}
      place -> if Gear.place?(place), do: {:ok, place}, else: {:error, {:bad_place, place}}
    end
  end

  defp title(session, minutes) do
    case session["label"] do
      label when is_binary(label) -> "#{label} — #{minutes} mins"
      _ -> "Today — #{minutes} mins"
    end
  end
end
