defmodule BotArmyFitness.SessionSupervisor do
  @moduledoc """
  Holds the live sessions. One per node; a session never moves between them.

  A session is a process so a beat and a clock read never queue behind a workout query.
  The registry beside it is what turns a session id into a process -- so a session that
  has clocked out answers `not_found` instead of a number nobody is counting.
  """
  use DynamicSupervisor

  def start_link(opts \\ []) do
    DynamicSupervisor.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl true
  def init(_opts), do: DynamicSupervisor.init(strategy: :one_for_one)
end
