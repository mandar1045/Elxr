defmodule Elxr.AdaptiveLimitTest do
  use ExUnit.Case, async: false

  alias Elxr.AdaptiveLimit

  defp start(opts) do
    name = :"adaptive_#{System.unique_integer([:positive])}"
    start_supervised!({AdaptiveLimit, Keyword.put(opts, :name, name)})
    name
  end

  defp sync(name), do: AdaptiveLimit.stats(name)

  test "fast successes raise the limit" do
    name = start(initial: 2, target_latency: 100)
    for _ <- 1..20, do: AdaptiveLimit.call(name, fn -> {:ok, :fast} end)
    assert %{limit: limit} = sync(name)
    assert limit > 2
  end

  test "failures cut the limit, but never below min" do
    name = start(initial: 10, min: 3)
    for _ <- 1..50, do: AdaptiveLimit.call(name, fn -> {:error, :down} end)
    assert %{limit: 3} = sync(name)
  end

  test "slow calls count as overload" do
    name = start(initial: 10, target_latency: 5)
    AdaptiveLimit.call(name, fn -> Process.sleep(20) && {:ok, :slow} end)
    assert %{limit: 9} = sync(name)
  end

  test "calls over the limit are rejected" do
    name = start(initial: 1)
    parent = self()

    holder =
      Task.async(fn ->
        AdaptiveLimit.call(name, fn ->
          send(parent, :holding)
          receive do: (:go -> {:ok, :held})
        end)
      end)

    assert_receive :holding
    assert {:error, :limit_exceeded} = AdaptiveLimit.call(name, fn -> {:ok, :nope} end)
    send(holder.pid, :go)
    assert {:ok, :held} = Task.await(holder)
  end

  test "exceptions release the slot and count as failures" do
    name = start(initial: 5)
    assert_raise RuntimeError, fn -> AdaptiveLimit.call(name, fn -> raise "boom" end) end
    assert %{limit: 4, in_flight: 0} = sync(name)
  end

  test "limit changes are emitted as events" do
    Elxr.EventCapture.capture([:elxr, :adaptive_limit, :change])
    name = start(initial: 10)
    AdaptiveLimit.call(name, fn -> {:error, :down} end)
    sync(name)
    assert_received {:event, _, %{limit: 9}, %{name: ^name, reason: :decrease}}
  end
end
