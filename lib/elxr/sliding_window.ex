defmodule Elxr.SlidingWindow do
  @moduledoc """
  A sliding-window rate limiter: at most `limit` hits per `window_ms`.

  Fixed windows let a client send `2 * limit` requests across a window
  boundary. This limiter weighs the previous window by how much of it still
  overlaps the sliding window, which closes that gap while storing only two
  counters per bucket.

  Counting is lock-free: hits update ETS counters directly from the calling
  process, so it scales across cores without a central process. Old windows
  are cleaned up by a periodic sweep.

  Compared with `Elxr.RateLimiter` (a token bucket), this allows no bursts
  above `limit`, which suits hard quotas such as "100 API calls per minute".

  ## Examples

      iex> Elxr.SlidingWindow.hit({:doc, :sw}, 2, 60_000)
      {:allow, 1}
      iex> Elxr.SlidingWindow.hit({:doc, :sw}, 2, 60_000)
      {:allow, 0}
      iex> Elxr.SlidingWindow.hit({:doc, :sw}, 2, 60_000)
      {:deny, 2}
  """
  use GenServer

  @table __MODULE__
  @sweep_every :timer.minutes(1)

  @doc false
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @doc """
  Records a hit on `bucket` if it stays within `limit` per `window_ms`.

  Returns `{:allow, remaining}` or `{:deny, count}`, where `count` is the
  weighted number of hits currently in the window. A denial emits
  `[:elxr, :sliding_window, :deny]` with `%{count: count}` and
  `%{bucket: bucket, limit: limit}`.
  """
  @spec hit(term(), pos_integer(), pos_integer()) ::
          {:allow, non_neg_integer()} | {:deny, non_neg_integer()}
  def hit(bucket, limit, window_ms)
      when is_integer(limit) and limit > 0 and is_integer(window_ms) and window_ms > 0 do
    now = now()
    idx = Integer.floor_div(now, window_ms)
    key = {bucket, window_ms, idx}

    current = :ets.update_counter(@table, key, {2, 1}, {key, 0})
    estimate = estimate(bucket, window_ms, idx, now, current)

    if estimate <= limit do
      {:allow, limit - estimate}
    else
      :ets.update_counter(@table, key, {2, -1})
      count = estimate - 1

      Elxr.Events.emit([:elxr, :sliding_window, :deny], %{count: count}, %{
        bucket: bucket,
        limit: limit
      })

      {:deny, count}
    end
  end

  @doc "Returns the weighted number of hits on `bucket` in the current window."
  @spec count(term(), pos_integer()) :: non_neg_integer()
  def count(bucket, window_ms) do
    now = now()
    idx = Integer.floor_div(now, window_ms)
    estimate(bucket, window_ms, idx, now, counter({bucket, window_ms, idx}))
  end

  @doc "Forgets every window of `bucket`."
  @spec reset(term()) :: :ok
  def reset(bucket) do
    :ets.match_delete(@table, {{bucket, :_, :_}, :_})
    :ok
  end

  @doc "Removes windows that can no longer affect any limit. Returns how many."
  @spec sweep() :: non_neg_integer()
  def sweep, do: GenServer.call(__MODULE__, :sweep)

  ## Callbacks

  @impl true
  def init(opts) do
    :ets.new(@table, [
      :named_table,
      :public,
      :set,
      write_concurrency: true,
      read_concurrency: true
    ])

    interval = Keyword.get(opts, :sweep_every, @sweep_every)
    Process.send_after(self(), :sweep, interval)
    {:ok, %{interval: interval}}
  end

  @impl true
  def handle_call(:sweep, _from, s), do: {:reply, do_sweep(), s}

  @impl true
  def handle_info(:sweep, s) do
    do_sweep()
    Process.send_after(self(), :sweep, s.interval)
    {:noreply, s}
  end

  ## Helpers

  defp estimate(bucket, window_ms, idx, now, current) do
    previous = counter({bucket, window_ms, idx - 1})
    elapsed = Integer.mod(now, window_ms) / window_ms
    current + trunc(previous * (1 - elapsed))
  end

  defp counter(key) do
    case :ets.lookup(@table, key) do
      [{^key, n}] -> n
      [] -> 0
    end
  end

  # A window (idx) is dead once the window after it has fully ended:
  # (idx + 2) * window_ms =< now
  defp do_sweep do
    now = now()
    spec = [{{{:_, :"$1", :"$2"}, :_}, [{:"=<", {:*, {:+, :"$2", 2}, :"$1"}, now}], [true]}]
    :ets.select_delete(@table, spec)
  end

  defp now, do: System.monotonic_time(:millisecond)
end
