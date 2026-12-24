defmodule BotArmyFitness.SessionProposal do
  @moduledoc """
  What to start, when the caller did not say.

  A surface that offers START should not also have to invent the length and the window.
  The TRAIN card carries `{"minutes": 10}` and nothing else, so a door that insists on a
  `zone` turns the one action on the screen into a dead key. This module fills in what is
  missing, and says where each number came from:

    1. what the caller asked for                     -> `"given"`
    2. the plan the last workout actually ran         -> `"last_plan"`
    3. the band the last session's beats sat in       -> `"observed"`
    4. a starting default, stated as one              -> `"default"`

  Every answer carries its source. A window taken from the last session's beats is what
  you *did*, not what you *should* do; a surface that shows it without saying so is
  telling a lie with a number. That is why `"observed"` is a different word from
  `"last_plan"` even though both can produce the same two integers.

  Nothing here raises or refuses. A store that cannot be read is a reason to fall through
  to the next source, not to leave a person standing on the START screen: the proposal is
  a suggestion, and a suggestion that cannot be computed is still better than a wall. What
  must *not* happen is a silent fall-through -- `provenance/1` keeps the reason so the
  surface can say "no history yet" instead of pretending the default was your idea.
  """

  require Logger

  @default_minutes 10
  # A working aerobic band, not a prescription and not read from a user's age: this bot has
  # no heart-rate-maximum estimate, and inventing one from a birthday would look more
  # scientific than the numbers it is standing in for.
  @default_zone %{"lo" => 110, "hi" => 140}
  # A band taken from what happened is widened, because a window equal to the exact edges
  # you last sat at is a target nobody can miss and nobody can aim at.
  @observe_margin 5
  @min_band 15

  @doc """
  Fill `minutes` and `zone` into a start request, and report where each came from.

  Returns `{:ok, params, provenance}`. `params` is the request the session model can run;
  `provenance` is what a surface needs to say out loud:

      %{"minutes" => "last_plan", "zone" => "observed", "steps" => "default",
        "last" => %{"date" => "2026-12-22", "title" => "EMOM 1", "minutes" => 1,
                    "zone_s" => 60, "score" => 100},
        "observed" => %{"min" => 68, "max" => 77}}

  A key is **absent** when that store was never asked, and `nil` when it was asked and had
  nothing: "no history yet" and "nobody looked" are different facts, and a surface that
  shows `last: null` for a request that never read the log is inventing a silence.
  """
  def fill(params, opts \\ []) when is_map(params) do
    # Read lazily, and in this order: a caller that said what it wanted does not make this
    # node touch a database, and a plan that supplies the window saves the beat query.
    # `a`/`b` count as part of the plan, so a card that sends only minutes and a window
    # still gets the movements it does not carry.
    asked_last? = needs?(params, ["minutes", "zone", "a", "b"])
    last = if asked_last?, do: last_plan(opts)
    plan_zone = plan_zone(last)
    asked_beats? = needs?(params, ["zone"]) and is_nil(plan_zone)
    observed = if asked_beats?, do: observed_band(opts)

    {minutes, minutes_from} =
      cond do
        given?(params, "minutes") -> {Map.get(params, "minutes"), "given"}
        is_integer(minutes = plan_minutes(last)) -> {minutes, "last_plan"}
        true -> {@default_minutes, "default"}
      end

    {zone, zone_from} =
      cond do
        # Handed through untouched: an inverted window is the model's refusal to make, and
        # a proposal that quietly replaced it would start a session nobody asked for.
        given?(params, "zone") -> {Map.get(params, "zone"), "given"}
        not is_nil(plan_zone) -> {plan_zone, "last_plan"}
        zone = observed_zone(observed) -> {zone, "observed"}
        true -> {@default_zone, "default"}
      end

    # The movements are part of the plan too: a repeat that kept the window and dropped the
    # two exercises would leave the card saying "EMOM 1" and nothing to do in it. Never
    # invented, though -- there is no default movement, because the bot does not know what
    # your body is for.
    # The routine first, because the two movements are the *alternative* to one: a plan
    # written in blocks does not also alternate two of them, and a card that showed both
    # would be offering a person two different workouts under one name.
    {params, steps_from} = steps(params, opts, minutes, zone, movements_given?(params))

    {params, movements_from} = movements(params, last)

    {:ok,
     params
     |> Map.put("minutes", minutes)
     |> Map.put("zone", zone),
     %{
       "minutes_source" => minutes_from,
       "zone_source" => zone_from,
       "movements_source" => movements_from
     }
     |> maybe_report("steps_source", not is_nil(steps_from), steps_from)
     |> maybe_report("last", asked_last?, public_last(last))
     |> maybe_report("observed", asked_beats?, observed)}
  end

  defp maybe_report(provenance, _key, false, _value), do: provenance
  defp maybe_report(provenance, key, true, value), do: Map.put(provenance, key, value)

  # A routine answers the movements in its own blocks, so nothing is added here: an EMOM's
  # two movements beside a twelve-block cycle would be two plans in one answer.
  defp movements(params, last) do
    cond do
      is_list(params["steps"]) ->
        {params, nil}

      movements_given?(params) ->
        {params, "given"}

      true ->
        inherited(params, last)
    end
  end

  defp inherited(params, last) do
    plan = if is_map(last), do: last["plan"] || %{}, else: %{}

    if is_binary(plan["a"]) or is_binary(plan["b"]) do
      {params |> maybe_put("a", plan["a"]) |> maybe_put("b", plan["b"]), "last_plan"}
    else
      {params, nil}
    end
  end

  defp movements_given?(params), do: given?(params, "a") or given?(params, "b")

  defp maybe_put(params, _key, value) when not is_binary(value), do: params
  defp maybe_put(params, key, value), do: Map.put_new(params, key, value)

  defp needs?(params, keys), do: Enum.any?(keys, &(not given?(params, &1)))

  defp given?(params, key) do
    case Map.fetch(params, key) do
      {:ok, nil} -> false
      {:ok, _} -> true
      :error -> false
    end
  end

  # ----------------------------------------------------------------------------
  # the plan: the coach's session, written as a clock
  # ----------------------------------------------------------------------------

  # A routine the caller wrote is passed through untouched: validating it is the session
  # model's refusal to make, and a proposal that quietly replaced it would start a session
  # nobody asked for.
  defp steps(params, opts, minutes, zone, emom?) do
    cond do
      is_list(params["steps"]) ->
        {params, "given"}

      # Two movements named is an EMOM, and an EMOM is the whole plan: alternating them is
      # what the session does. Building a phased routine over the top would replace the
      # workout the caller wrote with one this module made up.
      emom? ->
        {params, nil}

      true ->
        build_steps(params, opts, minutes, zone)
    end
  end

  defp build_steps(params, opts, minutes, zone) do
    place = params["place"]
    tenant = Keyword.get(opts, :tenant_id)

    with true <- is_binary(tenant) or :no_tenant,
         {:ok, session} <- today(tenant, place, opts),
         {:ok, plan} <-
           BotArmyFitness.TimedPlan.build(session, %{
             "minutes" => minutes,
             "zone" => zone,
             "place" => place,
             "available" => session["available"]
           }) do
      {params
       |> Map.put("steps", plan["steps"])
       |> Map.put("place", plan["place"])
       |> Map.put("title", plan["title"]), "default"}
    else
      # No plan is not a refusal: the session still has its two movements and its clock,
      # which is every session that existed before the plan did. The reason is logged,
      # because a plan that stopped being built is a fact about today.
      other ->
        Logger.info(
          "Session proposal: no timed plan (#{inspect(other)}); starting the clock alone"
        )

        {params, nil}
    end
  end

  defp today(tenant, place, opts) do
    case Keyword.get(opts, :coach_session) do
      %{} = session -> {:ok, session}
      nil -> BotArmyFitness.Handlers.CoachTodayHandler.session(tenant, household_today(), place)
    end
  end

  defp household_today, do: BotArmyFitness.HouseholdDay.today()

  # ----------------------------------------------------------------------------
  # where each number comes from
  # ----------------------------------------------------------------------------

  defp plan_minutes(%{"plan" => plan}) when is_map(plan) do
    case plan["minutes"] do
      n when is_integer(n) and n > 0 -> n
      _ -> nil
    end
  end

  defp plan_minutes(_last), do: nil

  defp plan_zone(%{"plan" => plan}) when is_map(plan) do
    case plan["zone"] do
      %{"lo" => lo, "hi" => hi} when is_number(lo) and is_number(hi) and hi > lo ->
        %{"lo" => lo, "hi" => hi}

      _ ->
        nil
    end
  end

  defp plan_zone(_last), do: nil

  # A minute of beats barely moves, so a band taken from one is widened to something a
  # person can aim at -- never narrowed, which would make last time a ceiling.
  defp observed_zone(%{"min" => lo, "max" => hi}) when is_integer(lo) and is_integer(hi) do
    mid = div(lo + hi, 2)
    wide = band(lo, hi, @observe_margin)

    if wide["hi"] - wide["lo"] >= @min_band do
      wide
    else
      lo = mid - div(@min_band, 2)
      %{"lo" => lo, "hi" => lo + @min_band}
    end
  end

  defp observed_zone(_observed), do: nil

  defp band(lo, hi, margin), do: %{"lo" => max(40, lo - margin), "hi" => min(200, hi + margin)}

  # ----------------------------------------------------------------------------
  # the two stores, read only when a number is actually missing
  # ----------------------------------------------------------------------------

  defp last_plan(opts) do
    case Keyword.get(opts, :last_plan) do
      %{} = plan -> %{"plan" => plan, "date" => nil}
      nil -> read_last_plan(opts)
    end
  end

  defp read_last_plan(opts) do
    store = Keyword.get(opts, :workout_store, BotArmyFitness.WorkoutStore)
    tenant = Keyword.get(opts, :tenant_id)

    if is_binary(tenant) do
      case store.list(tenant) do
        {:ok, workouts} -> newest_with_plan(workouts)
        {:error, reason} -> unavailable(:workouts, reason)
      end
    end
  rescue
    e -> unavailable(:workouts, Exception.message(e))
  end

  # Sorted by when it was written rather than by `date`, because several sessions can share
  # a day and the one that ran is the one with the later row.
  defp newest_with_plan(workouts) do
    workouts
    |> Enum.filter(fn w -> is_map(w["plan"]) and map_size(w["plan"]) > 0 end)
    |> Enum.sort_by(&(&1["created_at"] || ""), :desc)
    |> List.first()
  end

  defp observed_band(opts) do
    case Keyword.get(opts, :observed) do
      %{} = band -> band
      nil -> read_observed(opts)
    end
  end

  defp read_observed(opts) do
    store = Keyword.get(opts, :hr_store, BotArmyFitness.HrStore.impl())

    with {:ok, session_id} when is_binary(session_id) <- store.latest_session(),
         {:ok, %{"bpm" => %{"min" => lo, "max" => hi}}} when is_integer(lo) and is_integer(hi) <-
           store.series(session_id) do
      %{"min" => lo, "max" => hi}
    else
      {:ok, nil} -> nil
      {:error, reason} -> unavailable(:beats, reason)
      _ -> nil
    end
  rescue
    e -> unavailable(:beats, Exception.message(e))
  end

  # A fall-through that cannot be explained is indistinguishable from a default nobody
  # chose. One line, once per read, at a level a human reads.
  defp unavailable(what, reason) do
    Logger.warning("Session proposal: cannot read #{what} (#{inspect(reason)}); using defaults")
    nil
  end

  # ----------------------------------------------------------------------------
  # what the caller said, in the shapes a JSON body arrives in
  # ----------------------------------------------------------------------------

  # Only the facts a surface can show without lying about where they came from.
  defp public_last(nil), do: nil

  defp public_last(row) do
    %{
      "date" => row["date"],
      "title" => row["title"],
      "minutes" => row["duration_minutes"],
      "zone_s" => row["zone_seconds"],
      "score" => row["score"]
    }
  end
end
