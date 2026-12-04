defmodule Elxr.EventsTest do
  use ExUnit.Case, async: false
  doctest Elxr.Events

  import ExUnit.CaptureLog
  alias Elxr.Events

  setup do
    id = {:events_test, make_ref()}
    on_exit(fn -> Events.detach(id) end)
    {:ok, id: id}
  end

  test "handlers receive emitted events", %{id: id} do
    parent = self()
    :ok = Events.attach(id, [:test, :ping], fn e, m, meta -> send(parent, {e, m, meta}) end)
    Events.emit([:test, :ping], %{n: 1}, %{who: :me})
    assert_received {[:test, :ping], %{n: 1}, %{who: :me}}
  end

  test "other events are not delivered", %{id: id} do
    parent = self()
    :ok = Events.attach(id, [:test, :ping], fn e, _, _ -> send(parent, e) end)
    Events.emit([:test, :pong])
    refute_received _
  end

  test "attach_many covers several events", %{id: id} do
    parent = self()
    :ok = Events.attach_many(id, [[:test, :a], [:test, :b]], fn e, _, _ -> send(parent, e) end)
    Events.emit([:test, :a])
    Events.emit([:test, :b])
    assert_received [:test, :a]
    assert_received [:test, :b]
    assert {id, [:test, :a]} in Events.list()
  end

  test "ids are unique", %{id: id} do
    :ok = Events.attach(id, [:test, :x], fn _, _, _ -> :ok end)
    assert {:error, :already_exists} = Events.attach(id, [:test, :y], fn _, _, _ -> :ok end)
  end

  test "detach stops delivery", %{id: id} do
    parent = self()
    :ok = Events.attach(id, [:test, :ping], fn e, _, _ -> send(parent, e) end)
    :ok = Events.detach(id)
    Events.emit([:test, :ping])
    refute_received _
    assert {:error, :not_found} = Events.detach(id)
  end

  test "a failing handler is detached and logged", %{id: id} do
    :ok = Events.attach(id, [:test, :boom], fn _, _, _ -> raise "handler bug" end)

    log = capture_log(fn -> assert :ok = Events.emit([:test, :boom]) end)

    assert log =~ "handler bug"
    refute Enum.any?(Events.list(), fn {i, _} -> i == id end)
  end
end
