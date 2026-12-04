defmodule Elxr.SingleFlightTest do
  use ExUnit.Case, async: false
  doctest Elxr.SingleFlight

  import ExUnit.CaptureLog
  alias Elxr.SingleFlight

  test "concurrent calls for one key share a single run" do
    key = make_ref()
    runs = :counters.new(1, [])

    fun = fn ->
      :counters.add(runs, 1, 1)
      Process.sleep(50)
      {:ok, :shared}
    end

    results =
      1..20
      |> Enum.map(fn _ -> Task.async(fn -> SingleFlight.run(key, fun) end) end)
      |> Enum.map(&Task.await/1)

    assert Enum.all?(results, &(&1 == {:ok, :shared}))
    assert :counters.get(runs, 1) == 1
  end

  test "different keys run independently" do
    a = Task.async(fn -> SingleFlight.run({:k, 1}, fn -> 1 end) end)
    b = Task.async(fn -> SingleFlight.run({:k, 2}, fn -> 2 end) end)
    assert Task.await(a) == 1
    assert Task.await(b) == 2
  end

  test "the key runs again once the first call is done" do
    key = make_ref()
    assert 1 = SingleFlight.run(key, fn -> 1 end)
    assert 2 = SingleFlight.run(key, fn -> 2 end)
    assert SingleFlight.in_flight() == []
  end

  test "a crash is reported to every waiter" do
    key = make_ref()

    capture_log(fn ->
      tasks =
        for _ <- 1..3 do
          Task.async(fn ->
            SingleFlight.run(key, fn ->
              Process.sleep(20)
              raise "backend down"
            end)
          end)
        end

      for t <- tasks, do: assert({:error, {:exit, _}} = Task.await(t))
    end)

    assert SingleFlight.in_flight() == []
  end
end
