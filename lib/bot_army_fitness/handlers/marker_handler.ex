defmodule BotArmyFitness.Handlers.MarkerHandler do
  @moduledoc """
  Handler for session markers: tagging specific events during a session.
  """
  require Logger

  alias BotArmyFitness.SessionServer
  alias BotArmyLibraryRuntime.NATS.Reply

  def handle_mark(message) do
    body = message["payload"] || message
    session_id = body["session_id"] || List.first(SessionServer.open_telemetry_ids())
    label = body["label"]

    cond do
      not is_binary(label) or String.trim(label) == "" ->
        Reply.error("a marker needs a label", :validation_error)

      is_nil(session_id) ->
        Reply.error("no active telemetry session to mark", :not_found)

      true ->
        mark(session_id, label)
    end
  end

  defp mark(session_id, label) do
    case SessionServer.mark(session_id, label) do
      {:ok, marker} ->
        Reply.ok(%{"session_id" => session_id, "marker" => marker})

      {:error, _} ->
        Reply.error("session #{session_id} is over; nothing was marked", :not_found)
    end
  end
end
