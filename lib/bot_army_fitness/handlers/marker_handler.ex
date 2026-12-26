defmodule BotArmyFitness.Handlers.MarkerHandler do
  @moduledoc """
  Handler for session markers: tagging specific events during a session.
  """
  require Logger

  alias BotArmyFitness.SessionServer

  def handle_mark(message) do
    tenant_id = message["tenant_id"] || BotArmyLibraryCore.Tenant.default_tenant_id()
    session_id = message["session_id"] || find_active_hypnosis_session(tenant_id)
    label = message["label"]

    if session_id == nil or label == nil do
      %{"ok" => false, "error" => "could not identify active session or label"}
    else
      case SessionServer.mark(session_id, label) do
        {:ok, marker} ->
          Logger.info("[MarkerHandler] Marked #{label} for session #{session_id}")
          %{"ok" => true, "marker" => marker}

        {:error, reason} ->
          Logger.error("[MarkerHandler] Failed to mark session #{session_id}: #{reason}")
          %{"ok" => false, "error" => reason}
      end
    end
  end

  defp find_active_hypnosis_session(tenant_id) do
    ids = SessionServer.ids()

    Enum.find_value(ids, fn id ->
      if SessionServer.get_type(id) == "hypnosis", do: id, else: nil
    end)
  end
end
