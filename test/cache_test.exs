defmodule Elxr.CacheTest do
  use ExUnit.Case, async: false
  doctest Elxr.Cache

  alias Elxr.Cache

  setup do
    Cache.clear()
    Cache.reset_stats()
    on_exit(fn -> Cache.set_max_size(:infinity) end)
    :ok
  end

  test "entries expire after their ttl" do
    Cache.put(:short, 1, 20)
    assert {:ok, 1} = Cache.get(:short)
    Process.sleep(30)
    assert :miss = Cache.get(:short)
  end

  test ":infinity entries never expire" do
    Cache.put(:forever, :yes, :infinity)
    assert {:ok, :yes} = Cache.get(:forever)
  end

  test "fetch/3 computes once and caches" do
    parent = self()

    compute = fn ->
      send(parent, :computed)
      {:ok, :value}
    end

    assert {:ok, :value} = Cache.fetch(:lazy, compute)
    assert {:ok, :value} = Cache.fetch(:lazy, compute)
    assert_received :computed
    refute_received :computed
  end

  test "fetch/3 does not cache errors" do
    assert {:error, :boom} = Cache.fetch(:err, fn -> {:error, :boom} end)
    assert :miss = Cache.get(:err)
  end

  test "sweep/0 removes expired entries" do
    Cache.put(:a, 1, 10)
    Cache.put(:b, 2, :infinity)
    Process.sleep(20)
    assert Cache.sweep() == 1
    assert Cache.size() == 1
  end

  test "hits and misses are emitted as events" do
    Elxr.EventCapture.capture([[:elxr, :cache, :hit], [:elxr, :cache, :miss]])
    Cache.get(:evented)
    Cache.put(:evented, 1)
    Cache.get(:evented)
    assert_received {:event, [:elxr, :cache, :miss], _, %{key: :evented}}
    assert_received {:event, [:elxr, :cache, :hit], _, %{key: :evented}}
  end

  test "stats count hits and misses" do
    Cache.put(:s, 1)
    Cache.get(:s)
    Cache.get(:s)
    Cache.get(:s)
    Cache.get(:nope)
    assert %{hits: 3, misses: 1, hit_rate: 0.75, size: 1} = Cache.stats()
    Cache.reset_stats()
    assert %{hits: 0, misses: 0, hit_rate: 0.0} = Cache.stats()
  end

  test "concurrent fetches compute only once" do
    runs = :counters.new(1, [])

    compute = fn ->
      :counters.add(runs, 1, 1)
      Process.sleep(30)
      {:ok, :expensive}
    end

    results =
      1..25
      |> Enum.map(fn _ -> Task.async(fn -> Cache.fetch(:stampede, compute) end) end)
      |> Enum.map(&Task.await/1)

    assert Enum.uniq(results) == [{:ok, :expensive}]
    assert :counters.get(runs, 1) == 1
  end

  test "max_size evicts the entries closest to expiring" do
    Elxr.EventCapture.capture([:elxr, :cache, :evict])
    Cache.set_max_size(10)

    Cache.put(:keep_forever, 0, :infinity)
    for i <- 1..10, do: Cache.put({:item, i}, i, 1_000 * i)

    # the 11th entry triggers an async eviction down to 9 entries
    Cache.sweep()
    assert Cache.size() == 9
    assert_received {:event, _, %{count: 2}, _}

    assert {:ok, 0} = Cache.get(:keep_forever)
    assert :miss = Cache.get({:item, 1})
    assert :miss = Cache.get({:item, 2})
    assert {:ok, 10} = Cache.get({:item, 10})
  end

  test "lowering max_size evicts right away" do
    for i <- 1..20, do: Cache.put(i, i)
    Cache.set_max_size(5)
    assert Cache.size() <= 5
    assert Cache.max_size() == 5
  end
end
