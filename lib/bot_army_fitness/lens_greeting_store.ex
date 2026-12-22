defmodule BotArmyFitness.LensGreetingStore do
  @moduledoc """
  The day the glasses said hello, read and written as rows.

  `BotArmyFitness.HouseholdDay` decides what "today" is; this module only compares the
  newest row with it. That comparison is the whole rule:

    * no row at all — the house has never been greeted, so the welcome is owed and the
      answer says `day: nil` rather than a zero or a made-up date;
    * a row from today — it has been given, so the welcome is not owed;
    * a row from any earlier day — it is owed *again*, because a training buddy says what
      you did yesterday every morning, not once in a lifetime.

  ## A read that fails is a refusal, not a greeting

  Every function answers `{:error, :database_error}` when the table cannot be read or
  written, and the handler turns that into `read_failed`. The alternative — treating an
  unreachable database as "not greeted yet" — would make an outage look like a fresh
  morning, and the lens would greet her a second time, on a day it had already done so,
  because it could not see the row. A greeting repeated is a nag; a greeting withheld for
  one outage is a quiet morning. Those are not the same mistake and the code picks the
  quiet one.

  ## Two nodes, one row per day

  `air` and `mini` each run this bot against their own database and share a queue group,
  the same arrangement `WorkoutStore` documents. The unique index on
  `(tenant_id, day)` is what makes that harmless here: a second mark on the same day
  conflicts and changes nothing, so a request answered by the other node cannot spend the
  greeting twice. It can still *report* a day it has not seen — a row written on air is
  invisible to mini — which is the same partial view every read in this bot has, and the
  consequence here is one repeated hello rather than a wrong number on a card.
  """

  @behaviour BotArmyFitness.LensGreetingStoreBehaviour

  require Logger

  import Ecto.Query

  alias BotArmyFitness.{HouseholdDay, Repo}
  alias BotArmyFitness.Schemas.LensGreeting

  @impl true
  @doc """
  Is the welcome owed today, and when was it last given?

  `{:ok, %{owed: true, day: nil}}` for a house that has never been greeted;
  `{:ok, %{owed: false, day: ~D[2026-12-22]}}` for one greeted this morning;
  `{:ok, %{owed: true, day: ~D[2026-12-21]}}` for one greeted yesterday.
  """
  def owed?(tenant_id) when is_binary(tenant_id) do
    today = HouseholdDay.today()

    case newest(tenant_id) do
      {:ok, nil} -> {:ok, %{owed: true, day: nil}}
      {:ok, %LensGreeting{day: day}} -> {:ok, %{owed: day != today, day: day}}
      {:error, reason} -> {:error, reason}
    end
  rescue
    e ->
      Logger.error("Could not read the lens greeting: #{Exception.message(e)}")
      {:error, :database_error}
  end

  @impl true
  @doc """
  Record that the glasses greeted her today, and answer the state that leaves.

  Marking twice in one morning leaves one row: the index decides, not the caller.
  """
  def mark(tenant_id, build \\ nil) when is_binary(tenant_id) do
    today = HouseholdDay.today()

    changeset =
      LensGreeting.changeset(
        %LensGreeting{id: Ecto.UUID.generate()},
        %{"tenant_id" => tenant_id, "day" => today, "build" => trim(build)}
      )

    case Repo.insert(changeset,
           on_conflict: [set: [build: trim(build), updated_at: now()]],
           conflict_target: [:tenant_id, :day]
         ) do
      {:ok, %LensGreeting{day: day}} ->
        {:ok, %{owed: false, day: day}}

      {:error, error} ->
        Logger.error("Could not record the lens greeting: #{inspect(error)}")
        {:error, :database_error}
    end
  rescue
    e ->
      Logger.error("Could not record the lens greeting: #{Exception.message(e)}")
      {:error, :database_error}
  end

  @impl true
  @doc """
  Take today's greeting back, so the next look is greeted again.

  This is the operator's door (`make g2-intro`), not a lens gesture: a lens that could
  un-greet itself would be able to ask for a second hello, which is the one thing the row
  exists to prevent. Answers `{:ok, %{owed: true, day: <newest remaining>}}`.
  """
  def undo(tenant_id) when is_binary(tenant_id) do
    today = HouseholdDay.today()

    Repo.delete_all(from(g in LensGreeting, where: g.tenant_id == ^tenant_id and g.day == ^today))

    case newest(tenant_id) do
      {:ok, nil} -> {:ok, %{owed: true, day: nil}}
      {:ok, %LensGreeting{day: day}} -> {:ok, %{owed: true, day: day}}
      {:error, reason} -> {:error, reason}
    end
  rescue
    e ->
      Logger.error("Could not take the lens greeting back: #{Exception.message(e)}")
      {:error, :database_error}
  end

  defp newest(tenant_id) do
    {:ok,
     Repo.one(
       from(g in LensGreeting,
         where: g.tenant_id == ^tenant_id,
         order_by: [desc: g.day],
         limit: 1
       )
     )}
  end

  # The pane names its own build; a caller that sends nothing, or sends an empty string,
  # is not a caller claiming to be version `""`.
  defp trim(build) when is_binary(build) do
    case String.trim(build) do
      "" -> nil
      trimmed -> String.slice(trimmed, 0, 32)
    end
  end

  defp trim(_), do: nil

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:microsecond)
end
