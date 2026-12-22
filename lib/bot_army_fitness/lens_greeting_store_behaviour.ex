defmodule BotArmyFitness.LensGreetingStoreBehaviour do
  @moduledoc """
  Behaviour for LensGreetingStore so the greeting doors can be tested without a database.

  Three questions, and each one is answered with the state it just produced rather than an
  acknowledgement: `owed?/1`, `mark/2` and `undo/1` all answer `{:ok, %{owed: _, day: _}}`,
  so a caller prints what the bot now believes instead of guessing.
  """

  @typedoc "Whether the welcome is owed, and the last day it was given (or `nil`)."
  @type state :: %{owed: boolean(), day: Date.t() | nil}

  @callback owed?(binary) :: {:ok, state} | {:error, term}
  @callback mark(binary, String.t() | nil) :: {:ok, state} | {:error, term}
  @callback undo(binary) :: {:ok, state} | {:error, term}
end
