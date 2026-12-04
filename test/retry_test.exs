defmodule Elxr.RetryTest do
  use ExUnit.Case, async: true
  doctest Elxr.Retry

  alias Elxr.Retry

  test "retries until success" do
    counter = :counters.new(1, [])

    fun = fn ->
      :counters.add(counter, 1, 1)
      if :counters.get(counter, 1) < 3, do: {:error, :again}, else: {:ok, :yes}
    end

    assert {:ok, :yes} = Retry.run(fun, attempts: 3, base_delay: 1)
  end

  test "stops early when retry_if returns false" do
    counter = :counters.new(1, [])

    fun = fn ->
      :counters.add(counter, 1, 1)
      {:error, :fatal}
    end

    assert {:error, :fatal} = Retry.run(fun, attempts: 5, retry_if: &(&1 != :fatal))
    assert :counters.get(counter, 1) == 1
  end

  test "on_retry is called for each retry" do
    parent = self()

    Retry.run(fn -> {:error, :x} end,
      attempts: 3,
      base_delay: 1,
      on_retry: fn n, _reason, _delay -> send(parent, {:retry, n}) end
    )

    assert_received {:retry, 1}
    assert_received {:retry, 2}
    refute_received {:retry, 3}
  end

  test "ceiling grows exponentially and is capped" do
    assert Enum.map(1..6, &Retry.ceiling(&1, 100, 1_000)) == [100, 200, 400, 800, 1_000, 1_000]
  end
end
