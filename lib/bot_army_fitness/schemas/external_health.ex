defmodule BotArmyFitness.Schemas.ExternalHealth do
  @moduledoc """
  One measurement from a source outside this house.

  Kept apart from the local series on purpose. A step count from Google is not a
  beat from her ring: one is a claim by a cloud about a day, the other is a
  sample by a device about a minute, and a table that mixes them invites an
  average of things that were never the same kind of thing.

  `value` holds the upstream payload unchanged. The alternative — a column per
  metric — would have this file grow a migration every time a phone learns a new
  trick, and would throw away the parts of the answer nobody models yet.
  """

  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, Ecto.UUID, autogenerate: true}

  schema "external_health" do
    field(:tenant_id, Ecto.UUID)
    field(:metric, :string)
    field(:source, :string, default: "google_health")
    field(:value, :map)
    field(:measured_at, :utc_datetime_usec)

    timestamps()
  end

  @doc false
  def changeset(row, attrs) do
    row
    |> cast(attrs, [:tenant_id, :metric, :source, :value, :measured_at])
    |> validate_required([:tenant_id, :metric, :value, :measured_at])
    |> validate_length(:metric, min: 1, max: 64)
    |> foreign_key_constraint(:tenant_id)
    |> unique_constraint([:tenant_id, :metric, :source, :measured_at],
      name: :external_health_tenant_id_metric_source_measured_at_index
    )
  end
end
