# Elxr

A resilience toolkit for Elixir, built on plain OTP with no dependencies.

Elxr keeps your app working when the things it depends on are slow, failing
or overloaded.

| Module | What it does |
| --- | --- |
| `Elxr.Cache` | ETS-backed cache with per-entry TTL, size limit, hit-rate stats and stampede protection |
| `Elxr.RateLimiter` | Token-bucket rate limiter keyed by any term (user, IP, API key) |
| `Elxr.SlidingWindow` | Lock-free sliding-window limiter for hard quotas like "100 calls per minute" |
| `Elxr.CircuitBreaker` | Closed / open / half-open breaker for flaky dependencies |
| `Elxr.Retry` | Retries with exponential backoff and full jitter |
| `Elxr.Bulkhead` | Caps how many calls to one dependency run at once, with an optional wait queue |
| `Elxr.Timeout` | Gives up on calls that take too long and kills the leftover work |
| `Elxr.Fallback` | Returns a default, computed or last-known-good value when a call fails |
| `Elxr.Hedge` | Starts a backup copy of a slow call and takes whichever answers first |
| `Elxr.SingleFlight` | Collapses concurrent calls for the same key into one |
| `Elxr.Events` | Event bus for observing all of the above |
| `Elxr.Health` | One-call status of every breaker, bulkhead and the cache |

## Installation

```elixir
def deps do
  [{:elxr, github: "mandar1045/Elxr"}]
end
```

## Usage

### Cache

```elixir
Elxr.Cache.fetch({:user, id}, fn -> Repo.get(User, id) end, :timer.minutes(1))
Elxr.Cache.stats()
#=> %{hits: 120, misses: 8, hit_rate: 0.9375, size: 64}
```

Limit the size in config:

```elixir
config :elxr, Elxr.Cache, max_size: 10_000
```

### Rate limiting

```elixir
# Token bucket: bursts of 10, refilling 2 per second, per IP
case Elxr.RateLimiter.hit({:ip, ip}, 10, 2) do
  {:allow, _left} -> :ok
  {:deny, retry_after_ms} -> {:error, {:slow_down, retry_after_ms}}
end

# Sliding window: at most 100 calls per minute, no bursts
Elxr.SlidingWindow.hit({:api_key, key}, 100, :timer.minutes(1))
```

### Circuit breaker, bulkhead, timeout

```elixir
{:ok, _} = Elxr.CircuitBreaker.start_link(name: :payments, threshold: 5, reset_after: 30_000)
Elxr.CircuitBreaker.call(:payments, fn -> PaymentApi.charge(order) end)

{:ok, _} = Elxr.Bulkhead.start_link(name: :search, max_concurrent: 10, max_queue: 50)
Elxr.Bulkhead.call(:search, fn -> SearchApi.query(term) end)

Elxr.Timeout.run(fn -> SlowApi.fetch() end, 2_000)
```

### Fallbacks and hedging

```elixir
# Serve the last good value if the API is down
Elxr.Fallback.stale_on_error(:exchange_rates, fn -> RatesApi.latest() end)

# If a read takes over 50 ms, fire a second copy and take the faster one
Elxr.Hedge.run(fn -> Replica.read(id) end, delay: 50)
```

### All together

```elixir
Elxr.protect(fn -> PaymentApi.charge(order) end,
  rate_limit: {{:customer, customer_id}, 5, 1},
  retry: [attempts: 3, base_delay: 100],
  bulkhead: :payments_pool,
  breaker: :payments,
  timeout: 2_000,
  fallback: {:error, :payments_unavailable}
)
```

`protect/2` checks the rate limit once, then each retry attempt waits for a
bulkhead slot, passes the circuit breaker and is cut off by the timeout. If
the final result is still an error, the fallback supplies the answer:

```
fallback( rate limit -> retry -> bulkhead -> circuit breaker -> timeout -> your function )
```

## Observability

Every component emits events. Attach a handler to log or graph them:

```elixir
Elxr.Events.attach("log-breakers", [:elxr, :circuit_breaker, :state_change], fn _event, _m, meta ->
  Logger.warning("breaker #{meta.name}: #{meta.from} -> #{meta.to}")
end)
```

| Event | Measurements | Metadata |
| --- | --- | --- |
| `[:elxr, :cache, :hit]` / `:miss` | | `key` |
| `[:elxr, :cache, :evict]` | `count` | |
| `[:elxr, :rate_limiter, :deny]` | `retry_after` | `bucket`, `capacity` |
| `[:elxr, :sliding_window, :deny]` | `count` | `bucket`, `limit` |
| `[:elxr, :circuit_breaker, :state_change]` | | `name`, `from`, `to` |
| `[:elxr, :retry, :retry]` | `attempt`, `delay` | `reason` |
| `[:elxr, :retry, :exhausted]` | `attempts` | `reason` |
| `[:elxr, :bulkhead, :rejected]` | | `name`, `reason` |
| `[:elxr, :bulkhead, :queued]` | `wait_ms` | `name` |
| `[:elxr, :timeout, :timeout]` | `limit` | |
| `[:elxr, :fallback, :used]` | | `reason` |
| `[:elxr, :hedge, :hedged]` | `copy` | |

For a health endpoint:

```elixir
Elxr.Health.report()
#=> %{status: :ok, circuit_breakers: %{payments: :closed}, bulkheads: %{...}, cache: %{...}}
```

## Development

```sh
mix test
```
