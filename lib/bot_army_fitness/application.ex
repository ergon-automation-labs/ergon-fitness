defmodule BotArmyFitness.Application do
  @moduledoc """
  BotArmyFitness application supervisor.

  Manages fitness bot services:
  - NATS message consumer
  - Workout tracker
  - Goal progress monitor

  `BotArmyFitness.JobBell` starts in every environment, including test: it is a bare registry
  and the only thing that lets a coach-chat wait be woken by the llm bot's completion event
  instead of polling. Tests that exercise the wait start their own instance.
  """

  use Application

  require Logger

  @env Mix.env()

  @impl true
  def start(_type, _args) do
    # The house's own day, said out loud at boot. Every day this bot files and every "days
    # since" it counts comes from `BotArmyFitness.HouseholdDay`, so a host whose clock is not
    # in the household's zone would answer the wrong day for the six hours after the two zones
    # part company — and nothing else would say so. This line is the evidence, and the offset
    # is what a reader compares against the house's own zone.
    Logger.info(
      "Fitness bot day: #{Date.to_iso8601(BotArmyFitness.HouseholdDay.today())} " <>
        "(local offset #{BotArmyFitness.HouseholdDay.offset_hours()}h from UTC)"
    )

    children =
      [
        BotArmyFitness.JobBell,
        # The session registry is a bare key/pid table; the supervisor holds the sessions
        # themselves. Both start in every environment, including test, for the same reason
        # JobBell does: they hold no state of their own and a test may want one.
        {Registry, keys: :unique, name: BotArmyFitness.SessionRegistry},
        BotArmyFitness.SessionSupervisor
      ]
      |> maybe_add_repo()
      |> maybe_add_series_repo()
      |> maybe_add_goal_store()
      |> maybe_add_goal_scheduler()
      |> maybe_add_reminder_scheduler()
      |> maybe_add_pulse_publisher()
      |> maybe_add_tavern_memory()
      |> maybe_add_intent_evaluator()
      |> maybe_add_veto_listener()
      |> maybe_add_consumer()
      |> maybe_add_outcome_tracker()

    opts = [strategy: :one_for_one, name: BotArmyFitness.Supervisor]
    Supervisor.start_link(children, opts)
  end

  defp maybe_add_repo(children) do
    if @env == :test, do: children, else: [BotArmyFitness.Repo | children]
  end

  # The beats, on the other cluster. Not in test: the suite has no series database and a
  # repo that cannot connect would either crash the boot or sit in a reconnect loop. The
  # store answers `{:error, :not_running}` there, which is a fact about the host and not an
  # error, so a session in a test still runs -- it just cannot keep its beats.
  defp maybe_add_series_repo(children) do
    if @env == :test, do: children, else: [BotArmyFitness.SeriesRepo | children]
  end

  defp maybe_add_goal_store(children) do
    if @env == :test, do: children, else: [{BotArmyFitness.GoalStore, []} | children]
  end

  defp maybe_add_goal_scheduler(children) do
    if @env == :test, do: children, else: [{BotArmyFitness.GoalScheduler, []} | children]
  end

  defp maybe_add_reminder_scheduler(children) do
    if @env == :test do
      children
    else
      reminder_config =
        BotArmyLibraryRuntime.Reminders.child_spec(
          bot_name: "fitness",
          check_interval_minutes: 60,
          reminders: [
            %{
              thing_type: "workout",
              check_fn: &BotArmyFitness.Scheduler.check_workouts_needed/0,
              urgency_tiers: [
                {1, "due"},
                {3, "overdue"},
                {7, "urgent"}
              ]
            }
          ]
        )

      [reminder_config | children]
    end
  end

  defp maybe_add_pulse_publisher(children) do
    if @env == :test, do: children, else: [{BotArmyFitness.PulsePublisher, []} | children]
  end

  defp maybe_add_consumer(children) do
    if @env == :test, do: children, else: [{BotArmyFitness.NATS.Consumer, []} | children]
  end

  defp maybe_add_intent_evaluator(children) do
    if @env == :test, do: children, else: [{BotArmyFitness.IntentEvaluator, []} | children]
  end

  defp maybe_add_veto_listener(children) do
    if @env == :test do
      children
    else
      veto_rules = [
        [bot: "gtd", action: "nudge", custom: &BotArmyFitness.VetoRules.veto_stale_nudge/1],
        [bot: "gtd", action: "remind"],
        [
          bot: "chore",
          action: "remind_overdue",
          custom: &BotArmyFitness.VetoRules.veto_chore_remind_after_workout/1
        ]
      ]

      child = {BotArmyLibraryRuntime.Intent.VetoListener, rules: veto_rules, bot_name: "fitness"}
      [child | children]
    end
  end

  defp maybe_add_tavern_memory(children) do
    if @env == :test, do: children, else: [{BotArmyFitness.TavernMemory, []} | children]
  end

  defp maybe_add_outcome_tracker(children) do
    if @env == :test,
      do: children,
      else: [
        {BotArmyLibraryLearning.OutcomeTracker,
         [repo: BotArmyFitness.Repo, name: :fitness_outcome_tracker]}
        | children
      ]
  end
end
