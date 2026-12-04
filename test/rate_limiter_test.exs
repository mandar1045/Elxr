defmodule Elxr.RateLimiterTest do
  use ExUnit.Case, async: false
  doctest Elxr.RateLimiter

  alias Elxr.RateLimiter

  setup do
    bucket = {:test, make_ref()}
    on_exit(fn -> RateLimiter.reset(bucket) end)
    {:ok, bucket: bucket}
  end

  test "allows up to capacity then denies", %{bucket: b} do
    for left <- 4..0//-1, do: assert({:allow, ^left} = RateLimiter.hit(b, 5, 1))
    assert {:deny, wait} = RateLimiter.hit(b, 5, 1)
    assert wait > 0 and wait <= 1000
  end

  test "refills over time", %{bucket: b} do
    assert {:allow, 0} = RateLimiter.hit(b, 1, 100)
    assert {:deny, _} = RateLimiter.hit(b, 1, 100)
    Process.sleep(20)
    assert {:allow, 0} = RateLimiter.hit(b, 1, 100)
  end

  test "cost larger than one", %{bucket: b} do
    assert {:allow, 2} = RateLimiter.hit(b, 5, 1, 3)
    assert {:deny, _} = RateLimiter.hit(b, 5, 1, 3)
  end

  test "concurrent hits never overspend", %{bucket: b} do
    results =
      1..50
      |> Task.async_stream(fn _ -> RateLimiter.hit(b, 10, 0.001) end)
      |> Enum.map(fn {:ok, r} -> r end)

    assert Enum.count(results, &match?({:allow, _}, &1)) == 10
  end

  test "denials are emitted as events", %{bucket: b} do
    Elxr.EventCapture.capture([:elxr, :rate_limiter, :deny])
    RateLimiter.hit(b, 1, 1)
    refute_received {:event, _, _, %{bucket: ^b}}
    RateLimiter.hit(b, 1, 1)
    assert_received {:event, _, %{retry_after: wait}, %{bucket: ^b, capacity: 1}}
    assert wait > 0
  end
end
