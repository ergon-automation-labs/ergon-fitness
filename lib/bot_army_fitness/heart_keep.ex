defmodule BotArmyFitness.HeartKeep do
  @moduledoc """
  Whether this house wants its heart rate kept all day.

  The switch is asked once per second, so it cannot be a database read per beat: the answer
  is cached in `:persistent_term` and the database is the state, not the cache. A write
  lands in `heart_settings` first and only then changes the cache, so a restart re-reads the
  same answer and a failed write leaves the switch where it was rather than where the caller
  wished it were.

  ## Pausing stops the keeping, not the measuring

  `off` means "no new all-day rows". A live session still scores from the beats it is
  given, because the score is built from what the session is handed rather than from this
  table, and pausing a diary must not turn a workout into a zero. That separation is the
  whole reason the switch is here and not on the session.

  ## What is already kept stays kept

  Pausing does not delete, and nothing in this module deletes. Taking a day back is
  `fitness.heart.forget`, which is a separate and deliberate act by the person the beats
  belong to.
  """

  require Logger

  import Ecto.Query

  alias BotArmyFitness.Repo
  alias BotArmyFitness.Schemas.HeartSetting

  @doc """
  Is keeping on for this tenant? `{:ok, true}` for a house that has never decided.

  A read that fails answers `{:error, :database_error}` rather than `true`: quietly keeping
  a stream someone asked to stop is the wrong way to be wrong, and the caller (one beat)
  drops it. A read that fails does **not** turn keeping on either -- an outage is not a
  decision.
  """
  @spec on?(String.t()) :: {:ok, boolean()} | {:error, term()}
  def on?(tenant_id) when is_binary(tenant_id) do
    case :persistent_term.get({__MODULE__, tenant_id}, :unset) do
      :unset -> load(tenant_id)
      cached -> {:ok, cached}
    end
  end

  @doc """
  The switch as it currently stands, with the time it was last moved.

  `{:ok, %{on: true, since: nil}}` for a house that has never touched it: `since` is `nil`
  because nothing was ever paused, and that is a different fact from "paused since never".
  """
  @spec state(String.t()) :: {:ok, map()} | {:error, term()}
  def state(tenant_id) when is_binary(tenant_id) do
    case row(tenant_id) do
      {:ok, nil} -> {:ok, %{"on" => true, "since" => nil}}
      {:ok, %HeartSetting{keep: keep, paused_at: at}} -> {:ok, %{"on" => keep, "since" => at}}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Move the switch. Answers the state it leaves behind.

  `since` is stamped when the switch is turned **off** and cleared when it is turned on:
  the pause is the thing worth dating.
  """
  @spec put(String.t(), boolean()) :: {:ok, map()} | {:error, term()}
  def put(tenant_id, on) when is_binary(tenant_id) and is_boolean(on) do
    now = DateTime.utc_now() |> DateTime.truncate(:microsecond)
    paused_at = if on, do: nil, else: now

    changeset =
      HeartSetting.changeset(
        %HeartSetting{id: Ecto.UUID.generate()},
        %{"tenant_id" => tenant_id, "keep" => on, "paused_at" => paused_at}
      )

    case Repo.insert(changeset,
           on_conflict: [set: [keep: on, paused_at: paused_at, updated_at: now]],
           conflict_target: [:tenant_id]
         ) do
      {:ok, %HeartSetting{keep: keep, paused_at: at}} ->
        :persistent_term.put({__MODULE__, tenant_id}, keep)
        {:ok, %{"on" => keep, "since" => at}}

      {:error, error} ->
        Logger.error("Could not move the heart switch: #{inspect(error)}")
        {:error, :database_error}
    end
  rescue
    e ->
      Logger.error("Could not move the heart switch: #{Exception.message(e)}")
      {:error, :database_error}
  end

  @doc """
  Forget the cached answer for a tenant, so the next beat re-reads it.

  Not called by the doors -- `put/2` writes the cache itself -- but by a test, and by an
  operator who changed the row by hand and wants the running node to notice.
  """
  @spec forget_cache(String.t()) :: :ok
  def forget_cache(tenant_id) when is_binary(tenant_id) do
    :persistent_term.erase({__MODULE__, tenant_id})
    :ok
  end

  defp load(tenant_id) do
    case row(tenant_id) do
      {:ok, nil} ->
        :persistent_term.put({__MODULE__, tenant_id}, true)
        {:ok, true}

      {:ok, %HeartSetting{keep: keep}} ->
        :persistent_term.put({__MODULE__, tenant_id}, keep)
        {:ok, keep}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp row(tenant_id) do
    {:ok,
     Repo.one(
       from(s in HeartSetting,
         where: s.tenant_id == ^tenant_id,
         limit: 1
       )
     )}
  rescue
    e ->
      Logger.error("Could not read the heart switch: #{Exception.message(e)}")
      {:error, :database_error}
  end
end
