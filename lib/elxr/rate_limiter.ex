defmodule Elxr.RateLimiter do
  @moduledoc """
  A token-bucket rate limiter.

  Every bucket holds up to `capacity` tokens and refills continuously at
  `refill_per_second`. Each `hit/4` takes tokens; when there are not enough the
  call is denied and the caller learns how long to wait.

  Buckets are keyed by any term, so one limiter can track users, IPs or API
  keys independently. State lives in ETS and updates are serialised through the
  owning process so concurrent hits never over-spend a bucket.

  A denied hit emits `[:elxr, :rate_limiter, :deny]` with measurements
  `%{retry_after: ms}` and metadata `%{bucket: bucket, capacity: capacity}`.

  ## Examples

      iex> Elxr.RateLimiter.hit({:doc, 1}, 2, 1)
      {:allow, 1}
      iex> Elxr.RateLimiter.hit({:doc, 1}, 2, 1)
      {:allow, 0}
      iex> {:deny, _wait_ms} = Elxr.RateLimiter.hit({:doc, 1}, 2, 1)
  """
  use GenServer

  @table __MODULE__

  @type bucket :: term()

  @doc false
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @doc """
  Takes `cost` tokens from `bucket`.

  Returns `{:allow, tokens_left}` or `{:deny, retry_after_ms}`.
  """
  @spec hit(bucket(), pos_integer(), number(), pos_integer()) ::
          {:allow, non_neg_integer()} | {:deny, non_neg_integer()}
  def hit(bucket, capacity, refill_per_second, cost \\ 1)
      when is_integer(capacity) and capacity > 0 and refill_per_second > 0 and
             is_integer(cost) and cost > 0 do
    result = GenServer.call(__MODULE__, {:hit, bucket, capacity, refill_per_second, cost})

    with {:deny, wait} <- result do
      Elxr.Events.emit(
        [:elxr, :rate_limiter, :deny],
        %{retry_after: wait},
        %{bucket: bucket, capacity: capacity}
      )
    end

    result
  end

  @doc "Returns the whole tokens currently available in `bucket`."
  @spec inspect_bucket(bucket(), pos_integer(), number()) :: non_neg_integer()
  def inspect_bucket(bucket, capacity, refill_per_second) do
    {tokens, _} = current(bucket, capacity, refill_per_second, now())
    trunc(tokens)
  end

  @doc "Forgets `bucket`, so its next hit starts full."
  @spec reset(bucket()) :: :ok
  def reset(bucket) do
    :ets.delete(@table, bucket)
    :ok
  end

  @impl true
  def init(_opts) do
    :ets.new(@table, [:named_table, :public, :set, read_concurrency: true])
    {:ok, %{}}
  end

  @impl true
  def handle_call({:hit, bucket, capacity, refill, cost}, _from, state) do
    now = now()
    {tokens, _} = current(bucket, capacity, refill, now)

    reply =
      if tokens >= cost do
        :ets.insert(@table, {bucket, tokens - cost, now})
        {:allow, trunc(tokens - cost)}
      else
        :ets.insert(@table, {bucket, tokens, now})
        missing = cost - tokens
        {:deny, ceil(missing / refill * 1000)}
      end

    {:reply, reply, state}
  end

  defp current(bucket, capacity, refill, now) do
    case :ets.lookup(@table, bucket) do
      [] ->
        {capacity * 1.0, now}

      [{^bucket, tokens, last}] ->
        elapsed = max(now - last, 0) / 1000
        {min(capacity * 1.0, tokens + elapsed * refill), now}
    end
  end

  defp now, do: System.monotonic_time(:millisecond)
end
