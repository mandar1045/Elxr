defmodule Elxr.RetryTest do
  use ExUnit.Case, async: false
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

  test "retries and exhaustion are emitted as events" do
    Elxr.EventCapture.capture([[:elxr, :retry, :retry], [:elxr, :retry, :exhausted]])
    reason = {:unique, make_ref()}
    Retry.run(fn -> {:error, reason} end, attempts: 3, base_delay: 1)

    assert_received {:event, [:elxr, :retry, :retry], %{attempt: 1}, %{reason: ^reason}}
    assert_received {:event, [:elxr, :retry, :retry], %{attempt: 2}, %{reason: ^reason}}
    assert_received {:event, [:elxr, :retry, :exhausted], %{attempts: 3}, %{reason: ^reason}}
  end

  test "stopping early via retry_if is not reported as exhausted" do
    Elxr.EventCapture.capture([:elxr, :retry, :exhausted])
    reason = {:fatal, make_ref()}
    Retry.run(fn -> {:error, reason} end, attempts: 3, retry_if: fn _ -> false end)
    refute_received {:event, _, _, %{reason: ^reason}}
  end

  test "uses a custom backoff stream" do
    parent = self()
    backoff = Elxr.Backoff.linear(1, 2)

    Retry.run(fn -> {:error, :x} end,
      attempts: 4,
      backoff: backoff,
      on_retry: fn n, _, delay -> send(parent, {n, delay}) end
    )

    assert_received {1, 1}
    assert_received {2, 3}
    assert_received {3, 5}
    refute_received {4, _}
  end

  test "stops when the backoff stream runs out" do
    counter = :counters.new(1, [])

    fun = fn ->
      :counters.add(counter, 1, 1)
      {:error, :x}
    end

    Retry.run(fun, attempts: 10, backoff: Elxr.Backoff.constant(1) |> Elxr.Backoff.max_retries(2))
    assert :counters.get(counter, 1) == 3
  end
end
