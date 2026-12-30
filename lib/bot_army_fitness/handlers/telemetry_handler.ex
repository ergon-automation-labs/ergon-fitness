defmodule BotArmyFitness.Handlers.TelemetryHandler do
  @moduledoc """
  Handler for telemetry sessions: telemetry-only heart rate tracking.

  Training-off and Log Out close every open telemetry session, and with none open they say so
  rather than refuse: a way out must never look like a locked door.

  Log Out also calls her stop, which silences the house until she lifts it. It answers ok
  only when the house confirmed it, because a stop nobody heard must not read as a stop.
  """
  require Logger

  alias BotArmyFitness.{HouseStop, SessionServer}
  alias BotArmyLibraryRuntime.NATS.Reply

  @not_open "no active telemetry session"

  def handle_toggle(message) do
    body = payload(message)

    if body["on"] in [true, "true"], do: start_telemetry(body), else: leave()
  end

  def handle_logout(_message) do
    # The stop first: closing the heart session must never be what delays it.
    stop = HouseStop.call()
    {closed, left} = close_all()

    cond do
      stop != :ok ->
        Logger.error("[Telemetry] Log Out: the house did not confirm the stop: #{inspect(stop)}")
        Reply.error("the house did not hear the stop. Press Log Out again", :stop_not_heard)

      left > 0 ->
        Reply.error("everything is stopped except heart tracking. Press Log Out again")

      true ->
        Reply.ok(%{"status" => "OFF", "closed" => closed, "house" => "stopped"})
    end
  end

  @doc "Whether a session is open, and how it is set. Looking never changes anything."
  def handle_status(_message) do
    with {:ok, id} <- open_session(),
         %{} = held <- SessionServer.telemetry_status(id) do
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
  defp start_telemetry(body) do
    case open_session() do
      {:ok, id} -> Reply.ok(%{"session_id" => id, "status" => "ON"})
      :none -> open_new(body)
    end
  end

  defp open_new(body) do
    params = %{
      "type" => "telemetry",
      # effectively infinite until toggled off
      "minutes" => 9999,
      # wide window for general telemetry
      "zone" => %{"lo" => 60, "hi" => 100},
      "tenant_id" => body["tenant_id"] || BotArmyLibraryCore.Tenant.default_tenant_id(),
      "user_id" => body["user_id"] || BotArmyLibraryCore.Tenant.default_user_id(),
      "title" => "Telemetry Training"
    }

    case SessionServer.start_session(params) do
      {:ok, id, _session} ->
        Logger.info("[Telemetry] Started session #{id}")
        Reply.ok(%{"session_id" => id, "status" => "ON"})

      {:error, reason} ->
        Logger.error("[Telemetry] Failed to start session: #{reason}")
        Reply.error(reason)
    end
  end

  defp leave do
    case close_all() do
      {closed, 0} -> Reply.ok(%{"status" => "OFF", "closed" => closed})
      {_closed, _left} -> Reply.error("the session did not close; try again")
    end
  end

  defp close_all do
    ids = SessionServer.open_telemetry_ids()
    Enum.each(ids, &SessionServer.finish/1)
    left = length(SessionServer.open_telemetry_ids())
    Logger.info("[Telemetry] Closed #{length(ids) - left} session(s), #{left} still open")
    {length(ids) - left, left}
  end

  defp open_session do
    case SessionServer.open_telemetry_ids() do
      [id | _] -> {:ok, id}
      [] -> :none
    end
  end

  defp payload(message), do: message["payload"] || message
end
