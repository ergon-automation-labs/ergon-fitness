defmodule BotArmyFitness.HouseStop do
  @moduledoc """
  Her stop, carried to the house that keeps it.

  wife_care owns the stop: it silences the voices and only she can lift it alone. This
  module asks for it and answers `:ok` only when the house says the stop is in place.
  """

  @callback call() :: :ok | {:error, term()}

  @subject "wife_care.control_panel.subject_reply"
  @body %{"kind" => "stop", "text" => "Log Out on the glasses"}

  def call, do: impl().call()

  defp impl, do: Application.get_env(:bot_army_fitness, :house_stop, __MODULE__.Nats)

  @doc "Whether a reply says the stop is in place. Anything unclear is a no."
  def heard({:ok, %{body: body}}), do: heard({:ok, body})

  def heard({:ok, body}) when is_binary(body) do
    case Jason.decode(body) do
      {:ok, decoded} -> heard({:ok, decoded})
      {:error, _} -> {:error, :unreadable}
    end
  end

  def heard({:ok, %{"ok" => true, "data" => %{"window" => %{"paused" => true}}}}), do: :ok
  def heard({:ok, _}), do: {:error, :not_confirmed}
  def heard({:error, reason}), do: {:error, reason}
  def heard(other), do: {:error, other}

  defmodule Nats do
    @moduledoc false
    @behaviour BotArmyFitness.HouseStop

    # Two tries inside the eight seconds a lens waits for its answer.
    @impl true
    def call do
      {subject, body} = BotArmyFitness.HouseStop.message()

      subject
      |> BotArmyLibraryRuntime.NATS.Publisher.request(body, timeout_ms: 3_000, max_retries: 1)
      |> BotArmyFitness.HouseStop.heard()
    catch
      :exit, reason -> {:error, reason}
    end
  end

  @doc false
  def message, do: {@subject, @body}
end
