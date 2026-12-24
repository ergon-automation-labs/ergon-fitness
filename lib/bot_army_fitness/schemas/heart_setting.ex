defmodule BotArmyFitness.Schemas.HeartSetting do
  @moduledoc """
  One row: whether this house wants its heart rate kept all day.

  The switch lives in a table rather than in memory because it is a promise to the person
  wearing the strap: a pause that a deploy could undo is not a pause. There is one row per
  tenant, and no row means **on** -- this bot started keeping before there was a switch, so
  the state of a house that has never touched it is the state it was already in.

  `paused_at` is not a decision, it is a witness: it lets a reader say when the pause
  started, which is the first question after "why is the gap there".
  """

  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, Ecto.UUID, autogenerate: true}

  schema "heart_settings" do
    field(:tenant_id, Ecto.UUID)
    field(:keep, :boolean, default: true)
    field(:paused_at, :utc_datetime_usec)

    timestamps()
  end

  @doc false
  def changeset(setting, attrs) do
    setting
    |> cast(attrs, [:tenant_id, :keep, :paused_at])
    |> validate_required([:tenant_id, :keep])
    |> unique_constraint([:tenant_id])
  end
end
