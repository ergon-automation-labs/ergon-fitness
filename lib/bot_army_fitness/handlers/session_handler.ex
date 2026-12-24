defmodule BotArmyFitness.Handlers.SessionHandler do
  @moduledoc """
  The live session, as three verbs:

    * `fitness.session.start` -- open one. `minutes` and `zone` are optional: what is not
      given is proposed from the last plan, then from the band your last session sat in,
      and the answer says which. A START key that refuses is a dead key.
    * `fitness.session.state` -- take one reading and answer with the state. The tick.
    * `fitness.session.finish` -- leave early. The clock is the usual door.

  Every verb answers. A client holding a lens needs to know whether its session exists
  before it paints a round number that nobody is counting, and a refusal in the bot's own
  words is the only way it can tell.

  The score, the run and the workout all belong to this bot: the lens asks, it does not
  keep its own copy of a fitness fact.
  """

  alias BotArmyFitness.{MovementGuide, Session, SessionProposal}
  alias BotArmyFitness.SessionServer
  alias BotArmyLibraryRuntime.NATS.Reply
  alias BotArmyLibraryRuntime.NATS.Requirements

  @requires %{
    "fitness.session.start" => [],
    "fitness.session.state" => ["session_id"],
    "fitness.session.finish" => ["session_id"]
  }

  @doc "The fields each verb cannot answer without."
  def required_fields(subject), do: Requirements.required(@requires, subject)

  @doc "Open a session."
  def handle_start(message) do
    body = payload(message)

    {:ok, params, provenance} = SessionProposal.fill(body, tenant_id: tenant_id(body))

    case SessionServer.start_session(params) do
      {:ok, id, session} ->
        Reply.ok(
          Map.merge(
            %{
              "session_id" => id,
              "minutes" => session.minutes,
              "zone" => %{"lo" => session.lo, "hi" => session.hi},
              "started_at" => session.started_at,
              # The clock the session will actually tick, not the one the caller asked for:
              # a page that starts a routine it was never told the blocks of is drawing a
              # plan of its own invention. `plan/1` is the same shape the session keeps, so
              # the first `state` reading agrees with this one block for block.
              "steps" => session.steps,
              "place" => session.place,
              "title" => session.title
            },
            provenance
          )
        )

      {:error, text} ->
        Reply.error(text, :validation_error)
    end
  end

  @doc "Take one reading and answer with the state; `finished` arrives exactly once."
  def handle_state(message) do
    body = payload(message)

    case Requirements.missing(body, required_fields("fitness.session.state")) do
      [] ->
        case SessionServer.state(body["session_id"], bpm_of(body), at_of(body)) do
          {:ok, %{snapshot: snapshot, finished: finished}} ->
            Reply.ok(snapshot |> Map.merge(how(snapshot)) |> Map.put("finished", finished))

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

  # What to do with the body, beside the name of the block. A name is only useful to
  # somebody who already knows the movement, and this is the line a person reads while
  # standing over a kettlebell: `nil` for a rest (there is nothing to do), and `next_how`
  # so a rest can teach the block it is making room for.
  defp how(snapshot) do
    %{
      "how" => MovementGuide.how(snapshot["value"]),
      "next_how" => MovementGuide.how(snapshot["next_value"])
    }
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

  # The plan a session can repeat belongs to a household, and the door is the place that
  # knows which one it is talking to.
  defp tenant_id(body) do
    body["tenant_id"] || BotArmyLibraryCore.Tenant.default_tenant_id()
  end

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
