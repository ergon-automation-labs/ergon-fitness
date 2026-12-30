defmodule BotArmyFitness.SessionServer do
  @moduledoc """
  One process per live session, so a beat and a clock read never queue behind a workout
  query.

  The model lives in `BotArmyFitness.Session`; this module holds the two effects a session
  has -- it writes the workout when the clock runs out, and it derives the run from the
  log it just wrote. Everything else is the pure module's answer.

  A session ends **by the clock**. The first read or beat after the plan is over logs the
  workout and reports the summary, so a client that walked away still gets its session
  written; `finish/1` is only for leaving early.
  """

  use GenServer
  require Logger

  alias BotArmyFitness.HrStore
  alias BotArmyFitness.Session

  @registry BotArmyFitness.SessionRegistry

  # How long a beat stays worth repeating to a caller that asked without one. The strap
  # notifies once a second, so a beat older than a handful of intervals means the strap is
  # off or out of range; answering with it would draw a heart rate nobody is producing.
  @beat_fresh_ms 10_000
  @sleep_timeout_ms 20 * 60 * 1000
  @supervisor BotArmyFitness.SessionSupervisor

  # API

  @doc "Open a session. Returns its id and the params it was built from."
  def start_session(params) do
    case Session.new(params) do
      {:ok, session} ->
        case DynamicSupervisor.start_child(@supervisor, {__MODULE__, session}) do
          {:ok, _pid} -> {:ok, session.id, session}
          {:error, reason} -> {:error, "could not open the session: #{inspect(reason)}"}
        end

      {:error, message} ->
        {:error, message}
    end
  end

  @doc """
  Take one reading and answer with the state.

  The body of the answer is `%{snapshot: map, finished: nil | summary}`: `finished` is
  set exactly once, by whichever call first finds the clock past the plan.
  """
  def state(id, bpm, now \\ nil),
    do: call(id, {:state, bpm, now || Session.now_ms()})

  @doc "Leave early. The clock is the usual door; this one is for a session you ended."
  def finish(id), do: call(id, :finish)

  def mark(id, label), do: call(id, {:mark, label})

  def pause(id), do: call(id, :pause)

  def toggle_cannabis(id), do: call(id, :toggle_cannabis)

  def telemetry_status(id), do: call(id, :telemetry_status)

  # A session that clocked out is *gone*, and a client asking about it must get a word,
  # not an exit: an exit in a lens's tick loop is a page that stops painting.
  defp call(id, message) do
    GenServer.call(via(id), message)
  catch
    :exit, _ -> {:error, :not_found}
  end

  @doc """
  Tell every session on this node about one beat.

  `ops.g2.heart` is subscribed by the bridge too, and both nodes run this bot: a beat
  carries no session id, so the node that does not hold the session simply has nothing
  to credit. Casts, because a strap's beat is not worth a round trip.
  """
  def beat_all(bpm) when is_number(bpm) do
    @supervisor
    |> DynamicSupervisor.which_children()
    |> Enum.each(fn
      {_, pid, _, _} when is_pid(pid) -> GenServer.cast(pid, {:beat, bpm, Session.now_ms()})
      _ -> :ok
    end)

    :ok
  end

  def beat_all(_), do: :ok

  @doc "The ids of the sessions this node is holding. For a status line, not a decision."
  def ids do
    @supervisor
    |> DynamicSupervisor.which_children()
    |> Enum.flat_map(fn
      {_, pid, _, _} when is_pid(pid) -> [pid]
      _ -> []
    end)
    |> Enum.flat_map(fn pid ->
      try do
        [GenServer.call(pid, :id, 1_000)]
      catch
        _, _ -> []
      end
    end)
  end

  @doc """
  The telemetry sessions still running. A closed session's process stays to repeat its
  summary, so being held is not the same as being open.
  """
  def open_telemetry_ids, do: Enum.filter(ids(), &(call(&1, :open_type) == "telemetry"))

  defp via(id), do: {:via, Registry, {@registry, id}}

  # Server

  def start_link(session) do
    GenServer.start_link(__MODULE__, session, name: via(session.id))
  end

  @impl true
  def init(session) do
    Logger.info(
      "Fitness session #{session.id} opened: #{session.minutes} min, zone #{session.lo}-#{session.hi}"
    )

    if session.type == "telemetry", do: check_sleep_in(@sleep_timeout_ms)

    {:ok,
     %{
       session: session,
       logged: nil,
       beat_error: nil,
       last_beat: nil,
       markers: [],
       opened_at: Session.now_ms()
     }}
  end

  @impl true
  def handle_call(:id, _from, state), do: {:reply, state.session.id, state}

  def handle_call(:open_type, _from, %{logged: nil} = state),
    do: {:reply, state.session.type, state}

  def handle_call(:open_type, _from, state), do: {:reply, nil, state}

  def handle_call(:telemetry_status, _from, %{logged: nil, session: session} = state) do
    {:reply,
     %{
       paused: session.paused == true,
       cannabis: session.cannabis == true,
       started_at: session.started_at
     }, state}
  end

  def handle_call(:telemetry_status, _from, state), do: {:reply, {:error, :closed}, state}

  def handle_call(:pause, _from, state) do
    new_val = !state.session.paused
    new_session = %{state.session | paused: new_val}
    {:reply, new_val, %{state | session: new_session}}
  end

  def handle_call(:toggle_cannabis, _from, state) do
    new_val = !state.session.cannabis
    new_session = %{state.session | cannabis: new_val}
    {:reply, new_val, %{state | session: new_session}}
  end

  def handle_call({:mark, _label}, _from, %{logged: logged} = state) when logged != nil,
    do: {:reply, {:error, :closed}, state}

  def handle_call({:mark, label}, _from, state) do
    now = Session.now_ms()
    marker = %{label: label, at: now}
    Logger.info("[SessionServer] Marker added to #{state.session.id}: #{label} at #{now}")
    {:reply, {:ok, marker}, %{state | markers: [marker | state.markers]}}
  end

  def handle_call({:state, bpm, now}, _from, state) do
    state = tick(state, bpm, now)

    # A caller that asks without a reading still gets the beat this session holds. "No
    # bpm in the question" is not "no bpm in the room": the page and the bot reach the
    # strap by different roads, and the road that was working is the one the bot already
    # walked. Only a fresh beat is used -- an old number would be a memory wearing the
    # present tense, which is worse than saying nothing.
    answered = bpm || fresh_beat(state, now)

    {:reply,
     {:ok,
      %{
        snapshot: Session.snapshot(state.session, now, answered),
        finished: state.logged
      }}, state}
  end

  def handle_call(:finish, _from, state) do
    {summary, state} = close(state)
    {:reply, {:ok, summary}, state}
  end

  @impl true
  def handle_cast({:beat, bpm, now}, state) do
    state = state |> keep(bpm, now) |> tick(bpm, now)

    {:noreply, %{state | last_beat: %{bpm: bpm, at: now}}}
  end

  defp fresh_beat(%{last_beat: %{bpm: bpm, at: at}}, now)
       when is_number(bpm) and is_number(at) and now - at <= @beat_fresh_ms,
       do: bpm

  defp fresh_beat(_state, _now), do: nil

  @impl true
  def handle_info(:check_sleep, %{logged: logged} = state) when logged != nil,
    do: {:noreply, state}

  # Silence is counted from the last beat, or from the opening when no beat ever came: a
  # strap that was never on is the quietest session there is, and it must close too.
  def handle_info(:check_sleep, state) do
    heard = if state.last_beat, do: state.last_beat.at, else: state.opened_at
    left = heard + @sleep_timeout_ms - Session.now_ms()

    if left <= 0 do
      Logger.info("[SessionServer] Telemetry session #{state.session.id} closed: no heartbeat")
      {_summary, state} = close(state)
      {:noreply, state}
    else
      check_sleep_in(left)
      {:noreply, state}
    end
  end

  defp check_sleep_in(ms),
    do: Process.send_after(self(), :check_sleep, min(ms, @sleep_timeout_ms))

  # A beat is kept; a poll is not. `fitness.session.state` also carries a bpm, and appending
  # from there would keep a beat for every look the lens took -- an extra row every few
  # seconds and a `zone_seconds` inflated by however often a page happened to refresh. The
  # strap notifies once a second whether or not anybody is looking, so only the beat door
  # writes: "the wearer is the sensor, and a poll is only a look at it".
  defp keep(%{logged: logged} = state, _bpm, _now) when logged != nil, do: state

  defp keep(state, bpm, now) do
    case HrStore.beat(state.session.id, tenant(state), bpm,
           at: DateTime.from_unix!(now, :millisecond)
         ) do
      {:ok, beat} -> kept(state, HrStore.impl().append(beat))
      {:error, why} -> beat_error(state, why)
    end
  end

  defp kept(state, :ok), do: state
  defp kept(state, {:error, :not_running}), do: state
  defp kept(state, {:error, why}), do: beat_error(state, why)

  # Warn on the first failure of a session and then hold the reason without repeating it.
  # A beat arrives once a second; a warning a second would bury the log that is the only
  # place this failure can be seen. The failure itself is not fatal -- the workout is the
  # claim and the beats are the evidence -- so the session goes on and `zone_seconds/3`
  # answers from memory; what must not happen is that nobody finds out.
  defp beat_error(%{beat_error: nil} = state, why) do
    Logger.warning(
      "Fitness session #{state.session.id}: beats are not being kept (#{inspect(why)})"
    )

    %{state | beat_error: why}
  end

  defp beat_error(state, why), do: %{state | beat_error: why}

  # The beats' tenant, resolved the same way the workout's is: a session opened without one
  # still files its evidence under the default tenant rather than under no tenant at all,
  # which is a row the `(tenant_id, at)` index can never answer for.
  defp tenant(state), do: state.session.tenant_id || default_tenant()

  defp tick(%{logged: logged} = state, _bpm, _now) when logged != nil, do: state

  defp tick(%{session: %{paused: true}} = state, _bpm, _now), do: state

  defp tick(state, bpm, now) do
    session = Session.beat(state.session, bpm, now)

    if Session.done?(session, now) do
      {_summary, state} = close(%{state | session: session})
      state
    else
      %{state | session: session}
    end
  end

  # Write the workout once, read the run back from the log, and keep the answer so a
  # second caller gets the same one rather than a second row.
  defp close(%{logged: logged} = state) when logged != nil, do: {logged, state}

  defp close(state) do
    session = state.session
    at = min(Session.now_ms(), session.started_at + session.minutes * 60_000)

    summary =
      session
      |> Session.summary(at)
      |> measured(session)

    # Log markers to the system logger so we can analyze the session later.
    if state.markers != [] do
      markers_log =
        state.markers
        |> Enum.reverse()
        |> Enum.map_join(", ", fn m -> "#{m.at}: #{m.label}" end)

      Logger.info("[SessionServer] Session #{session.id} markers: #{markers_log}")
    end

    # Telemetry sessions are for telemetry, not for the workout log.
    if session.type == "telemetry" do
      {summary, %{state | logged: summary, session: session}}
    else
      summary =
        case log_workout(session, summary) do
          {:ok, workout_id} ->
            attach(session, workout_id)

            log = history(session)

            summary
            |> Map.put("workout_id", workout_id)
            |> Map.merge(run(log))
            |> Map.merge(compare(log, session, summary, workout_id))

          {:error, message} ->
            Logger.warning("Fitness session #{session.id} did not write its workout: #{message}")
            Map.put(summary, "workout_id", nil)
        end

      {summary, %{state | logged: summary, session: session}}
    end
  end

  # The seconds at target, from the beats when there are any. The summary's own count comes
  # from the polls that landed inside the window, which is a measurement of the page's
  # refresh rate, not of the workout. Where the two disagree, the disagreement is said out
  # loud once: a number that quietly changes its meaning is worse than a wrong one.
  defp measured(summary, %{steps: steps} = _session) when is_list(steps) do
    # A phased plan counts only its work steps, and the beats' own interval count is the
    # whole session -- warm-up and cool-down included. Substituting it would put the
    # warm-up back into a number that was deliberately taken out of it, so the polled
    # count stands and the beats are not consulted.
    summary
  end

  defp measured(summary, session) do
    polled = summary["zone_s"] || 0

    case HrStore.impl().zone_seconds(session.id, session.lo, session.hi) do
      {:ok, seconds} when seconds > 0 ->
        if abs(seconds - polled) > 5 do
          Logger.info(
            "Fitness session #{session.id}: #{seconds}s at target from the beats' intervals, " <>
              "#{polled}s from the polls"
          )
        end

        Map.put(summary, "zone_s", seconds)

      _ ->
        summary
    end
  end

  # Name the beats by the workout they became, once there is a workout to name them after.
  defp attach(session, workout_id) do
    case HrStore.impl().attach_workout(session.id, workout_id) do
      {:ok, 0} ->
        :ok

      {:ok, n} ->
        Logger.info("Fitness session #{session.id}: #{n} beats named to #{workout_id}")

      {:error, :not_running} ->
        :ok

      {:error, why} ->
        Logger.debug("Fitness session #{session.id}: beats not named (#{inspect(why)})")
    end
  end

  defp log_workout(session, summary) do
    payload = %{
      "tenant_id" => session.tenant_id || default_tenant(),
      "user_id" => session.user_id || default_user(),
      "title" => summary["title"],
      "exercise_type" => "hiit",
      "duration_minutes" => session.minutes,
      "intensity" => "intense",
      "date" => session.date || Date.to_iso8601(BotArmyFitness.HouseholdDay.today()),
      # The two things this session measured that no other writer can. In the title they
      # were prose; as columns they are the number a next surface can sum.
      "zone_seconds" => summary["zone_s"] || 0,
      "score" => summary["score"] || 0,
      # The window this was counted against and the blocks it ran. Without them the row
      # says "60 seconds at target" and nobody -- not the next session, not a surface --
      # can ask "same as last time?" without inventing what "same" meant.
      "plan" => Session.plan(session)
    }

    case store().create(payload) do
      {:ok, workout} -> {:ok, workout["id"]}
      {:error, reason} -> {:error, inspect(reason)}
    end
  rescue
    # A log that cannot be written must not stop the session from reporting what it did.
    e -> {:error, Exception.message(e)}
  end

  # The run is read back from the log -- never incremented here. A counter we add to
  # ourselves is exactly the thing that disagrees with a session logged from Discord.
  #
  # One read serves both answers: the streak and "how did that compare" are two questions
  # about the same rows, and a second query could answer the second one about a log that
  # has moved on.
  defp history(session) do
    tenant_id = session.tenant_id || default_tenant()

    case store().list(tenant_id) do
      {:ok, workouts} -> workouts
      {:error, _} -> nil
    end
  rescue
    _ -> nil
  end

  defp run(nil), do: %{}

  defp run(workouts) do
    dates = Enum.map(workouts, & &1["date"])

    %{
      "streak" => Session.current_run(dates, BotArmyFitness.HouseholdDay.today()),
      "best" => Session.longest_run(dates),
      "sessions" => length(workouts)
    }
  end

  # "How did that compare?" is the question the next session answers by existing. The
  # comparison is like for like only: the same length, and -- when both rows kept a plan --
  # the same window. Anything looser would compare a 10-minute EMOM to a 30-minute walk and
  # call the difference progress.
  defp compare(_workouts, _session, _summary, nil), do: %{}

  defp compare(workouts, session, summary, workout_id) do
    case previous(workouts || [], session, workout_id) do
      nil ->
        %{}

      prev ->
        %{
          "compare" => %{
            "date" => prev["date"],
            "score" => prev["score"],
            "zone_s" => prev["zone_seconds"],
            "score_delta" => (summary["score"] || 0) - (prev["score"] || 0),
            "zone_s_delta" => (summary["zone_s"] || 0) - (prev["zone_seconds"] || 0)
          }
        }
    end
  end

  defp previous(workouts, session, workout_id) do
    workouts
    |> Enum.reject(&(&1["id"] == workout_id))
    |> Enum.filter(fn row ->
      row["duration_minutes"] == session.minutes and same_window?(row["plan"], session)
    end)
    |> Enum.sort_by(&(&1["created_at"] || ""), :desc)
    |> List.first()
  end

  defp same_window?(%{"zone" => %{"lo" => lo, "hi" => hi}}, session),
    do: lo == session.lo and hi == session.hi

  # A row with no plan cannot be shown to have run the same window, and guessing that it
  # did is how a comparison becomes a compliment.
  defp same_window?(_plan, _session), do: false

  defp store,
    do: Application.get_env(:bot_army_fitness, :workout_store, BotArmyFitness.WorkoutStore)

  defp default_tenant, do: BotArmyLibraryCore.Tenant.default_tenant_id()
  defp default_user, do: BotArmyLibraryCore.Tenant.default_user_id()
end
