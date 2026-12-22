defmodule BotArmyFitness.Schemas.LensGreeting do
  @moduledoc """
  One row: the glasses greeted her on this day.

  A greeting is not a workout and does not belong in the log — nothing was lifted. It is
  a fact about the *morning*: the first look of the day, already spent. The row exists so
  that the second look is quiet, and it is keyed by the household's day
  (`BotArmyFitness.HouseholdDay`) rather than by UTC, because the greeting is owed when
  she wakes up, not when Greenwich does.

  `build` is the pane version that did the greeting, or `nil` when the caller did not say.
  It decides nothing; it is there so a row can be read by a person later and still mean
  what it meant.
  """

  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, Ecto.UUID, autogenerate: true}

  schema "lens_greetings" do
    field(:tenant_id, Ecto.UUID)
    field(:day, :date)
    field(:build, :string)

    timestamps()
  end

  @doc false
  def changeset(greeting, attrs) do
    greeting
    |> cast(attrs, [:tenant_id, :day, :build])
    |> validate_required([:tenant_id, :day])
    |> unique_constraint([:tenant_id, :day])
  end
end
