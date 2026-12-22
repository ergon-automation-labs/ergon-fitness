defmodule BotArmyFitness.Handlers.SessionHandler do
  @moduledoc """
  The live session, as three verbs:

    * `fitness.session.start` -- open one. Needs `minutes` and a `zone`.
    * `fitness.session.state` -- take one reading and answer with the state. The tick.
    * `fitness.session.finish` -- leave early. The clock is the usual door.

  Every verb answers. A client holding a lens needs to know whether its session exists
  before it paints a round number that nobody is counting, and a refusal in the bot's own
  words is the only way it can tell.

  The score, the run and the workout all belong to this bot: the lens asks, it does not
  keep its own copy of a fitness fact.
  """

  alias BotArmyFitness.Session
  alias BotArmyFitness.SessionServer
  alias BotArmyLibraryRuntime.NATS.Reply
  alias BotArmyLibraryRuntime.NATS.Requirements

  @requires %{
    "fitness.session.start" => ["minutes", "zone"],
    "fitness.session.state" => ["session_id"],
    "fitness.session.finish" => ["session_id"]
  }

  @doc "The fields each verb cannot answer without."
  def required_fields(subject), do: Requirements.required(@requires, subject)

  @doc "Open a session."
  def handle_start(message) do
    body = payload(message)

    case Requirements.missing(body, required_fields("fitness.session.start")) do
      [] ->
        case SessionServer.start_session(body) do
          {:ok, id, session} ->
            Reply.ok(%{
              "session_id" => id,
              "minutes" => session.minutes,
              "zone" => %{"lo" => session.lo, "hi" => session.hi},
              "started_at" => session.started_at
            })

          {:error, text} ->
            Reply.error(text, :validation_error)
        end

      missing ->
        Requirements.refuse(
          "fitness.session.start",
          required_fields("fitness.session.start"),
          missing
        )
    end
  end

  @doc "Take one reading and answer with the state; `finished` arrives exactly once."
  def handle_state(message) do
    body = payload(message)

    case Requirements.missing(body, required_fields("fitness.session.state")) do
      [] ->
        case SessionServer.state(body["session_id"], bpm_of(body), at_of(body)) do
          {:ok, %{snapshot: snapshot, finished: finished}} ->
            Reply.ok(Map.put(snapshot, "finished", finished))

          {:error, _} ->
            not_found(body["session_id"])
        end

      missing ->
        Requirements.refuse(
          "fitness.session.state",
          required_fields("fitness.session.state"),
          missing
        )
    end
  end

  @doc "Leave early; the clock is what normally ends a session."
  def handle_finish(message) do
    body = payload(message)

    case Requirements.missing(body, required_fields("fitness.session.finish")) do
      [] ->
        case SessionServer.finish(body["session_id"]) do
          {:ok, summary} -> Reply.ok(summary)
          {:error, _} -> not_found(body["session_id"])
        end

      missing ->
        Requirements.refuse(
          "fitness.session.finish",
          required_fields("fitness.session.finish"),
          missing
        )
    end
  end

  # The consumer is reached two ways: as a decoded envelope (fields under "payload") and
  # as a plain request/reply body (fields at the top level). Accept both.
  defp payload(message), do: message["payload"] || message

  defp bpm_of(body) do
    case body["bpm"] do
      n when is_number(n) -> n
      s when is_binary(s) -> parse_num(s)
      _ -> nil
    end
  end

  defp at_of(body) do
    case body["at"] do
      n when is_integer(n) and n > 0 -> n
      _ -> nil
    end
  end

  defp parse_num(text) do
    case Float.parse(String.trim(text)) do
      {n, _} -> n
      :error -> nil
    end
  end

  defp not_found(id) do
    Reply.error("no live session #{id}: it ended, or it belongs to the other node", :not_found)
  end

  @doc "Epoch milliseconds, for a client that wants to say how old a reading is."
  def now_ms, do: Session.now_ms()
end
