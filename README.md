# Elxr

A small resilience toolkit for Elixir, built on plain OTP with no dependencies.

| Module | What it does |
| --- | --- |
| `Elxr.Cache` | ETS-backed key/value cache with per-entry TTL and periodic sweeping |
| `Elxr.RateLimiter` | Token-bucket rate limiter keyed by any term (user, IP, API key) |
| `Elxr.CircuitBreaker` | Closed / open / half-open breaker for flaky dependencies |
| `Elxr.Retry` | Retries with exponential backoff and full jitter |
| `Elxr.Bulkhead` | Caps how many calls to one dependency run at once, with an optional wait queue |
| `Elxr.Timeout` | Gives up on calls that take too long and kills the leftover work |

## Usage

```elixir
# Cache
Elxr.Cache.fetch({:user, id}, fn -> Repo.get(User, id) end, :timer.minutes(1))

# Rate limit: 10 requests, refilling 2 per second, per IP
case Elxr.RateLimiter.hit({:ip, ip}, 10, 2) do
  {:allow, _left} -> :ok
  {:deny, retry_after_ms} -> {:error, {:slow_down, retry_after_ms}}
end

# Circuit breaker
{:ok, _} = Elxr.CircuitBreaker.start_link(name: :payments, threshold: 5, reset_after: 30_000)
Elxr.CircuitBreaker.call(:payments, fn -> PaymentApi.charge(order) end)

# Bulkhead: at most 10 searches at once, 50 more may wait
{:ok, _} = Elxr.Bulkhead.start_link(name: :search, max_concurrent: 10, max_queue: 50)
Elxr.Bulkhead.call(:search, fn -> SearchApi.query(term) end)

# Timeout: give up after 2 seconds
Elxr.Timeout.run(fn -> SlowApi.fetch() end, 2_000)

# All together
Elxr.protect(fn -> PaymentApi.charge(order) end,
  rate_limit: {{:customer, customer_id}, 5, 1},
  retry: [attempts: 3, base_delay: 100],
  bulkhead: :payments_pool,
  breaker: :payments,
  timeout: 2_000
)
```

`protect/2` checks the rate limit once, then each retry attempt waits for a
bulkhead slot, passes the circuit breaker and is cut off by the timeout:

```
rate limit -> retry -> bulkhead -> circuit breaker -> timeout -> your function
```

## Development

```sh
mix test
```
