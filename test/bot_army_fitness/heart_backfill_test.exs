defmodule BotArmyFitness.HeartBackfillTest do
  @moduledoc """
  A batch of beats from a phone that was out of range.

  The rules a caller depends on, and the one it cannot: a beat that is not a measurement is
  counted, not fatal, because the phone is holding the only copy of a day and one bad row
  must not block the queue behind it.
  """

  use ExUnit.Case, async: true
  @moduletag :handlers

  alias BotArmyFitness.HeartBackfill

  defp beat(at, extra \\ %{}) do
    Map.merge(%{"bpm" => 72, "at" => at, "source" => "nova"}, extra)
  end

  describe "take/1 -- the beats that become rows" do
    test "keeps the order it was given, so a caller can match its queue" do
      {samples, refused} =
        HeartBackfill.take([beat(1_798_131_000.1), beat(1_798_131_000.9)])

      assert refused == 0
      assert Enum.map(samples, & &1.bpm) == [72.0, 72.0]

      assert Enum.map(samples, &DateTime.to_unix(&1.at, :millisecond)) ==
               [1_798_131_000_100, 1_798_131_000_900]
    end

    test "a beat with no instant is refused, never stamped with now" do
      # A live beat that cannot say when it happened IS now. A queued beat cannot be: it is
      # from a run this morning, and filing it under the moment the signal returned would
      # move the run into the afternoon. Measured shape: the Nova always sends `at`, so a
      # beat without one is a bug worth counting rather than a guess worth making.
      {samples, refused} = HeartBackfill.take([beat(nil), beat("yesterday")])

      assert samples == []
      assert refused == 2
    end

    test "a beat that is not a measurement is counted, not fatal" do
      {samples, refused} =
        HeartBackfill.take([
          beat(1_798_131_000.1),
          beat(1_798_131_001.1, %{"bpm" => 0}),
          beat(1_798_131_002.1, %{"contact" => false}),
          "not a beat",
          beat(1_798_131_003.1)
        ])

      assert length(samples) == 2
      assert refused == 3
    end

    test "two beats at one instant are one row, so the store takes the first" do
      {samples, refused} = HeartBackfill.take([beat(1_798_131_000.5), beat(1_798_131_000.5)])

      assert length(samples) == 2
      assert refused == 0
    end

    test "a beat may be days old" do
      # No refusal for age: the whole point of the door is a day that reached the house late.
      {samples, refused} = HeartBackfill.take([beat(1_700_000_000.0)])

      assert length(samples) == 1
      assert refused == 0
    end
  end

  describe "answer/3 -- four counts that add up" do
    test "the beats nobody kept are named as already known" do
      assert HeartBackfill.answer(300, 120, 5) == %{
               "received" => 300,
               "kept" => 120,
               "known" => 175,
               "refused" => 5
             }
    end

    test "an empty batch is four zeros rather than a missing key" do
      assert HeartBackfill.answer(0, 0, 0) == %{
               "received" => 0,
               "kept" => 0,
               "known" => 0,
               "refused" => 0
             }
    end

    test "nothing is dropped in silence: the four counts always add up" do
      %{"received" => received, "kept" => kept, "known" => known, "refused" => refused} =
        HeartBackfill.answer(17, 9, 3)

      assert kept + known + refused == received
    end
  end

  describe "paused/1 -- dropped on purpose" do
    test "no count claims a row, because no row was attempted" do
      # Measured on air: the first version answered `kept: 0, known: 1` for one beat while
      # the switch was off, which the caller reads as "already stored".
      assert HeartBackfill.paused(4) == %{
               "received" => 4,
               "kept" => 0,
               "known" => 0,
               "refused" => 0,
               "paused" => true
             }
    end
  end

  test "one call carries at most 300 beats" do
    assert HeartBackfill.max_beats() == 300
  end
end
