ExUnit.configure(exclude: [:integration, :load, :nats_live])
ExUnit.start()

Mox.defmock(BotArmyFitness.WorkoutStoreMock, for: BotArmyFitness.WorkoutStoreBehaviour)
Mox.defmock(BotArmyFitness.GoalStoreMock, for: BotArmyFitness.GoalStoreBehaviour)
Mox.defmock(BotArmyFitness.WorkoutSetStoreMock, for: BotArmyFitness.WorkoutSetStoreBehaviour)
Mox.defmock(BotArmyFitness.GearSetupStoreMock, for: BotArmyFitness.GearSetupStoreBehaviour)
Mox.defmock(BotArmyFitness.LensGreetingStoreMock, for: BotArmyFitness.LensGreetingStoreBehaviour)
Mox.defmock(BotArmyFitness.HrStoreMock, for: BotArmyFitness.HrStore)
Mox.defmock(BotArmyFitness.HouseStopMock, for: BotArmyFitness.HouseStop)

# The store a host with no series cluster has. It is not an error: a session that cannot
# keep its beats still runs, and `not_running` is the truth rather than a mock standing in
# for one. Defined here rather than in `lib` because only a test ever chooses it.
defmodule BotArmyFitness.HrStore.Null do
  @behaviour BotArmyFitness.HrStore

  @impl true
  def append(_beat), do: {:error, :not_running}

  @impl true
  def attach_workout(_session_id, _workout_id), do: {:error, :not_running}

  @impl true
  def zone_seconds(_session_id, _lo, _hi), do: {:error, :not_running}

  @impl true
  def series(_session_id), do: {:error, :not_running}

  @impl true
  def points(_session_id, _bucket_seconds), do: {:error, :not_running}

  @impl true
  def latest_session, do: {:error, :not_running}
end
