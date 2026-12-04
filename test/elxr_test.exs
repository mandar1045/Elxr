defmodule ElxrTest do
  use ExUnit.Case, async: false
  doctest Elxr

  alias Elxr.{CircuitBreaker, RateLimiter}

  test "protect/2 denies when the rate limit is exhausted" do
    bucket = {:protect, make_ref()}
    assert {:ok, 1} = Elxr.protect(fn -> {:ok, 1} end, rate_limit: {bucket, 1, 1})
    assert {:error, :rate_limited} = Elxr.protect(fn -> {:ok, 1} end, rate_limit: {bucket, 1, 1})
    RateLimiter.reset(bucket)
  end

  test "protect/2 combines breaker and retry" do
    name = :"protect_breaker_#{System.unique_integer([:positive])}"
    start_supervised!({CircuitBreaker, name: name, threshold: 10})
    counter = :counters.new(1, [])

    fun = fn ->
      :counters.add(counter, 1, 1)
      if :counters.get(counter, 1) < 3, do: {:error, :flaky}, else: {:ok, :finally}
    end

    assert {:ok, :finally} = Elxr.protect(fun, breaker: name, retry: [attempts: 5, base_delay: 1])
    assert :counters.get(counter, 1) == 3
    assert CircuitBreaker.state(name) == :closed
  end
end
