defmodule Elxr.TimeoutTest do
  use ExUnit.Case, async: true
  doctest Elxr.Timeout

  alias Elxr.Timeout

  test "returns the function's result when it is fast enough" do
    assert :plain = Timeout.run(fn -> :plain end, 100)
    assert {:error, :from_fun} = Timeout.run(fn -> {:error, :from_fun} end, 100)
  end

  test "kills the work when it is too slow" do
    parent = self()

    assert {:error, :timeout} =
             Timeout.run(
               fn ->
                 send(parent, {:worker, self()})
                 Process.sleep(:infinity)
               end,
               20
             )

    assert_receive {:worker, pid}
    refute Process.alive?(pid)
  end

  test "exceptions come back as errors" do
    assert {:error, %ArgumentError{}} = Timeout.run(fn -> raise ArgumentError end, 100)
  end

  test "exits come back as errors and do not crash the caller" do
    assert {:error, {:exit, :bye}} = Timeout.run(fn -> exit(:bye) end, 100)
  end

  test ":infinity waits for completion" do
    assert {:ok, 1} = Timeout.run(fn -> {:ok, 1} end, :infinity)
  end
end
