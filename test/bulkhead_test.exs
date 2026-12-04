defmodule Elxr.BulkheadTest do
  use ExUnit.Case, async: false

  alias Elxr.Bulkhead

  defp start(opts) do
    name = :"bulkhead_#{System.unique_integer([:positive])}"
    start_supervised!({Bulkhead, Keyword.put(opts, :name, name)})
    name
  end

  # Starts a call that holds its slot until told to finish.
  defp hold(name) do
    parent = self()

    task =
      Task.async(fn ->
        Bulkhead.call(name, fn ->
          send(parent, {:running, self()})

          receive do
            :finish -> {:ok, :done}
          end
        end)
      end)

    assert_receive {:running, pid}
    {task, pid}
  end

  test "runs the function and returns its result" do
    name = start(max_concurrent: 1)
    assert {:ok, 3} = Bulkhead.call(name, fn -> {:ok, 1 + 2} end)
    assert %{active: 0, queued: 0} = Bulkhead.stats(name)
  end

  test "rejects when all slots are busy and there is no queue" do
    name = start(max_concurrent: 1, max_queue: 0)
    {task, pid} = hold(name)

    assert {:error, :bulkhead_full} = Bulkhead.call(name, fn -> :never end)

    send(pid, :finish)
    assert {:ok, :done} = Task.await(task)
  end

  test "queued callers run once a slot frees up" do
    name = start(max_concurrent: 1, max_queue: 1)
    {task, pid} = hold(name)

    waiter = Task.async(fn -> Bulkhead.call(name, fn -> {:ok, :waited} end) end)
    Process.sleep(20)
    assert %{active: 1, queued: 1} = Bulkhead.stats(name)

    send(pid, :finish)
    assert {:ok, :done} = Task.await(task)
    assert {:ok, :waited} = Task.await(waiter)
  end

  test "waiting too long returns :bulkhead_timeout and frees the queue spot" do
    name = start(max_concurrent: 1, max_queue: 1)
    {task, pid} = hold(name)

    assert {:error, :bulkhead_timeout} = Bulkhead.call(name, fn -> :never end, 20)
    Process.sleep(10)
    assert %{queued: 0} = Bulkhead.stats(name)

    send(pid, :finish)
    Task.await(task)
  end

  test "a crashed caller gives its slot back" do
    name = start(max_concurrent: 1)

    {pid, mon} = spawn_monitor(fn -> Bulkhead.call(name, fn -> Process.sleep(:infinity) end) end)

    Process.sleep(20)
    assert %{active: 1} = Bulkhead.stats(name)

    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^mon, _, _, _}
    Process.sleep(10)
    assert %{active: 0} = Bulkhead.stats(name)
  end

  test "an exception inside the call still releases the slot" do
    name = start(max_concurrent: 1)
    assert_raise RuntimeError, fn -> Bulkhead.call(name, fn -> raise "boom" end) end
    Process.sleep(10)
    assert %{active: 0} = Bulkhead.stats(name)
  end

  test "never runs more than max_concurrent at once" do
    name = start(max_concurrent: 3, max_queue: 100)
    counter = :atomics.new(2, [])

    1..30
    |> Task.async_stream(
      fn _ ->
        Bulkhead.call(name, fn ->
          now = :atomics.add_get(counter, 1, 1)
          # record the peak
          peak = :atomics.get(counter, 2)
          if now > peak, do: :atomics.compare_exchange(counter, 2, peak, now)
          Process.sleep(5)
          :atomics.sub(counter, 1, 1)
        end)
      end,
      max_concurrency: 30
    )
    |> Stream.run()

    assert :atomics.get(counter, 2) <= 3
  end

  test "rejections and waits are emitted as events" do
    Elxr.EventCapture.capture([[:elxr, :bulkhead, :rejected], [:elxr, :bulkhead, :queued]])
    name = start(max_concurrent: 1, max_queue: 1)
    {task, pid} = hold(name)

    waiter = Task.async(fn -> Bulkhead.call(name, fn -> :ok end) end)
    Process.sleep(20)
    Bulkhead.call(name, fn -> :never end)

    assert_received {:event, [:elxr, :bulkhead, :rejected], _,
                     %{name: ^name, reason: :bulkhead_full}}

    send(pid, :finish)
    Task.await(task)
    Task.await(waiter)
    assert_receive {:event, [:elxr, :bulkhead, :queued], %{wait_ms: wait}, %{name: ^name}}
    assert wait >= 10
  end
end
