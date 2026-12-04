defmodule Elxr.HedgeTest do
  use ExUnit.Case, async: false
  doctest Elxr.Hedge

  alias Elxr.Hedge

  # The first copy is slow, later copies are fast.
  defp slow_then_fast(counter) do
    fn ->
      if :atomics.add_get(counter, 1, 1) == 1 do
        Process.sleep(500)
        {:ok, :slow}
      else
        {:ok, :fast}
      end
    end
  end

  test "a slow call is beaten by its hedge" do
    Elxr.EventCapture.capture([:elxr, :hedge, :hedged])
    counter = :atomics.new(1, [])
    started = System.monotonic_time(:millisecond)

    assert {:ok, :fast} = Hedge.run(slow_then_fast(counter), delay: 20)
    assert System.monotonic_time(:millisecond) - started < 300
    assert_received {:event, _, %{copy: 2}, _}
  end

  test "a fast call is not hedged" do
    Elxr.EventCapture.capture([:elxr, :hedge, :hedged])
    assert {:ok, 1} = Hedge.run(fn -> {:ok, 1} end, delay: 50)
    refute_received {:event, _, _, _}
  end

  test "an early failure starts the next copy right away" do
    counter = :counters.new(1, [])

    fun = fn ->
      :counters.add(counter, 1, 1)
      if :counters.get(counter, 1) == 1, do: {:error, :flaky}, else: {:ok, :second}
    end

    assert {:ok, :second} = Hedge.run(fun, delay: 1_000)
  end

  test "returns the last error when every copy fails" do
    assert {:error, :nope} = Hedge.run(fn -> {:error, :nope} end, delay: 5, max_copies: 3)
  end

  test "gives up at the timeout" do
    assert {:error, :timeout} = Hedge.run(fn -> Process.sleep(1_000) end, delay: 5, timeout: 30)
  end
end
