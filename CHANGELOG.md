# Changelog

## 0.3.0

### Added

- `Elxr.Backoff`: exponential, linear, constant, Fibonacci and decorrelated
  jitter strategies as streams, with cap, jitter and budget modifiers
- `Elxr.Retry`: `:backoff` option to use any `Elxr.Backoff` strategy
- `Elxr.AdaptiveLimit`: self-tuning AIMD concurrency limit
- `Elxr.CircuitBreaker`: failure-rate mode (`:failure_rate`, `:window`, `:min_calls`)
- `Elxr.Memo`: `defmemo` for cached functions
- `Elxr.Debounce`: run a function once calls go quiet, with `:max_wait`
- Benchmarks in `bench/run.exs` and a runnable example in `examples/`

## 0.2.0

### Added

- `Elxr.Bulkhead`: caps concurrent calls per dependency, with an optional wait queue
- `Elxr.Timeout`: gives up on slow calls and kills the leftover work
- `Elxr.Fallback`: fixed, computed and stale-on-error fallbacks
- `Elxr.Hedge`: hedged requests to cut tail latency
- `Elxr.SingleFlight`: collapses concurrent calls for the same key
- `Elxr.SlidingWindow`: lock-free sliding-window rate limiter
- `Elxr.Events`: dependency-free event bus; every component now emits events
- `Elxr.Health`: status report for breakers, bulkheads and the cache
- `Elxr.Cache`: `max_size` with soonest-to-expire eviction, and `stats/0`
- `Elxr.CircuitBreaker`: `:success_threshold` for half-open trials
- `Elxr.protect/2`: `:bulkhead`, `:timeout` and `:fallback` options

### Changed

- `Elxr.Cache.fetch/3` now runs misses through `Elxr.SingleFlight`, so
  concurrent misses compute the value once

## 0.1.0

- First release: `Elxr.Cache`, `Elxr.RateLimiter`, `Elxr.CircuitBreaker`,
  `Elxr.Retry` and `Elxr.protect/2`
