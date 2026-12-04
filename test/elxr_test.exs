defmodule ElxrTest do
  use ExUnit.Case, async: false
  doctest Elxr

  alias Elxr.{Bulkhead, CircuitBreaker, RateLimiter}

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

  test "protect/2 times out slow attempts and opens the breaker" do
    name = :"protect_timeout_#{System.unique_integer([:positive])}"
    start_supervised!({CircuitBreaker, name: name, threshold: 2})
    slow = fn -> Process.sleep(1_000) end

    assert {:error, :timeout} = Elxr.protect(slow, breaker: name, timeout: 10)
    assert {:error, :timeout} = Elxr.protect(slow, breaker: name, timeout: 10)
    assert CircuitBreaker.state(name) == :open
    assert {:error, :circuit_open} = Elxr.protect(slow, breaker: name, timeout: 10)
  end

  test "protect/2 goes through the bulkhead" do
    name = :"protect_bulkhead_#{System.unique_integer([:positive])}"
    start_supervised!({Bulkhead, name: name, max_concurrent: 1})
    parent = self()

    holder =
      Task.async(fn ->
        Elxr.protect(
          fn ->
            send(parent, :holding)
            receive do: (:go -> {:ok, :held})
          end,
          bulkhead: name
        )
      end)

    assert_receive :holding
    assert {:error, :bulkhead_full} = Elxr.protect(fn -> {:ok, :no} end, bulkhead: name)
    send(holder.pid, :go)
    assert {:ok, :held} = Task.await(holder)
  end

  test "protect/2 falls back when retries are exhausted" do
    assert {:ok, :cached} =
             Elxr.protect(fn -> {:error, :down} end,
               retry: [attempts: 2, base_delay: 1],
               fallback: {:ok, :cached}
             )
  end

  test "protect/2 falls back when rate limited" do
    bucket = {:protect_fallback, make_ref()}
    opts = [rate_limit: {bucket, 1, 1}, fallback: fn reason -> {:ok, reason} end]
    assert {:ok, :real} = Elxr.protect(fn -> {:ok, :real} end, opts)
    assert {:ok, :rate_limited} = Elxr.protect(fn -> {:ok, :real} end, opts)
    RateLimiter.reset(bucket)
  end
end
