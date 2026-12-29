defmodule BotArmyFitness.Handlers.HypnosisHandler do
  @moduledoc """
  Handler for hypnosis sessions: telemetry-only heart rate tracking.

  Leaving always answers ok. Log Out and Training-off close every open hypnosis session, and
  with none open they say so rather than refuse: a way out must never look like a locked door.
  """
  require Logger

  alias BotArmyFitness.SessionServer
  alias BotArmyLibraryRuntime.NATS.Reply

  @not_open "no active hypnosis session"

  def handle_toggle(message) do
    body = payload(message)

    if body["on"] in [true, "true"], do: start_hypnosis(body), else: leave()
  end

  def handle_logout(_message), do: leave()

  @doc "Whether a session is open, and how it is set. Looking never changes anything."
  def handle_status(_message) do
    with {:ok, id} <- open_session(),
         %{} = held <- SessionServer.hypnosis_status(id) do
      Reply.ok(%{
        "status" => "ON",
        "session_id" => id,
        "paused" => held.paused,
        "soma" => if(held.cannabis, do: "on", else: "off"),
        "started_at" => held.started_at
      })
    else
      _ -> Reply.ok(%{"status" => "OFF", "paused" => false, "soma" => "off"})
    end
  end

  def handle_pause(_message) do
    with {:ok, id} <- open_session(),
         paused when is_boolean(paused) <- SessionServer.pause(id) do
      Reply.ok(%{"session_id" => id, "paused" => paused})
    else
      _ -> Reply.error(@not_open, :not_found)
    end
  end

  def handle_state(message) do
    case payload(message)["key"] do
      "cannabis" -> toggle_cannabis()
      _ -> Reply.error("unknown state key", :validation_error)
    end
  end

  defp toggle_cannabis do
    with {:ok, id} <- open_session(),
         on when is_boolean(on) <- SessionServer.toggle_cannabis(id) do
      Reply.ok(%{"session_id" => id, "key" => "cannabis", "value" => on})
    else
      _ -> Reply.error(@not_open, :not_found)
    end
  end

  # One at a time: a second start would leave a session the first way out does not close.
  defp start_hypnosis(body) do
    case open_session() do
      {:ok, id} -> Reply.ok(%{"session_id" => id, "status" => "ON"})
      :none -> open_new(body)
    end
  end

  defp open_new(body) do
    params = %{
      "type" => "hypnosis",
      # effectively infinite until toggled off
      "minutes" => 9999,
      # wide window for general telemetry
      "zone" => %{"lo" => 60, "hi" => 100},
      "tenant_id" => body["tenant_id"] || BotArmyLibraryCore.Tenant.default_tenant_id(),
      "user_id" => body["user_id"] || BotArmyLibraryCore.Tenant.default_user_id(),
      "title" => "Hypnosis Training"
    }

    case SessionServer.start_session(params) do
      {:ok, id, _session} ->
        Logger.info("[Hypnosis] Started session #{id}")
        Reply.ok(%{"session_id" => id, "status" => "ON"})

      {:error, reason} ->
        Logger.error("[Hypnosis] Failed to start session: #{reason}")
        Reply.error(reason)
    end
  end

  defp leave do
    ids = SessionServer.open_hypnosis_ids()
    Enum.each(ids, &SessionServer.finish/1)

    case SessionServer.open_hypnosis_ids() do
      [] ->
        Logger.info("[Hypnosis] Closed #{length(ids)} session(s)")
        Reply.ok(%{"status" => "OFF", "closed" => length(ids)})

      left ->
        Logger.error("[Hypnosis] #{length(left)} session(s) did not close")
        Reply.error("the session did not close; try again")
    end
  end

  defp open_session do
    case SessionServer.open_hypnosis_ids() do
      [id | _] -> {:ok, id}
      [] -> :none
    end
  end

  defp payload(message), do: message["payload"] || message
end
