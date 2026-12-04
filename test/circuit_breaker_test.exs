defmodule Elxr.CircuitBreakerTest do
  use ExUnit.Case, async: false

  alias Elxr.CircuitBreaker

  setup do
    name = :"breaker_#{System.unique_integer([:positive])}"
    start_supervised!({CircuitBreaker, name: name, threshold: 3, reset_after: 30})
    {:ok, name: name}
  end

  defp fail(name), do: CircuitBreaker.call(name, fn -> {:error, :down} end)
  defp succeed(name), do: CircuitBreaker.call(name, fn -> {:ok, :up} end)

  test "opens after threshold failures", %{name: n} do
    for _ <- 1..3, do: assert({:error, :down} = fail(n))
    # casts are async; a sync call orders after them
    assert CircuitBreaker.state(n) == :open
    assert {:error, :circuit_open} = succeed(n)
  end

  test "success resets the failure count", %{name: n} do
    fail(n)
    fail(n)
    succeed(n)
    fail(n)
    assert CircuitBreaker.state(n) == :closed
  end

  test "half-open trial closes on success", %{name: n} do
    for _ <- 1..3, do: fail(n)
    Process.sleep(40)
    assert CircuitBreaker.state(n) == :half_open
    assert {:ok, :up} = succeed(n)
    assert CircuitBreaker.state(n) == :closed
  end

  test "half-open trial reopens on failure", %{name: n} do
    for _ <- 1..3, do: fail(n)
    Process.sleep(40)
    assert {:error, :down} = fail(n)
    assert CircuitBreaker.state(n) == :open
  end

  test "exceptions count as failures", %{name: n} do
    assert {:error, %RuntimeError{}} = CircuitBreaker.call(n, fn -> raise "kaboom" end)
  end

  test "reset/1 closes the circuit", %{name: n} do
    for _ <- 1..3, do: fail(n)
    :ok = CircuitBreaker.reset(n)
    assert CircuitBreaker.state(n) == :closed
  end

  test "state changes are emitted as events", %{name: n} do
    parent = self()
    id = make_ref()

    Elxr.Events.attach(id, [:elxr, :circuit_breaker, :state_change], fn _, _, meta ->
      if meta.name == n, do: send(parent, {meta.from, meta.to})
    end)

    on_exit(fn -> Elxr.Events.detach(id) end)

    for _ <- 1..3, do: fail(n)
    CircuitBreaker.state(n)
    assert_received {:closed, :open}

    Process.sleep(40)
    succeed(n)
    CircuitBreaker.state(n)
    assert_received {:open, :half_open}
    assert_received {:half_open, :closed}
  end

  test "success_threshold needs several good trials to close" do
    name = :"breaker_st_#{System.unique_integer([:positive])}"

    start_supervised!(
      {CircuitBreaker, name: name, threshold: 1, reset_after: 20, success_threshold: 3},
      id: :st
    )

    fail(name)
    Process.sleep(30)

    succeed(name)
    succeed(name)
    assert CircuitBreaker.state(name) == :half_open
    succeed(name)
    assert CircuitBreaker.state(name) == :closed
  end

  test "a failure during half-open trials reopens the circuit" do
    name = :"breaker_st_#{System.unique_integer([:positive])}"

    start_supervised!(
      {CircuitBreaker, name: name, threshold: 1, reset_after: 20, success_threshold: 3},
      id: :st2
    )

    fail(name)
    Process.sleep(30)
    succeed(name)
    fail(name)
    assert CircuitBreaker.state(name) == :open
  end

  describe "failure-rate mode" do
    setup do
      name = :"breaker_rate_#{System.unique_integer([:positive])}"

      start_supervised!(
        {CircuitBreaker,
         name: name, failure_rate: 0.5, window: 10, min_calls: 4, reset_after: 20},
        id: :rate
      )

      {:ok, rate_name: name}
    end

    test "interleaved failures open the circuit once the rate is reached", %{rate_name: n} do
      succeed(n)
      fail(n)
      succeed(n)
      assert CircuitBreaker.state(n) == :closed
      fail(n)
      assert CircuitBreaker.state(n) == :open
    end

    test "waits for min_calls before judging", %{rate_name: n} do
      fail(n)
      fail(n)
      fail(n)
      assert CircuitBreaker.state(n) == :closed
    end

    test "old successes slide out of the window", %{rate_name: n} do
      # 10 successes fill the window; each failure pushes one out.
      for _ <- 1..10, do: succeed(n)
      for _ <- 1..4, do: fail(n)
      assert CircuitBreaker.state(n) == :closed
      # window is now 5 successes and 5 failures: 50%, even though only
      # 5 of all 15 calls failed
      fail(n)
      assert CircuitBreaker.state(n) == :open
    end

    test "half-open still closes on a good trial", %{rate_name: n} do
      for _ <- 1..4, do: fail(n)
      Process.sleep(30)
      succeed(n)
      assert CircuitBreaker.state(n) == :closed
    end
  end
end
