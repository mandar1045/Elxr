defmodule Elxr.DebounceTest do
  use ExUnit.Case, async: false

  alias Elxr.Debounce

  setup do
    {:ok, key: {:debounce, make_ref()}}
  end

  defp notify(tag) do
    parent = self()
    fn -> send(parent, tag) end
  end

  test "a burst of calls runs only the last function", %{key: k} do
    for i <- 1..5, do: Debounce.call(k, 30, notify({:ran, i}))
    assert_receive {:ran, 5}, 200
    refute_received {:ran, _}
  end

  test "nothing runs before the key is quiet", %{key: k} do
    Debounce.call(k, 50, notify(:ran))
    refute_receive :ran, 30
    assert_receive :ran, 100
  end

  test "max_wait forces a run during a constant stream of calls", %{key: k} do
    for _ <- 1..8 do
      Debounce.call(k, 30, notify(:ran), max_wait: 60)
      Process.sleep(15)
    end

    assert_received :ran
  end

  test "flush runs the pending function now", %{key: k} do
    Debounce.call(k, 10_000, notify(:flushed))
    assert :ok = Debounce.flush(k)
    assert_receive :flushed, 100
    assert :none = Debounce.flush(k)
  end

  test "cancel drops the pending function", %{key: k} do
    Debounce.call(k, 20, notify(:ran))
    assert :ok = Debounce.cancel(k)
    refute_receive :ran, 50
    refute k in Debounce.pending()
  end
end
