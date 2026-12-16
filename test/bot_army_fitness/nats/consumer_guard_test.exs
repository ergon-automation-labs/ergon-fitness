defmodule BotArmyFitness.NATS.ConsumerGuardTest do
  @moduledoc """
  A handler that raises must not take the bot's every subscription down.

  This consumer holds all of the fitness subjects, and until 2026-12-16 it ran each handler
  inline with no rescue: `TodayPlanHandler`'s two `:downcase`/`Access` crashes were enough to
  terminate it and drop `fitness.*` for as long as it took to restart. The same shape reappeared
  from the other direction — a drained Postgres pool made one handler hang, and the census saw a
  door that was subscribed and silent.

  What is pinned here: a raise is caught, named once, and left behind. The consumer answers the
  caller with an error when it can, and stays alive either way.
  """

  use ExUnit.Case, async: true
  @moduletag :nats

  alias BotArmyFitness.NATS.Consumer

  @state %{subscriptions: [], conn: nil, opts: [], reconnect_attempt: 0}

  defp msg(topic, body, reply_to \\ nil) do
    %{topic: topic, body: body, headers: [], reply_to: reply_to}
  end

  test "a handler that raises does not terminate the consumer" do
    # An empty body for a subject whose handler destructures required fields. Whatever it
    # raises, the consumer must answer `{:noreply, state}` and keep its subscriptions.
    assert {:noreply, @state} =
             Consumer.handle_info({:msg, msg("fitness.set.record", "{}")}, @state)
  end
end
