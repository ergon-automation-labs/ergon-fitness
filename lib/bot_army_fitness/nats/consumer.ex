defmodule BotArmyFitness.NATS.Consumer do
  @moduledoc """
  NATS message consumer for the Fitness bot.

  Subscribes to NATS subjects matching Fitness message patterns:
  - `fitness.workout.*` - Workout-related events
  - `fitness.goal.*` - Fitness goal events

  Messages are decoded using BotArmyLibraryCore.NATS.Decoder and routed to
  appropriate handlers based on the event type.

  ## Features

  - Automatic subscription to Fitness topics
  - Message decoding and validation
  - Event-based routing to handlers
  - Graceful error handling and recovery
  - Comprehensive logging

  ## Connection Management

  The consumer maintains a persistent NATS connection. If the connection
  is lost, it will attempt to reconnect with exponential backoff.
  """

  use GenServer
  require Logger

  @version Mix.Project.config()[:version]
  @registry_heartbeat_ms 20_000

  # Both air and mini run this bot. Without a queue group each node processed
  # every fitness message, so every event landed twice (two workouts from one
  # log, two plan generations, two replies racing back to one requester). A
  # shared group makes the two nodes one logical subscriber: NATS delivers each
  # message to exactly one of them, and either can answer. This is the same
  # mechanism `BotArmyLibraryRuntime.Registry` and `…Intent.VetoListener` use.
  @queue_group "fitness_bot"

  # One reading, for anything that can publish it: {"bpm": 148}.
  @heart_subject "ops.g2.heart"

  @subjects [
    %{subject: "fitness.workout.log", type: :request_reply, description: "Log workout"},
    %{subject: "fitness.workout.list", type: :request_reply, description: "List recent workouts"},
    %{
      subject: "fitness.workout.options",
      type: :request_reply,
      description: "The activities and intensities a picker may offer"
    },
    %{subject: "fitness.goal.set", type: :subscribe, description: "Set fitness goal"},
    %{subject: "fitness.goal.update", type: :subscribe, description: "Update fitness goal"},
    %{subject: "fitness.goal.progress", type: :subscribe, description: "Report goal progress"},
    %{
      subject: "fitness.workout.plan.request",
      type: :request_reply,
      description: "Request workout plan"
    },
    %{
      subject: "fitness.chat",
      type: :request_reply,
      description: "Conversational chat with fitness persona"
    },
    %{
      subject: "fitness.workout.today",
      type: :request_reply,
      description: "Get today's workout plan"
    },
    %{
      subject: "fitness.exercises.list_by_equipment",
      type: :request_reply,
      description: "List personal exercises by equipment type"
    },
    %{
      subject: "fitness.exercises.save",
      type: :request_reply,
      description: "Save custom exercise to personal library"
    },
    %{
      subject: "fitness.set.log",
      type: :request_reply,
      description: "Log set and update comfort level"
    },
    %{
      subject: "fitness.set.record",
      type: :request_reply,
      description: "Record one set of a home-gym movement (load and reps)"
    },
    %{
      subject: "fitness.set.list",
      type: :request_reply,
      description: "List recorded home-gym sets, newest first"
    },
    %{
      subject: "fitness.set.delete",
      type: :request_reply,
      description: "Take back one recorded set (soft delete; a press with a way back)"
    },
    %{
      subject: "fitness.gear.setup",
      type: :request_reply,
      description: "Record where the cable machine stands: floor or wall"
    },
    %{
      subject: "fitness.gear.equipment",
      type: :request_reply,
      description:
        "Check off what is around right now (equipment values); the today page narrows to it"
    },
    %{
      subject: "fitness.graph.series",
      type: :request_reply,
      description: "Every graph this bot can draw from her log, with the points behind each one"
    },
    %{
      subject: "fitness.coach.today",
      type: :request_reply,
      description: "Today's session in the push/pull rotation, with her own next numbers"
    },
    %{
      subject: "fitness.coach.last",
      type: :request_reply,
      description: "The movements of her most recent training day, for doing the session again"
    },
    %{
      subject: "fitness.coach.chat",
      type: :request_reply,
      description: "Ask the coach a question, grounded in the catalog, the method and her log"
    },
    %{
      subject: "fitness.cardio.log",
      type: :request_reply,
      description: "Log cardio session and track streak"
    },
    %{
      subject: "fitness.session.start",
      type: :request_reply,
      description: "Open a live session: a window, a clock, and the score that follows them"
    },
    %{
      subject: "fitness.session.state",
      type: :request_reply,
      description: "Take one reading and answer with the round, the verdict and the score"
    },
    %{
      subject: "fitness.session.finish",
      type: :request_reply,
      description: "Leave a session early; the clock is what normally ends one"
    },
    %{
      subject: "fitness.session.mark",
      type: :request_reply,
      description: "Add a marker to a live session"
    },
    %{
      subject: "fitness.telemetry.toggle",
      type: :request_reply,
      description: "Toggle telemetry telemetry session"
    },
    %{
      subject: "fitness.telemetry.status",
      type: :request_reply,
      description: "Whether a telemetry session is open: status ON/OFF, paused, soma"
    },
    %{
      subject: "fitness.telemetry.pause",
      type: :request_reply,
      description: "Pause/Resume telemetry telemetry steering"
    },
    %{
      subject: "fitness.telemetry.logout",
      type: :request_reply,
      description: "Call her stop: the house goes silent and any telemetry session closes"
    },
    %{
      subject: "fitness.telemetry.state",
      type: :request_reply,
      description: "Toggle a state (e.g. cannabis) for a telemetry session"
    },
    %{
      subject: "fitness.telemetry.external",
      type: :subscribe,
      description:
        "A measurement from outside this house (Google Health), published by the bridge's 6h poll"
    },
    %{
      subject: "fitness.hr.series",
      type: :request_reply,
      description:
        "The beats one session kept, on the time-series cluster: how many, how long the strap reported, and the range"
    },
    %{
      subject: "fitness.hr.graph",
      type: :request_reply,
      description:
        "One session's heart rate as a curve: an average per bucket, with the strap's dropouts left as breaks"
    },
    %{
      subject: "fitness.heart.keep",
      type: :request_reply,
      description:
        "Whether her heart rate is kept all day, and the switch: a pause survives a restart, and a live session still scores"
    },
    %{
      subject: "fitness.heart.day",
      type: :request_reply,
      description:
        "One day of the all-day heart rate: minute averages, coverage, a resting estimate, and RMSSD where the strap gave RR"
    },
    %{
      subject: "fitness.heart.forget",
      type: :request_reply,
      description: "Delete an all-day window, both ends required, and answer how many rows went"
    },
    %{
      subject: "fitness.module.list",
      type: :request_reply,
      description:
        "The modules this bot exposes: name, version, request and answer shape, and the capability the registry indexes"
    },
    %{
      subject: "fitness.module.heart_rate",
      type: :request_reply,
      capabilities: ["heart_rate"],
      description:
        "What her heart is doing now: {window_s} -> bpm avg/min/max, beats, expected_beats, last_beat_at, stale"
    },
    %{
      subject: "fitness.heart.backfill",
      type: :request_reply,
      description:
        "The beats a phone kept while it was out of range: same rows and same idempotency as the live beat, and an ok only after the rows are committed"
    },
    %{
      subject: "fitness.ring.sync",
      type: :request_reply,
      description:
        "What her ring said since the last sync: spot readings and hourly ranges, kept apart from the strap's beats, with an ok only after the rows are committed"
    },
    %{
      subject: "fitness.ring.day",
      type: :request_reply,
      description:
        "One day of the ring: each reading with the time it was measured, each hour's average and range, and the newest battery level"
    },
    %{
      subject: "fitness.lens.greeting",
      type: :request_reply,
      description:
        "Whether the glasses have greeted her today, and the day they last did - the welcome is owed once a day, and the log of it is the bot's"
    },
    %{
      subject: "fitness.lens.greeted",
      type: :request_reply,
      description: "Record that the glasses said good morning, and on which pane build"
    },
    %{
      subject: "fitness.lens.ungreeted",
      type: :request_reply,
      description:
        "Take today's greeting back so the next look is greeted again (the operator's re-arm, not a lens gesture)"
    },
    %{
      subject: "fitness.workout.plan.generate",
      type: :subscribe,
      description: "Generate today's workout plan via LLM"
    },
    %{
      subject: "events.llm.response.parsed",
      type: :subscribe,
      description: "LLM response parsed"
    },
    %{
      subject: "events.llm.job.completed",
      type: :subscribe,
      description:
        "the llm bot rings when a backgrounded chat job ends; the words are fetched by id, never carried here"
    },
    %{
      subject: "bot_army.fitness.intent.suggest_workout",
      type: :subscribe,
      description: "Intent: suggest workout"
    },
    %{
      subject: "discord.check_in.response",
      type: :subscribe,
      description: "Discord check-in response (done/defer)"
    },
    %{
      subject: "gossip.tavern.narrated",
      type: :subscribe,
      description: "Tavern gossip reactions"
    }
  ]

  # API

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  # Callbacks

  @impl true
  def init(opts) do
    Logger.info("Starting Fitness NATS consumer")

    state = %{
      subscriptions: [],
      conn: nil,
      opts: opts,
      reconnect_attempt: 0
    }

    {:ok, state, {:continue, :subscribe}}
  end

  @impl true
  def handle_continue(:subscribe, state) do
    case GenServer.call(BotArmyLibraryRuntime.NATS.Connection, :get_connection, 5_000) do
      {:ok, conn} ->
        BotArmyLibraryRuntime.NATS.Connection.subscribe_to_status()
        Logger.info("Connected to NATS, subscribing to fitness topics")

        subscribe_all(fn subject, opts -> Gnat.sub(conn, self(), subject, opts) end)

        # The strap's own subject. Not in the queue group on purpose: a session is opened
        # on one node, so a beat must reach both of them -- the node that does not hold
        # the session simply credits nothing. The bridge subscribes this too, which is
        # why it stays a plain beat and carries no session id.
        Gnat.sub(conn, self(), @heart_subject, [])
        Logger.info("Fitness consumer subscribed to #{@heart_subject} (every node, no group)")

        deployment_status =
          Application.get_env(:bot_army_fitness, :deployment_status, "experimental")

        case register_with_retry("fitness", @subjects, @version, deployment_status, 0) do
          :ok ->
            Process.send_after(self(), :registry_heartbeat, @registry_heartbeat_ms)
            {:noreply, %{state | conn: conn}}

          :error ->
            Logger.warning("Could not register with registry, retrying in 1s")
            Process.send_after(self(), :retry_subscribe, 1_000)
            {:noreply, state}
        end

      {:error, reason} ->
        next_attempt = state.reconnect_attempt + 1

        delay =
          BotArmyLibraryRuntime.NATS.Connection.calculate_backoff(state.reconnect_attempt, 1000)

        Logger.warning(
          "Failed to get NATS connection: #{inspect(reason)}, retrying in #{delay}ms (attempt #{next_attempt})"
        )

        Process.send_after(self(), :retry_subscribe, delay)
        {:noreply, %{state | reconnect_attempt: next_attempt}}
    end
  end

  @impl true
  def handle_info(:retry_subscribe, state) do
    {:noreply, state, {:continue, :subscribe}}
  end

  @impl true
  def handle_info({:msg, %{topic: @heart_subject} = msg}, state) do
    # A beat is not an event envelope: it carries a number and nothing else, and every
    # session on this node wants it. Fire-and-forget, because a strap's reading is worth
    # no reply and a slow reader must not hold up a beat.
    body = decode_plain(msg.body)

    # Two readers, one beat, in this order. The day store is what keeps a Tuesday
    # afternoon; `beat_all/1` is what scores a workout. A beat that arrives during a
    # session therefore lands in both, and a beat that arrives on a couch lands in the
    # first only -- which is the whole point of the all-day keep.
    keep_day(body)

    case body do
      %{"bpm" => bpm} -> BotArmyFitness.SessionServer.beat_all(bpm)
      bpm when is_number(bpm) -> BotArmyFitness.SessionServer.beat_all(bpm)
      _ -> Logger.debug("ops.g2.heart: nothing to credit in #{inspect(body)}")
    end

    {:noreply, state}
  end

  @impl true
  def handle_info({:msg, msg}, state) do
    BotArmyLibraryRuntime.Tracing.with_consumer_span(msg.topic, Map.get(msg, :headers, []), fn ->
      Logger.debug("Received NATS message on subject: #{msg.topic}")

      is_request_reply = request_reply_subject?(msg.topic)

      case dispatch_guarded(msg.topic, fn ->
             case decode_message(msg.body, msg.topic, is_request_reply) do
               {:ok, decoded_message} ->
                 route_message(decoded_message, msg)

               {:error, reason} ->
                 Logger.warning("Failed to decode message from #{msg.topic}: #{inspect(reason)}")
             end
           end) do
        :ok ->
          :ok

        {:crashed, reason} ->
          answer_with_error(msg, reason)
      end
    end)

    {:noreply, state}
  end

  @impl true
  def handle_info(:reconnect, state) do
    Logger.info("Attempting to reconnect to NATS")
    {:noreply, state, {:continue, :subscribe}}
  end

  @impl true
  def handle_info({:nats, :disconnected}, state) do
    next_attempt = state.reconnect_attempt + 1
    delay = BotArmyLibraryRuntime.NATS.Connection.calculate_backoff(state.reconnect_attempt, 1000)

    Logger.warning(
      "Disconnected from NATS, will reconnect in #{delay}ms (attempt #{next_attempt})"
    )

    Process.send_after(self(), :reconnect, delay)
    {:noreply, %{state | conn: nil, subscriptions: [], reconnect_attempt: next_attempt}}
  end

  @impl true
  def handle_info({:nats, :connected}, state) do
    Logger.info("Reconnected to NATS, re-subscribing")
    {:noreply, %{state | reconnect_attempt: 0}, {:continue, :subscribe}}
  end

  @impl true
  def handle_info(:registry_heartbeat, state) do
    if state.subscriptions != [] do
      deployment_status =
        Application.get_env(:bot_army_fitness, :deployment_status, "experimental")

      register_with_retry("fitness", @subjects, @version, deployment_status, 0)
      Process.send_after(self(), :registry_heartbeat, @registry_heartbeat_ms)
    end

    {:noreply, state}
  end

  defp register_with_retry(_bot, _subjects, _version, _status, attempts) when attempts > 3 do
    :error
  end

  defp register_with_retry(bot, subjects, version, status, attempts) do
    BotArmyLibraryRuntime.Registry.register(bot, subjects, version, status)
    :ok
  rescue
    _e ->
      Process.sleep(100 * (attempts + 1))
      register_with_retry(bot, subjects, version, status, attempts + 1)
  end

  # Private functions

  # One handler's raise used to terminate this consumer, and this consumer holds every
  # fitness subscription — so a bad day for one verb took the whole bot off the bus. Catch
  # it here, name it once, and stay alive.
  # The gateway's poll covers the last 24 hours and runs every 6 hours, so the
  # same record arrives four times: a repeat is the normal case, not a fault.
  # It is logged at debug because a log line per duplicate would be a log line
  # about the poller, and one per real measurement is the thing worth reading.
  defp handle_external_health(message) do
    case BotArmyFitness.ExternalHealthStore.record(message) do
      {:ok, :stored} ->
        Logger.info("[Consumer] kept external health: #{inspect(message["metric"])}")
        :ok

      {:ok, :already_stored} ->
        Logger.debug("[Consumer] external health already kept: #{inspect(message["metric"])}")
        :ok

      {:error, reason} ->
        Logger.warning("[Consumer] external health not kept: #{inspect(reason)}")
        {:error, reason}
    end
  end

  defp dispatch_guarded(subject, fun) do
    fun.()
    :ok
  rescue
    error ->
      Logger.error("[Consumer] Handler for #{subject} raised: #{Exception.message(error)}")
      {:crashed, Exception.message(error)}
  catch
    kind, reason ->
      Logger.error("[Consumer] Handler for #{subject} #{kind}: #{inspect(reason)}")
      {:crashed, {kind, reason}}
  end

  # A door that says nothing is indistinguishable from a door that is not there, and the
  # caller waits out its whole budget to learn neither. A crash is an answer.
  defp answer_with_error(msg, reason) do
    with reply_to when is_binary(reply_to) and reply_to != "" <- msg.reply_to,
         {:ok, conn} <-
           GenServer.call(BotArmyLibraryRuntime.NATS.Connection, :get_connection, 5_000) do
      Gnat.pub(
        conn,
        reply_to,
        Jason.encode!(%{
          "ok" => false,
          "error" => "internal_error",
          "subject" => msg.topic,
          "detail" => inspect(reason)
        })
      )
    else
      {:error, reason} ->
        Logger.warning("Could not answer #{msg.topic} with an error: #{inspect(reason)}")

      _no_reply_to ->
        :ok
    end
  rescue
    error ->
      Logger.warning("Could not answer #{msg.topic} with an error: #{Exception.message(error)}")
  end

  @doc """
  Route decoded message to appropriate handler based on event type.
  """
  def route_message(message, nats_msg) do
    event = message["event"]

    case event do
      "fitness.workout.log" ->
        publish_reply(
          nats_msg.reply_to,
          BotArmyFitness.Handlers.WorkoutHandler.handle_log(message)
        )

      "fitness.workout.list" ->
        BotArmyFitness.Handlers.WorkoutHandler.handle_list(message, nats_msg.reply_to)

      "fitness.workout.options" ->
        publish_reply(
          nats_msg.reply_to,
          BotArmyFitness.Handlers.WorkoutHandler.handle_options(message)
        )

      "fitness.goal.set" ->
        BotArmyFitness.Handlers.GoalHandler.handle_set(message)

      "fitness.goal.update" ->
        BotArmyFitness.Handlers.GoalHandler.handle_update(message)

      "fitness.goal.progress" ->
        handle_goal_progress(nats_msg, message)

      "fitness.workout.plan.request" ->
        BotArmyFitness.Handlers.WorkoutPlanHandler.handle_plan_request(message)

      "fitness.chat" ->
        BotArmyFitness.Handlers.ChatHandler.handle_chat(message, nats_msg.reply_to)

      "fitness.workout.today" ->
        response = BotArmyFitness.Handlers.TodayPlanHandler.handle_request(message)

        case GenServer.call(BotArmyLibraryRuntime.NATS.Connection, :get_connection, 5_000) do
          {:ok, conn} ->
            Gnat.pub(conn, nats_msg.reply_to, Jason.encode!(response))

          {:error, reason} ->
            Logger.warning("[TodayPlanHandler] Failed to reply: #{inspect(reason)}")
        end

      "fitness.exercises.list_by_equipment" ->
        response =
          BotArmyFitness.Handlers.PersonalExercisesHandler.handle_list_by_equipment(message)

        case GenServer.call(BotArmyLibraryRuntime.NATS.Connection, :get_connection, 5_000) do
          {:ok, conn} ->
            Gnat.pub(conn, nats_msg.reply_to, Jason.encode!(response))

          {:error, reason} ->
            Logger.warning("[PersonalExercisesHandler] Failed to reply: #{inspect(reason)}")
        end

      "fitness.exercises.save" ->
        response = BotArmyFitness.Handlers.PersonalExercisesHandler.handle_save_exercise(message)

        case GenServer.call(BotArmyLibraryRuntime.NATS.Connection, :get_connection, 5_000) do
          {:ok, conn} ->
            Gnat.pub(conn, nats_msg.reply_to, Jason.encode!(response))

          {:error, reason} ->
            Logger.warning("[PersonalExercisesHandler] Failed to reply: #{inspect(reason)}")
        end

      "fitness.set.log" ->
        response = BotArmyFitness.Handlers.SetLoggerHandler.handle_log_set(message)

        case GenServer.call(BotArmyLibraryRuntime.NATS.Connection, :get_connection, 5_000) do
          {:ok, conn} ->
            Gnat.pub(conn, nats_msg.reply_to, Jason.encode!(response))

          {:error, reason} ->
            Logger.warning("[SetLoggerHandler] Failed to reply: #{inspect(reason)}")
        end

      "fitness.set.record" ->
        publish_reply(
          nats_msg.reply_to,
          BotArmyFitness.Handlers.SetRecordHandler.handle_record(message)
        )

      "fitness.set.list" ->
        publish_reply(
          nats_msg.reply_to,
          BotArmyFitness.Handlers.SetListHandler.handle_list(message)
        )

      "fitness.set.delete" ->
        publish_reply(
          nats_msg.reply_to,
          BotArmyFitness.Handlers.SetDeleteHandler.handle_delete(message)
        )

      "fitness.gear.setup" ->
        publish_reply(
          nats_msg.reply_to,
          BotArmyFitness.Handlers.GearSetupHandler.handle_setup(message)
        )

      "fitness.gear.equipment" ->
        publish_reply(
          nats_msg.reply_to,
          BotArmyFitness.Handlers.GearEquipmentHandler.handle_equipment(message)
        )

      "fitness.graph.series" ->
        publish_reply(
          nats_msg.reply_to,
          BotArmyFitness.Handlers.GraphHandler.handle_graphs(message)
        )

      "fitness.coach.today" ->
        publish_reply(
          nats_msg.reply_to,
          BotArmyFitness.Handlers.CoachTodayHandler.handle_today(message)
        )

      "fitness.coach.last" ->
        publish_reply(
          nats_msg.reply_to,
          BotArmyFitness.Handlers.CoachLastHandler.handle_last(message)
        )

      "fitness.lens.greeting" ->
        publish_reply(
          nats_msg.reply_to,
          BotArmyFitness.Handlers.LensGreetingHandler.handle_greeting(message)
        )

      "fitness.lens.greeted" ->
        publish_reply(
          nats_msg.reply_to,
          BotArmyFitness.Handlers.LensGreetingHandler.handle_greeted(message)
        )

      "fitness.lens.ungreeted" ->
        publish_reply(
          nats_msg.reply_to,
          BotArmyFitness.Handlers.LensGreetingHandler.handle_ungreeted(message)
        )

      "fitness.coach.chat" ->
        # The LLM round trip is seconds long and every fitness subscription rides on this one
        # process, so the wait is spawned rather than blocking the mailbox: today's session and
        # the movement menu must keep answering while somebody's question is with the model.
        # The handler owns its own reply, on every path, so a question is never left waiting.
        spawn(fn ->
          BotArmyFitness.Handlers.CoachChatHandler.handle_chat(message, nats_msg.reply_to)
        end)

      "fitness.cardio.log" ->
        response = BotArmyFitness.Handlers.CardioHandler.handle_log_cardio(message)

        case GenServer.call(BotArmyLibraryRuntime.NATS.Connection, :get_connection, 5_000) do
          {:ok, conn} ->
            Gnat.pub(conn, nats_msg.reply_to, Jason.encode!(response))

          {:error, reason} ->
            Logger.warning("[CardioHandler] Failed to reply: #{inspect(reason)}")
        end

      "fitness.session.start" ->
        publish_reply(
          nats_msg.reply_to,
          BotArmyFitness.Handlers.SessionHandler.handle_start(message)
        )

      "fitness.session.state" ->
        publish_reply(
          nats_msg.reply_to,
          BotArmyFitness.Handlers.SessionHandler.handle_state(message)
        )

      "fitness.session.finish" ->
        publish_reply(
          nats_msg.reply_to,
          BotArmyFitness.Handlers.SessionHandler.handle_finish(message)
        )

      "fitness.session.mark" ->
        publish_reply(
          nats_msg.reply_to,
          BotArmyFitness.Handlers.MarkerHandler.handle_mark(message)
        )

      "fitness.telemetry.toggle" ->
        publish_reply(
          nats_msg.reply_to,
          BotArmyFitness.Handlers.TelemetryHandler.handle_toggle(message)
        )

      "fitness.telemetry.status" ->
        publish_reply(
          nats_msg.reply_to,
          BotArmyFitness.Handlers.TelemetryHandler.handle_status(message)
        )

      "fitness.telemetry.pause" ->
        publish_reply(
          nats_msg.reply_to,
          BotArmyFitness.Handlers.TelemetryHandler.handle_pause(message)
        )

      "fitness.telemetry.logout" ->
        publish_reply(
          nats_msg.reply_to,
          BotArmyFitness.Handlers.TelemetryHandler.handle_logout(message)
        )

      "fitness.telemetry.state" ->
        publish_reply(
          nats_msg.reply_to,
          BotArmyFitness.Handlers.TelemetryHandler.handle_state(message)
        )

      "fitness.telemetry.external" ->
        handle_external_health(message)

      "fitness.hr.series" ->
        publish_reply(
          nats_msg.reply_to,
          BotArmyFitness.Handlers.HrHandler.handle_series(message)
        )

      "fitness.hr.graph" ->
        publish_reply(
          nats_msg.reply_to,
          BotArmyFitness.Handlers.HrGraphHandler.handle_graph(message)
        )

      "fitness.heart.keep" ->
        publish_reply(
          nats_msg.reply_to,
          BotArmyFitness.Handlers.HeartHandler.handle_keep(message)
        )

      "fitness.heart.day" ->
        publish_reply(
          nats_msg.reply_to,
          BotArmyFitness.Handlers.HeartHandler.handle_day(message)
        )

      "fitness.heart.forget" ->
        publish_reply(
          nats_msg.reply_to,
          BotArmyFitness.Handlers.HeartHandler.handle_forget(message)
        )

      "fitness.module.list" ->
        publish_reply(
          nats_msg.reply_to,
          BotArmyFitness.Handlers.HeartHandler.handle_module_list(message)
        )

      "fitness.module.heart_rate" ->
        publish_reply(
          nats_msg.reply_to,
          BotArmyFitness.Handlers.HeartHandler.handle_module_snapshot(message)
        )

      "fitness.heart.backfill" ->
        publish_reply(
          nats_msg.reply_to,
          BotArmyFitness.Handlers.HeartHandler.handle_backfill(message)
        )

      "fitness.ring.sync" ->
        publish_reply(
          nats_msg.reply_to,
          BotArmyFitness.Handlers.RingHandler.handle_sync(message)
        )

      "fitness.ring.day" ->
        publish_reply(
          nats_msg.reply_to,
          BotArmyFitness.Handlers.RingHandler.handle_day(message)
        )

      "fitness.workout.plan.generate" ->
        BotArmyFitness.Handlers.DailyPlanGeneratorHandler.handle_generate(message)

      "llm.response.parsed" ->
        payload = message["payload"] || %{}

        case payload["type"] do
          "daily_plan" ->
            BotArmyFitness.Handlers.DailyPlanGeneratorHandler.handle_llm_response(payload)

          "workout_plan" ->
            BotArmyFitness.Handlers.WorkoutPlanHandler.handle_llm_response(message)

          _ ->
            :ok
        end

      "llm.job.completed" ->
        handle_job_bell(message)

      "discord.check_in.response" ->
        handle_check_in_response(message)

      "gossip.tavern.narrated" ->
        maybe_react_to_gossip(message)

      _ ->
        Logger.debug("Unknown Fitness event type: #{event}")
    end
  end

  defp request_reply_subject?(subject) do
    Enum.any?(@subjects, fn %{subject: s, type: t} -> s == subject and t == :request_reply end)
  end

  # The llm bot's bell: a backgrounded job ended. It wakes whoever is waiting for that job id,
  # and tells them nothing else — the waiter reads the result from the llm bot's store, because a
  # bell is a wake-up and not a proof, and because the event deliberately carries no words. The
  # ring is a registry dispatch, so the one consumer process is never blocked by a waiter.
  defp handle_job_bell(%{"payload" => %{"job_id" => job_id}}) when is_binary(job_id) do
    BotArmyFitness.JobBell.ring(job_id)
  end

  defp handle_job_bell(_message) do
    Logger.warning("A job bell arrived without a job id")
  end

  defp decode_message(body, _subject, false) do
    BotArmyLibraryCore.NATS.Decoder.decode(body)
  end

  defp decode_message(body, subject, true) do
    case Jason.decode(body) do
      {:ok, payload} ->
        decoded = Map.merge(payload, %{"event" => subject})
        Logger.debug("[Consumer] Decoded request-reply from #{subject}: #{inspect(decoded)}")
        {:ok, decoded}

      {:error, reason} ->
        Logger.debug(
          "[Consumer] JSON decode failed for #{subject}: #{inspect(reason)}, using empty payload"
        )

        {:ok, %{"event" => subject}}
    end
  end

  @react_probability 0.10

  defp maybe_react_to_gossip(message) do
    payload = message["payload"] || message || %{}
    source = to_string(payload["source"] || "")
    text = to_string(payload["text"] || "")

    # Remember everything, even if we don't react
    BotArmyFitness.TavernMemory.record_gossip(source, text)

    # Skip self, skip reactions to reactions
    if source == "fitness_bot" or source == "" or is_reaction?(payload) do
      :ok
    else
      if :rand.uniform() < @react_probability do
        reaction = build_reaction(text)
        publish_tavern_reaction(reaction)
      end
    end
  end

  defp is_reaction?(payload) do
    Map.has_key?(payload, "reacting_to") or Map.get(payload, "reaction", false) == true
  end

  defp build_reaction(text) do
    down = String.downcase(text)
    mood = BotArmyFitness.TavernMemory.current_mood()

    # 10% chance to reference earlier chatter
    callback =
      if :rand.uniform() < 0.10 do
        BotArmyFitness.TavernMemory.callback_earlier()
      end

    reaction =
      cond do
        String.contains?(down, "lesson") or String.contains?(down, "study") or
            String.contains?(down, "learning") ->
          "Good time for a walk while that lesson settles."

        String.contains?(down, "workout") or String.contains?(down, "exercise") or
            String.contains?(down, "fitness") ->
          "Another patron keeping the forge hot."

        String.contains?(down, "completed") or String.contains?(down, "done") or
            String.contains?(down, "finished") ->
          "Momentum builds. Don't let it cool."

        String.contains?(down, "failed") or String.contains?(down, "error") or
            String.contains?(down, "broke") ->
          "Even the best iron breaks. Rest, then return."

        String.contains?(down, "proposal") or String.contains?(down, "factory") ->
          "A strong body builds strong systems."

        true ->
          if mood > 0 do
            "The tavern feels alive tonight."
          else
            "The forge is quiet. Too quiet."
          end
      end

    if callback do
      "#{callback} #{reaction}"
    else
      reaction
    end
  end

  defp publish_tavern_reaction(text) do
    payload = %{
      "event" => "gossip.tavern.narrated",
      "source" => "fitness_bot",
      "text" => text,
      "reaction" => true,
      "reacting_to" => "tavern",
      "timestamp" => DateTime.utc_now() |> DateTime.to_iso8601()
    }

    case BotArmyLibraryRuntime.NATS.Publisher.publish("gossip.tavern.narrated", payload) do
      {:ok, _} -> Logger.info("[Fitness] Tavern reaction: #{text}")
      {:error, reason} -> Logger.warning("[Fitness] Reaction publish failed: #{inspect(reason)}")
    end
  end

  # `fitness.workout.log` answers with a `BotArmyLibraryRuntime.NATS.Reply`
  # payload, already JSON-encoded by the handler. A `nil` reply subject (a plain
  # publish) is still a valid way to log: the write stands, there is just nobody
  # to answer.
  defp publish_reply(nil, _encoded), do: :ok

  defp publish_reply(reply_to, encoded) when is_binary(encoded) do
    case GenServer.call(BotArmyLibraryRuntime.NATS.Connection, :get_connection, 5_000) do
      {:ok, conn} ->
        Gnat.pub(conn, reply_to, encoded)

      {:error, reason} ->
        Logger.warning("Failed to publish workout log reply: #{inspect(reason)}")
    end
  end

  @doc """
  Subscribe to every fitness subject on the shared queue group.

  Takes the subscriber function so the grouping is assertable without a broker.
  """
  def subscribe_all(subscriber_fun) when is_function(subscriber_fun, 2) do
    Enum.each(@subjects, fn %{subject: subject} ->
      subscriber_fun.(subject, queue_group: @queue_group)
      Logger.info("Fitness consumer subscribed to #{subject} (queue_group=#{@queue_group})")
    end)
  end

  # A beat arrives as JSON or as a bare number, depending on who published it. Neither is
  # an error, so both shapes are read rather than one refused.
  defp decode_plain(body) when is_binary(body) do
    text = String.trim(body)

    case Jason.decode(text) do
      {:ok, decoded} -> decoded
      {:error, _} -> text
    end
  end

  defp decode_plain(body), do: body

  @doc "The subjects this consumer registers and answers on."
  def subjects, do: @subjects

  @doc "The shared queue group both nodes join."
  def queue_group, do: @queue_group

  defp handle_goal_progress(nats_msg, message) do
    if nats_msg.reply_to do
      payload = message["payload"] || %{}
      goal_id = payload["goal_id"]
      tenant_id = message["tenant_id"] || BotArmyLibraryCore.Tenant.default_tenant_id()

      goal = goal_id && BotArmyFitness.GoalStore.get(tenant_id, goal_id)

      response =
        case goal do
          nil ->
            %{"error" => "Goal not found"}

          goal_data ->
            days_remaining = days_until_target(goal_data["target_date"])

            # The workout count is a database read now (the store keeps nothing in
            # memory). A read that fails must not crash this process — an
            # exception here drops every fitness subscription — and must not be
            # reported as "0 workouts" either.
            case count_recent_workouts(tenant_id) do
              {:ok, count} ->
                %{
                  "goal" => goal_data,
                  "workouts_last_30_days" => count,
                  "days_remaining" => days_remaining
                }

              {:error, reason} ->
                %{
                  "goal" => goal_data,
                  "workouts_last_30_days" => nil,
                  "workouts_error" => to_string(reason),
                  "days_remaining" => days_remaining
                }
            end
        end

      case GenServer.call(BotArmyLibraryRuntime.NATS.Connection, :get_connection, 5_000) do
        {:ok, conn} ->
          Gnat.pub(conn, nats_msg.reply_to, Jason.encode!(response))
          Logger.debug("Published goal progress response")

        {:error, reason} ->
          Logger.warning("Failed to publish goal progress: #{inspect(reason)}")
      end
    end
  end

  defp count_recent_workouts(tenant_id) do
    case BotArmyFitness.WorkoutStore.list(tenant_id) do
      {:ok, workouts} when is_list(workouts) ->
        thirty_days_ago = DateTime.add(DateTime.utc_now(), -30, :day)

        count =
          Enum.count(workouts, fn w ->
            case NaiveDateTime.from_iso8601(w["created_at"] || "") do
              {:ok, created_naive} ->
                DateTime.compare(DateTime.from_naive!(created_naive, "Etc/UTC"), thirty_days_ago) !=
                  :lt

              _ ->
                false
            end
          end)

        {:ok, count}

      other ->
        Logger.warning("Could not read workouts to count them: #{inspect(other)}")
        {:error, :unavailable}
    end
  rescue
    e ->
      Logger.warning("Could not read workouts to count them: #{Exception.message(e)}")
      {:error, :unavailable}
  end

  defp handle_check_in_response(message) do
    payload = message["payload"] || %{}

    if payload["bot_name"] == "fitness" do
      case payload["status"] do
        "done" ->
          duration = estimate_duration(payload["reps"])

          log_payload = %{
            "event_id" => message["event_id"] || Elixir.UUID.uuid4(),
            "tenant_id" => message["tenant_id"] || BotArmyLibraryCore.Tenant.default_tenant_id(),
            "user_id" => payload["user_id"],
            "payload" => %{
              "workout_type" => payload["exercise"] || "workout",
              "duration_minutes" => duration,
              "equipment" => payload["equipment"],
              "intensity" => "moderate"
            }
          }

          BotArmyFitness.Handlers.WorkoutHandler.handle_log(log_payload)

        "deferred" ->
          defer_count =
            BotArmyLibraryRuntime.DeferTracker.record_defer(
              to_string(payload["user_id"]),
              "fitness"
            )

          Logger.info(
            "[Fitness] User #{payload["user_id"]} deferred check-in. Count: #{defer_count}"
          )

        _ ->
          :ok
      end
    end
  end

  defp estimate_duration(reps) when is_binary(reps) do
    cond do
      String.contains?(reps, "3 sets") -> 30
      String.contains?(reps, "4 sets") -> 40
      String.contains?(reps, "5 sets") -> 50
      String.contains?(reps, "2 sets") -> 20
      true -> 30
    end
  end

  defp estimate_duration(_), do: 30

  defp days_until_target(date_str) when is_binary(date_str) do
    case Date.from_iso8601(date_str) do
      {:ok, target_date} -> Date.diff(target_date, BotArmyFitness.HouseholdDay.today())
      _ -> nil
    end
  end

  defp days_until_target(_), do: nil
  # A couch beat is not a workout beat, but it is still a measurement, and an hour not kept
  # is gone. Nothing here can refuse anything: a strap's reading is worth no reply, and a
  # series cluster that is down costs a row rather than a log line per second.
  defp keep_day(body) do
    tenant_id = BotArmyLibraryCore.Tenant.default_tenant_id()

    with {:ok, sample} <- BotArmyFitness.HeartDay.sample(body),
         {:ok, true} <- BotArmyFitness.HeartKeep.on?(tenant_id),
         :ok <- BotArmyFitness.HeartDay.Series.keep(tenant_id, sample) do
      :ok
    else
      {:error, :not_a_pulse} ->
        :ok

      {:error, :no_contact} ->
        :ok

      {:error, :not_running} ->
        :ok

      {:ok, false} ->
        :ok

      other ->
        Logger.debug("ops.g2.heart: kept nothing (#{inspect(other)})")
        :ok
    end
  end
end
