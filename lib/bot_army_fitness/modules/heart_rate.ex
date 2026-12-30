defmodule BotArmyFitness.Modules.HeartRate do
  @moduledoc """
  The heart rate module: what her heart is doing now, in one call.

  ## Why this exists beside the doors that already answer

  Three subjects already read the same rows and none of them answers "now":

    * `fitness.hr.series` needs a session id -- it is the evidence for one workout
    * `fitness.hr.graph` needs a session id and a bucket width -- it is a curve to draw
    * `fitness.heart.day` needs a date -- a date is what you ask after the fact

  A caller that wants the last minute of a pulse -- the glasses, the bridge, another bot
  deciding whether to speak -- had to know which of those to ask and what a session was.
  This is that call: no id, no date, one window, one shape.

  ## A module, not another door

  A door is a subject. A module is a name, a shape, and a capability the registry can find.
  The registry already indexes `capabilities` declared on a subject (this is how
  `bot_army.registry.capabilities.find` knows that `gtd` can do `context.summary`), so
  declaring `"heart_rate"` here is what makes the reading discoverable without a reader
  being told the subject in advance.

  ## The unit of a heartbeat is one second

  `expected_beats` is the window in seconds, because the strap notifies once a second. A
  reader that sees `beats: 12` in a sixty-second window has found a dropout or a strap
  notified at a fifth of its rate -- both facts worth seeing, and neither one visible in an
  average. `stale` is `age_s` past fifteen seconds: a pulse older than three missed beats is
  history, not a reading, and a surface that drew it as "now" would be lying.
  """

  alias BotArmyFitness.HeartDay.Series
  alias BotArmyLibraryCore.Tenant

  @name "heart_rate"
  @subject "fitness.module.heart_rate"
  @list_subject "fitness.module.list"
  @version "1"

  @default_window_s 60
  @max_window_s 3600
  @stale_after_s 15

  @doc "The module's name, as a capability and as a word in a list."
  def name, do: @name

  @doc "The subject that answers the snapshot."
  def subject, do: @subject

  @doc "Every subject this module serves."
  def subjects, do: [@subject, @list_subject]

  @doc """
  What this module is, for a caller that found it and has to decide whether to use it.

  The field list is part of the answer rather than documentation only: a bridge that
  caches modules needs to know the shape it is about to cache.
  """
  def describe do
    %{
      "module" => @name,
      "version" => @version,
      "description" =>
        "What her heart is doing now, from the all-day stream: bpm over a window, how many " <>
          "beats it was computed from, and how long ago the strap last spoke.",
      "capabilities" => [@name],
      "subjects" => subjects(),
      "request" => %{
        "window_s" => "integer, optional, default #{@default_window_s}, max #{@max_window_s}"
      },
      "answer" => %{
        "module" => @name,
        "version" => @version,
        "window_s" => "integer",
        "unit" => "bpm",
        "bpm" => %{"avg" => "number | null", "min" => "number | null", "max" => "number | null"},
        "beats" => "integer, rows in the window",
        "expected_beats" => "integer, the window in seconds at the strap's 1 Hz",
        "last_beat_at" => "iso8601 | null",
        "age_s" => "number | null",
        "stale" => "boolean, true when no beat arrived for fifteen seconds",
        "source" => ~s("strap" when there are beats, "none" when there are not)
      }
    }
  end

  @doc "The modules this bot exposes. One today; the list is what makes a second one free."
  def list, do: [describe()]

  @doc """
  The snapshot: one call, one answer.

  `opts` may carry `"window_s"`/`:window_s`. A window wider than an hour is clamped rather
  than refused, because the honest answer to "the last two days" from a stream with a
  15-second staleness rule is still the last hour; anything outside `1..3600` is a mistake
  and is `{:error, {:bad_window, value}}`.
  """
  @spec snapshot(map() | keyword()) :: {:ok, map()} | {:error, term()}
  def snapshot(opts \\ []) do
    with {:ok, window_s} <- window_seconds(opts),
         {:ok, reading} <- Series.now(Tenant.default_tenant_id(), window_s) do
      {:ok, reading |> shape(window_s) |> Map.merge(header(window_s))}
    end
  end

  @doc """
  The pure part: rows in, one answer out.

  Kept separate from the query so the shape can be tested against a strap that reports at
  0.2 Hz, or not at all, without a database.
  """
  def shape(reading, window_s) when is_map(reading) and is_integer(window_s) do
    case reading do
      %{"beats" => 0} ->
        %{
          "bpm" => nil,
          "beats" => 0,
          "expected_beats" => window_s,
          "last_beat_at" => nil,
          "age_s" => nil,
          "stale" => true,
          "source" => "none"
        }

      %{"beats" => beats} = r ->
        age_s = r["age_s"] && round(r["age_s"])

        %{
          "bpm" => %{
            "avg" => round_half(r["avg"]),
            "min" => round_half(r["min"]),
            "max" => round_half(r["max"])
          },
          "beats" => beats,
          "expected_beats" => window_s,
          "last_beat_at" => r["last_beat_at"],
          "age_s" => age_s,
          "stale" => age_s == nil or age_s > @stale_after_s,
          "source" => "strap"
        }
    end
  end

  defp header(window_s) do
    %{"module" => @name, "version" => @version, "window_s" => window_s, "unit" => "bpm"}
  end

  defp window_seconds(opts) when is_list(opts), do: window_value(Keyword.get(opts, :window_s))

  defp window_seconds(opts) when is_map(opts),
    do: window_value(Map.get(opts, "window_s", Map.get(opts, :window_s)))

  defp window_value(nil), do: {:ok, @default_window_s}
  defp window_value(n) when is_integer(n) and n in 1..@max_window_s, do: {:ok, n}

  # A wider window is clamped, not refused: an hour is still the last hour of a stream
  # that calls fifteen seconds of silence stale, and refusing would make the caller guess.
  defp window_value(n) when is_integer(n) and n > @max_window_s, do: {:ok, @max_window_s}

  defp window_value(n) when is_binary(n) do
    case Integer.parse(n) do
      {int, ""} -> window_value(int)
      _ -> {:error, {:bad_window, n}}
    end
  end

  defp window_value(other), do: {:error, {:bad_window, other}}

  defp round_half(nil), do: nil
  defp round_half(number), do: round(number * 10) / 10
end
