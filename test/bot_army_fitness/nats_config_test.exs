defmodule BotArmyFitness.NatsConfigTest do
  use ExUnit.Case

  @moduletag :core

  # BotArmyLibraryRuntime.NATS.Connection resolves its server list as:
  #
  #   opts[:servers] -> app config -> NATS_HOST/NATS_PORT in the environment -> 4223
  #
  # `config/runtime.exs` sets the app config, and app config is checked *before* the
  # environment — so runtime.exs decides, and what it decides now depends on the env it
  # was loaded in:
  #
  #   * a deploy (MIX_ENV=prod) derives the broker from the plist's NATS_PORT. That is
  #     how the bot reaches the fleet's 4222, and dropping it is how fitness once ended up
  #     subscribed on 4223 while the dashboard asked 4222.
  #   * a test run pins 4223 and ignores the environment. On 2026-12-15 a `make test-all`
  #     with `NATS_PORT=4222` exported pointed every bot suite at the live broker; the
  #     handler tests published real `outcomes.*` events and the fleet's activity axis
  #     recorded them as a day of work.

  test "a test run cannot be pointed at the production broker" do
    servers = Application.get_env(:bot_army_library_runtime, :nats)[:servers]

    assert servers == [{"localhost", 4223}],
           "a test run resolved #{inspect(servers)}; the :test branch of runtime.exs " <>
             "must pin 4223 so an exported NATS_PORT=4222 cannot reach production"
  end

  test "the bot does not fall through to the library's fail-safe default" do
    # nil servers would mean the library default (4223) applies regardless of what the
    # plist sets, which is the failure mode these tests guard.
    assert Application.get_env(:bot_army_library_runtime, :nats)[:servers] != nil
  end

  test "a deployed bot still derives its broker from the plist" do
    # The other half of the contract is source-level: the production branch must still
    # read NATS_HOST/NATS_PORT, or the plist silently stops deciding anything.
    source = File.read!("config/runtime.exs")

    assert source =~ ~s{System.get_env("NATS_PORT", "4223")}
    assert source =~ ~s{System.get_env("NATS_HOST", "localhost")}
    assert source =~ "config_env() == :test"
  end
end
