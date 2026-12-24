defmodule FitnessBot.Release do
  @moduledoc """
  Release tasks for the Fitness bot.

  There are **two** databases, so there are two migrations, and they are not the same
  promise:

      /path/to/fitness_bot/bin/fitness_bot eval 'FitnessBot.Release.migrate()'

  `migrate/0` is what Salt calls during deployment, before the bot starts.

  ## The ledger must migrate, or nothing starts

  `BotArmyFitness.Repo` holds the workouts, gear, sessions and settings. A bot that starts
  against a schema it does not understand writes wrong rows, so a failure here fails the
  deploy. It goes through the shared runner, which also owns the runtime library's
  migrations and the two version tables.

  ## The series cluster is attempted, never required

  `BotArmyFitness.SeriesRepo` is a second server (the Timescale cluster), and it has its own
  version table (`series_migrations`, `priv: "priv/series"`) so a `mix ecto.migrate` on one
  can never run the other's DDL. The shared runner only looks in `priv/repo/migrations`, so
  it has never touched this repo -- which is why on 2026-12-24 `hr_samples` had to be
  created by hand on the running cluster, and why eir asked what would happen to a rebuilt
  one: nothing. It would come up without the table, and every all-day beat would be refused
  until somebody noticed.

  It is attempted here so a rebuilt cluster heals itself at the next deploy, and it does
  **not** fail the deploy, because the two failures are not equal: the bot without the
  series cluster still answers every door and refuses only the all-day keep, while a deploy
  blocked by an unreachable time-series host stays on the old version and loses the same
  beats anyway. The failure is printed in full rather than swallowed, and
  `migrate_series/0` can be run alone by an operator.
  """

  alias BotArmyLibraryRuntime.Ecto.MigrationRunner

  @app :bot_army_fitness

  @doc """
  Run both migrations. The ledger's outcome decides; the series cluster's is reported.
  """
  def migrate do
    with :ok <- migrate_ledger() do
      migrate_series()
    end
  end

  @doc "The ledger: workouts, gear, sessions, settings. Fails the deploy when it fails."
  def migrate_ledger do
    MigrationRunner.run(
      repo_module: BotArmyFitness.Repo,
      app_module: @app
    )
  end

  @doc """
  The time-series cluster: `hr_beats` and `hr_samples`.

  Always answers `:ok` -- see the moduledoc for why a series failure is reported rather
  than raised. The line it prints is the evidence a reader has.
  """
  def migrate_series do
    case series_path() do
      nil ->
        IO.puts("✗ [series] no priv/series/migrations in this release; nothing to run")
        :ok

      path ->
        run_series(path)
    end
  end

  defp run_series(path) do
    result =
      Ecto.Migrator.with_repo(BotArmyFitness.SeriesRepo, fn repo ->
        Ecto.Migrator.run(repo, path, :up, all: true)
      end)

    case result do
      {:ok, run, _apps} ->
        IO.puts("✓ [series] #{length(run)} migrations up")
        :ok

      {:error, reason} ->
        IO.puts("""
        ✗ [series] migrations did NOT run: #{inspect(reason)}

          The bot will start and answer every door except the all-day heart keep, which
          refuses with `series_unavailable` until this succeeds. Run it by hand once the
          cluster answers:

            bin/fitness_bot eval 'FitnessBot.Release.migrate_series()'
        """)

        :ok
    end
  end

  # `Application.app_dir/2` works in dev and in a release; the fallback walks the release's
  # lib directory for the packaged app, the same two strategies the shared runner uses.
  defp series_path do
    local = Application.app_dir(@app, "priv/series/migrations")

    if File.dir?(local) do
      local
    else
      packaged(:code.lib_dir(@app))
    end
  rescue
    _ -> nil
  end

  defp packaged({:error, _}), do: nil

  defp packaged(dir) when is_list(dir) do
    path = Path.join(dir, "priv/series/migrations")
    if File.dir?(path), do: path
  end
end
