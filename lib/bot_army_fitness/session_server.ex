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

  alias BotArmyFitness.Session

  @registry BotArmyFitness.SessionRegistry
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

    {:ok, %{session: session, logged: nil}}
  end

  @impl true
  def handle_call(:id, _from, state), do: {:reply, state.session.id, state}

  def handle_call({:state, bpm, now}, _from, state) do
    state = tick(state, bpm, now)

    {:reply,
     {:ok,
      %{
        snapshot: Session.snapshot(state.session, now, bpm),
        finished: state.logged
      }}, state}
  end

  def handle_call(:finish, _from, state) do
    {summary, state} = close(state)
    {:reply, {:ok, summary}, state}
  end

  @impl true
  def handle_cast({:beat, bpm, now}, state) do
    {:noreply, tick(state, bpm, now)}
  end

  defp tick(%{logged: logged} = state, _bpm, _now) when logged != nil, do: state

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
    summary = Session.summary(session, at)

    summary =
      case log_workout(session, summary) do
        {:ok, workout_id} ->
          summary
          |> Map.put("workout_id", workout_id)
          |> Map.merge(run(session))

        {:error, message} ->
          Logger.warning("Fitness session #{session.id} did not write its workout: #{message}")
          Map.put(summary, "workout_id", nil)
      end

    {summary, %{state | logged: summary, session: session}}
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
      "score" => summary["score"] || 0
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
  defp run(session) do
    tenant_id = session.tenant_id || default_tenant()
    today = BotArmyFitness.HouseholdDay.today()

    case store().list(tenant_id) do
      {:ok, workouts} ->
        dates = Enum.map(workouts, & &1["date"])

        %{
          "streak" => Session.current_run(dates, today),
          "best" => Session.longest_run(dates),
          "sessions" => length(workouts)
        }

      {:error, _} ->
        %{}
    end
  rescue
    _ -> %{}
  end

  defp store,
    do: Application.get_env(:bot_army_fitness, :workout_store, BotArmyFitness.WorkoutStore)

  defp default_tenant, do: BotArmyLibraryCore.Tenant.default_tenant_id()
  defp default_user, do: BotArmyLibraryCore.Tenant.default_user_id()
end
