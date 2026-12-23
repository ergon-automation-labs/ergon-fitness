defmodule BotArmyFitness.HrStore.SeriesTest do
  @moduledoc """
  The half of the beat store that never reaches a database in this suite: what it says
  when there is no cluster, and what it refuses before it builds SQL.
  """
  use ExUnit.Case, async: true
  @moduletag :core

  alias BotArmyFitness.HrStore.Series

  @session "00000000-0000-4000-8000-0000000000aa"

  test "a host with no series cluster says the store is not running" do
    # The test suite never starts `SeriesRepo`, so this is the real host-with-no-route
    # answer and not a stubbed one.
    assert Series.points(@session, 10) == {:error, :not_running}
  end

  test "refuses a bucket width that cannot be averaged into a curve" do
    assert Series.points(@session, 0) == {:error, :bad_bucket}
    assert Series.points(@session, -10) == {:error, :bad_bucket}
    assert Series.points(@session, 301) == {:error, :bad_bucket}
  end
end
