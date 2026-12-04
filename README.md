# Elxr

A small resilience toolkit for Elixir, built on plain OTP with no dependencies.

| Module | What it does |
| --- | --- |
| `Elxr.Cache` | ETS-backed key/value cache with per-entry TTL and periodic sweeping |
| `Elxr.RateLimiter` | Token-bucket rate limiter keyed by any term (user, IP, API key) |
| `Elxr.CircuitBreaker` | Closed / open / half-open breaker for flaky dependencies |
| `Elxr.Retry` | Retries with exponential backoff and full jitter |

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

# All together
Elxr.protect(fn -> PaymentApi.charge(order) end,
  rate_limit: {{:customer, customer_id}, 5, 1},
  breaker: :payments,
  retry: [attempts: 3, base_delay: 100]
)
```

## Development

```sh
mix test
```
