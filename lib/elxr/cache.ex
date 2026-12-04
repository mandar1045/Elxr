defmodule Elxr.Cache do
  @moduledoc """
  An ETS-backed cache with a time-to-live per entry.

  Reads go straight to ETS and never touch the owning process, so they are
  cheap and concurrent. Expired entries are hidden from reads immediately and
  physically removed by a periodic sweep.

  ## Size limit

  Set `:max_size` to cap the number of entries:

      config :elxr, Elxr.Cache, max_size: 10_000

  or at runtime with `set_max_size/1`. When a `put/3` takes the cache over the
  limit, the entries closest to expiring are evicted until the cache is back
  to 90% of the limit. Each eviction run emits `[:elxr, :cache, :evict]` with
  `%{count: n}`.

  Lookups emit `[:elxr, :cache, :hit]` or `[:elxr, :cache, :miss]` with
  metadata `%{key: key}`.

  ## Examples

      iex> Elxr.Cache.put(:doc_answer, 42)
      :ok
      iex> Elxr.Cache.get(:doc_answer)
      {:ok, 42}
      iex> Elxr.Cache.delete(:doc_answer)
      :ok
      iex> Elxr.Cache.get(:doc_answer)
      :miss
  """
  use GenServer

  @table __MODULE__
  @default_ttl :timer.minutes(5)
  @sweep_every :timer.seconds(30)

  @type key :: term()
  @type ttl :: pos_integer() | :infinity

  ## Public API

  @doc false
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @doc "Stores `value` under `key` for `ttl` milliseconds (default 5 minutes)."
  @spec put(key(), term(), ttl()) :: :ok
  def put(key, value, ttl \\ @default_ttl) do
    :ets.insert(@table, {key, value, expires_at(ttl)})

    case max_size() do
      :infinity -> :ok
      max -> if size() > max, do: GenServer.cast(__MODULE__, :evict), else: :ok
    end
  end

  @doc "Returns `{:ok, value}` for a live entry, or `:miss`."
  @spec get(key()) :: {:ok, term()} | :miss
  def get(key) do
    result = lookup(key, now())
    :counters.add(counters(), if(result == :miss, do: 2, else: 1), 1)

    Elxr.Events.emit([:elxr, :cache, if(result == :miss, do: :miss, else: :hit)], %{}, %{key: key})

    result
  end

  defp lookup(key, now) do
    case :ets.lookup(@table, key) do
      [{^key, value, :infinity}] -> {:ok, value}
      [{^key, value, exp}] when exp > now -> {:ok, value}
      [{^key, _value, _exp}] -> :ets.delete(@table, key) && :miss
      [] -> :miss
    end
  end

  @doc """
  Returns the cached value for `key`, or computes it with `fun`, caches it for
  `ttl` milliseconds and returns it.

  `fun` may return a bare value, `{:ok, value}` (cached) or `{:error, reason}`
  (returned and not cached).

  Concurrent misses for the same key are collapsed with `Elxr.SingleFlight`:
  `fun` runs once, in a separate task, and every caller gets its result. A
  crash in `fun` is returned as `{:error, {:exit, reason}}`.
  """
  @spec fetch(key(), (() -> term()), ttl()) :: {:ok, term()} | {:error, term()}
  def fetch(key, fun, ttl \\ @default_ttl) when is_function(fun, 0) do
    case get(key) do
      {:ok, value} ->
        {:ok, value}

      :miss ->
        Elxr.SingleFlight.run({__MODULE__, key}, fn -> compute(key, fun, ttl) end)
    end
  end

  defp compute(key, fun, ttl) do
    # Another flight may have filled the entry between our miss and now.
    case lookup(key, now()) do
      {:ok, value} ->
        {:ok, value}

      :miss ->
        case fun.() do
          {:error, _} = error ->
            error

          {:ok, value} ->
            put(key, value, ttl)
            {:ok, value}

          value ->
            put(key, value, ttl)
            {:ok, value}
        end
    end
  end

  @doc "Sets the maximum number of entries, or `:infinity` for no limit."
  @spec set_max_size(pos_integer() | :infinity) :: :ok
  def set_max_size(max) when max == :infinity or (is_integer(max) and max > 0) do
    :persistent_term.put({__MODULE__, :max_size}, max)
    if max != :infinity and size() > max, do: GenServer.call(__MODULE__, :evict)
    :ok
  end

  @doc "Returns the current maximum number of entries."
  @spec max_size() :: pos_integer() | :infinity
  def max_size, do: :persistent_term.get({__MODULE__, :max_size}, :infinity)

  @doc "Removes `key`."
  @spec delete(key()) :: :ok
  def delete(key) do
    :ets.delete(@table, key)
    :ok
  end

  @doc "Removes every entry."
  @spec clear() :: :ok
  def clear do
    :ets.delete_all_objects(@table)
    :ok
  end

  @doc "Number of stored entries, including expired ones not yet swept."
  @spec size() :: non_neg_integer()
  def size, do: :ets.info(@table, :size)

  @doc """
  Returns lookup statistics since start or the last `reset_stats/0`.

      %{hits: 10, misses: 2, hit_rate: 0.83, size: 7}
  """
  @spec stats() :: %{
          hits: non_neg_integer(),
          misses: non_neg_integer(),
          hit_rate: float(),
          size: non_neg_integer()
        }
  def stats do
    hits = :counters.get(counters(), 1)
    misses = :counters.get(counters(), 2)
    total = hits + misses
    rate = if total == 0, do: 0.0, else: Float.round(hits / total, 4)
    %{hits: hits, misses: misses, hit_rate: rate, size: size()}
  end

  @doc "Sets the hit and miss counters back to zero."
  @spec reset_stats() :: :ok
  def reset_stats do
    :counters.put(counters(), 1, 0)
    :counters.put(counters(), 2, 0)
    :ok
  end

  @doc "Removes expired entries now and returns how many were removed."
  @spec sweep() :: non_neg_integer()
  def sweep, do: GenServer.call(__MODULE__, :sweep)

  ## GenServer callbacks

  @impl true
  def init(opts) do
    :ets.new(@table, [
      :named_table,
      :public,
      :set,
      read_concurrency: true,
      write_concurrency: true
    ])

    :persistent_term.put({__MODULE__, :counters}, :counters.new(2, [:write_concurrency]))
    :persistent_term.put({__MODULE__, :max_size}, Keyword.get(opts, :max_size, :infinity))

    interval = Keyword.get(opts, :sweep_every, @sweep_every)
    schedule(interval)
    {:ok, %{interval: interval}}
  end

  @impl true
  def handle_call(:sweep, _from, state), do: {:reply, do_sweep(), state}
  def handle_call(:evict, _from, state), do: {:reply, evict(), state}

  @impl true
  def handle_cast(:evict, state) do
    evict()
    {:noreply, state}
  end

  @impl true
  def handle_info(:sweep, state) do
    do_sweep()
    schedule(state.interval)
    {:noreply, state}
  end

  ## Helpers

  defp do_sweep do
    now = now()
    spec = [{{:_, :_, :"$1"}, [{:andalso, {:is_integer, :"$1"}, {:"=<", :"$1", now}}], [true]}]
    :ets.select_delete(@table, spec)
  end

  defp evict do
    with max when is_integer(max) <- max_size(),
         size when size > max <- size() do
      target = max(trunc(max * 0.9), 1)

      count =
        @table
        |> :ets.select([{{:"$1", :_, :"$2"}, [], [{{:"$2", :"$1"}}]}])
        # integers sort before atoms, so :infinity entries go last
        |> Enum.sort()
        |> Enum.take(size - target)
        |> Enum.reduce(0, fn {_exp, key}, n ->
          :ets.delete(@table, key)
          n + 1
        end)

      Elxr.Events.emit([:elxr, :cache, :evict], %{count: count}, %{})
      count
    else
      _ -> 0
    end
  end

  defp schedule(interval), do: Process.send_after(self(), :sweep, interval)

  defp expires_at(:infinity), do: :infinity
  defp expires_at(ttl) when is_integer(ttl) and ttl > 0, do: now() + ttl

  defp counters, do: :persistent_term.get({__MODULE__, :counters})

  defp now, do: System.monotonic_time(:millisecond)
end
