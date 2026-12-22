defmodule BotArmyFitness.Handlers.LensGreetingHandler do
  @moduledoc """
  Whether the glasses have greeted her today: three doors, one subject each.

    * `fitness.lens.greeting`  — the read. Answers `owed`, and the day last greeted.
    * `fitness.lens.greeted`   — the write. "It said hello, on build 0.1.22."
    * `fitness.lens.ungreeted` — the operator's undo. "Assume it did not; ask again."

  ## Why the welcome is the bot's business

  The words are composed by the lens surface (`Fleet.Fit.Coach`) and the drawing is the
  pane's, but *whether a hello is still owed* is a fact about her morning, and her
  mornings are this bot's subject matter — it already answers `fitness.coach.last`
  ("what did I do yesterday", the very thing a welcome recounts) and owns the log that
  answer comes from. Keeping the day anywhere else means a second memory of the same
  relationship, kept by a process that exists for another reason; that is how it ended up
  as a JSON file in a cache directory on the operator's laptop, which is neither a bot nor
  a cache.

  ## Three answers, and none of them is a guess

  A read that cannot reach the database is `:read_failed`, never `owed: true`. An outage
  drawn as "not greeted yet" would greet her a second time on a day already greeted, and
  the row exists precisely to stop that. An outage drawn as "not owed" would lose the
  morning; that is the smaller loss, and it is still a loss, so the door says which one it
  is instead of choosing quietly.

  `ungreeted` exists because a human needs to look at the welcome without waiting for
  tomorrow, which is what `make g2-intro` does. It is not a lens gesture: a lens able to
  un-greet itself could ask for a second hello, and that is the one thing this row is for.
  """

  require Logger

  alias BotArmyFitness.LensGreetingStore
  alias BotArmyLibraryCore.Tenant
  alias BotArmyLibraryRuntime.NATS.Reply

  @doc """
  Handle a `fitness.lens.greeting` request: is the welcome owed, and when was it last given?

  Answers `{"owed": true|false, "day": "YYYY-MM-DD"|null}`.
  """
  def handle_greeting(message) do
    %{tenant_id: tenant_id} = Tenant.extract_context(message)
    answer(store().owed?(tenant_id))
  end

  @doc """
  Handle a `fitness.lens.greeted` request: the welcome was shown, on this build.

  The payload is `{"build": "0.1.22"}` or empty; a build is a label and nothing reads it.
  Answers the state the write leaves, so the caller prints what happened rather than
  assuming it.
  """
  def handle_greeted(message) do
    %{tenant_id: tenant_id} = Tenant.extract_context(message)
    payload = message["payload"] || message
    answer(store().mark(tenant_id, build(payload)))
  end

  @doc """
  Handle a `fitness.lens.ungreeted` request: take today's hello back.

  Answers `{"owed": true, "day": "<newest remaining day>|null"}`.
  """
  def handle_ungreeted(message) do
    %{tenant_id: tenant_id} = Tenant.extract_context(message)
    answer(store().undo(tenant_id))
  end

  # One sentence per outcome, and the same shape for a yes and a no: the caller that
  # presses a temple strip reads this, so a refusal has to be as printable as the answer.
  defp answer({:ok, %{owed: owed, day: day}}) do
    Reply.ok(%{"owed" => owed, "day" => day && Date.to_iso8601(day)})
  end

  defp answer({:error, _reason}), do: Reply.error(refusal_sentence(), :read_failed)

  defp build(payload) when is_map(payload) do
    case payload["build"] do
      build when is_binary(build) -> build
      _ -> nil
    end
  end

  defp build(_), do: nil

  defp refusal_sentence do
    "the greeting log could not be read, so the lens does not know whether it already " <>
      "said good morning"
  end

  defp store do
    Application.get_env(:bot_army_fitness, :lens_greeting_store, LensGreetingStore)
  end
end
