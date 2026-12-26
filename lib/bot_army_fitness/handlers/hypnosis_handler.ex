defmodule BotArmyFitness.Handlers.HypnosisHandler do
  @moduledoc """
  Handler for hypnosis sessions: telemetry-only heart rate tracking.
  """
  require Logger

  alias BotArmyFitness.SessionServer

  def handle_toggle(message) do
    tenant_id = message["tenant_id"] || BotArmyLibraryCore.Tenant.default_tenant_id()
    user_id = message["user_id"] || BotArmyLibraryCore.Tenant.default_user_id()
    on = message["on"] == "true"

    if on do
      start_hypnosis(tenant_id, user_id)
    else
      stop_hypnosis(tenant_id)
    end
  end

  def handle_pause(message) do
    tenant_id = message["tenant_id"] || BotArmyLibraryCore.Tenant.default_tenant_id()

    case find_hypnosis_session(tenant_id) do
      {:ok, id} ->
        res = SessionServer.pause(id)
        %{"ok" => true, "paused" => res}

      {:error, reason} ->
        %{"ok" => false, "error" => reason}
    end
  end

  def handle_logout(message) do
    tenant_id = message["tenant_id"] || BotArmyLibraryCore.Tenant.default_tenant_id()

    case find_hypnosis_session(tenant_id) do
      {:ok, id} ->
        case SessionServer.logout(id) do
          {:ok, summary} -> %{"ok" => true, "summary" => summary}
          {:error, reason} -> %{"ok" => false, "error" => reason}
        end

      {:error, reason} ->
        %{"ok" => false, "error" => reason}
    end
  end

  def handle_state(message) do
    tenant_id = message["tenant_id"] || BotArmyLibraryCore.Tenant.default_tenant_id()
    key = message["key"]
    val = message["value"]

    case {key, val} do
      {"cannabis", _} ->
        case find_hypnosis_session(tenant_id) do
          {:ok, id} ->
            res = BotArmyFitness.SessionServer.call(id, {:toggle_cannabis, nil})
            %{"ok" => true, "value" => res}

          {:error, reason} ->
            %{"ok" => false, "error" => reason}
        end

      _ ->
        %{"ok" => false, "error" => "unknown state key"}
    end
  end

  defp start_hypnosis(tenant_id, user_id) do
    params = %{
      "type" => "hypnosis",
      # effectively infinite until toggled off
      "minutes" => 9999,
      # wide window for general telemetry
      "zone" => %{"lo" => 60, "hi" => 100},
      "started_at" => SessionServer.now_ms(),
      "tenant_id" => tenant_id,
      "user_id" => user_id,
      "title" => "Hypnosis Training"
    }

    case SessionServer.start_session(params) do
      {:ok, id, _session} ->
        Logger.info("[Hypnosis] Started session #{id}")
        %{"ok" => true, "session_id" => id, "status" => "ON"}

      {:error, reason} ->
        Logger.error("[Hypnosis] Failed to start session: #{reason}")
        %{"ok" => false, "error" => reason}
    end
  end

  defp stop_hypnosis(tenant_id) do
    # Find an active hypnosis session for this tenant.
    # Since we can only have one hypnosis session at a time, we just look for the first one.
    case find_hypnosis_session(tenant_id) do
      {:ok, id} ->
        SessionServer.finish(id)
        Logger.info("[Hypnosis] Finished session #{id}")
        %{"ok" => true, "status" => "OFF"}

      {:error, reason} ->
        Logger.info("[Hypnosis] No active session to stop: #{reason}")
        # Idempotent
        %{"ok" => true, "status" => "OFF"}
    end
  end

  defp find_hypnosis_session(_tenant_id) do
    ids = SessionServer.ids()

    case Enum.find_value(ids, fn id ->
           if SessionServer.get_type(id) == "hypnosis", do: id, else: nil
         end) do
      nil -> {:error, "no active hypnosis session"}
      id -> {:ok, id}
    end
  end
end
