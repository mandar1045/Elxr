defmodule Elxr.BackoffTest do
  use ExUnit.Case, async: true
  doctest Elxr.Backoff

  alias Elxr.Backoff

  test "exponential with a custom factor" do
    assert Backoff.exponential(10, 3) |> Enum.take(4) == [10, 30, 90, 270]
  end

  test "decorrelated jitter stays between base and max" do
    delays = Backoff.decorrelated_jitter(10, 1_000) |> Enum.take(500)
    assert Enum.all?(delays, &(&1 >= 10 and &1 <= 1_000))
    assert Enum.max(delays) > 100
  end

  test "full jitter never exceeds the original delay" do
    delays = Backoff.constant(100) |> Backoff.full_jitter() |> Enum.take(500)
    assert Enum.all?(delays, &(&1 in 0..100))
    assert length(Enum.uniq(delays)) > 10
  end

  test "randomize spreads within the given fraction" do
    delays = Backoff.constant(1_000) |> Backoff.randomize(0.1) |> Enum.take(500)
    assert Enum.all?(delays, &(&1 in 900..1_100))
  end

  test "max_total stops before the budget is exceeded" do
    assert Backoff.exponential(100) |> Backoff.max_total(1_000) |> Enum.to_list() == [
             100,
             200,
             400
           ]
  end

  test "modifiers compose" do
    delays =
      Backoff.exponential(100)
      |> Backoff.cap(1_000)
      |> Backoff.full_jitter()
      |> Backoff.max_retries(10)
      |> Enum.to_list()

    assert length(delays) == 10
    assert Enum.all?(delays, &(&1 <= 1_000))
  end
end
