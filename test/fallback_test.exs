defmodule Elxr.FallbackTest do
  use ExUnit.Case, async: false
  doctest Elxr.Fallback

  alias Elxr.Fallback

  test "exceptions trigger the fallback" do
    assert {:ok, :backup} = Fallback.run(fn -> raise "boom" end, {:ok, :backup})
  end

  test ":only limits which reasons fall back" do
    assert {:ok, []} = Fallback.run(fn -> {:error, :timeout} end, {:ok, []}, only: [:timeout])

    assert {:error, :bad_input} =
             Fallback.run(fn -> {:error, :bad_input} end, {:ok, []}, only: [:timeout])
  end

  test "fallback usage is emitted as an event" do
    Elxr.EventCapture.capture([:elxr, :fallback, :used])
    reason = {:down, make_ref()}
    Fallback.run(fn -> {:error, reason} end, {:ok, nil})
    assert_received {:event, _, _, %{reason: ^reason}}
  end

  test "stale_on_error serves the last good value" do
    key = make_ref()
    assert {:error, :down} = Fallback.stale_on_error(key, fn -> {:error, :down} end)
    assert {:ok, 1} = Fallback.stale_on_error(key, fn -> {:ok, 1} end)
    assert {:ok, 1} = Fallback.stale_on_error(key, fn -> {:error, :down} end)
    assert {:ok, 2} = Fallback.stale_on_error(key, fn -> {:ok, 2} end)
  end
end
