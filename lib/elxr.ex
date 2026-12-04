defmodule Elxr do
  @moduledoc """
  Elxr is a small resilience toolkit built on OTP primitives.

  It ships seven independent building blocks:

    * `Elxr.Cache` - an ETS-backed key/value cache with per-entry TTL
    * `Elxr.RateLimiter` - a token-bucket rate limiter keyed by any term
    * `Elxr.CircuitBreaker` - a circuit breaker that guards flaky calls
    * `Elxr.Retry` - retries with exponential backoff and jitter
    * `Elxr.Bulkhead` - caps how many calls to a dependency run at once
    * `Elxr.Timeout` - gives up on calls that take too long
    * `Elxr.Fallback` - returns a backup answer when a call fails

  Each piece can be used alone, or combined through `protect/2`.

  `protect/2` layers them from the outside in: the rate limit is checked once,
  then every attempt made by the retry loop waits for a bulkhead slot, goes
  through the circuit breaker and is cut off by the timeout. If the final
  result is still an error, the fallback, when given, supplies the answer.
  """

  alias Elxr.{Bulkhead, CircuitBreaker, Fallback, RateLimiter, Retry, Timeout}

  @type protect_opt ::
          {:rate_limit, {RateLimiter.bucket(), pos_integer(), pos_integer()}}
          | {:breaker, atom()}
          | {:retry, Retry.options()}
          | {:bulkhead, atom()}
          | {:timeout, timeout()}
          | {:fallback, Fallback.fallback()}

  @doc """
  Runs `fun` behind the protections given in `opts`.

  Options:

    * `:rate_limit` - `{bucket, capacity, refill_per_second}`; returns
      `{:error, :rate_limited}` when the bucket is empty
    * `:breaker` - the name of a started `Elxr.CircuitBreaker`
    * `:retry` - options passed to `Elxr.Retry.run/2`
    * `:bulkhead` - the name of a started `Elxr.Bulkhead`
    * `:timeout` - per-attempt time limit in ms; a slow attempt returns
      `{:error, :timeout}` and counts as a breaker failure
    * `:fallback` - a result or one-argument function used when everything
      else fails, including when the rate limit is hit; see `Elxr.Fallback`

  `fun` must return `{:ok, value}` or `{:error, reason}`.

  ## Examples

      iex> Elxr.protect(fn -> {:ok, 42} end)
      {:ok, 42}
  """
  @spec protect((() -> {:ok, term()} | {:error, term()}), [protect_opt()]) ::
          {:ok, term()} | {:error, term()}
  def protect(fun, opts \\ []) when is_function(fun, 0) do
    guarded = fn ->
      with :ok <- check_rate(Keyword.get(opts, :rate_limit)) do
        call =
          fun
          |> wrap_timeout(Keyword.get(opts, :timeout))
          |> wrap_breaker(Keyword.get(opts, :breaker))
          |> wrap_bulkhead(Keyword.get(opts, :bulkhead))

        case Keyword.get(opts, :retry) do
          nil -> call.()
          retry_opts -> Retry.run(call, retry_opts)
        end
      end
    end

    case Keyword.fetch(opts, :fallback) do
      {:ok, fallback} -> Fallback.run(guarded, fallback)
      :error -> guarded.()
    end
  end

  defp check_rate(nil), do: :ok

  defp check_rate({bucket, capacity, refill}) do
    case RateLimiter.hit(bucket, capacity, refill) do
      {:allow, _remaining} -> :ok
      {:deny, _retry_after_ms} -> {:error, :rate_limited}
    end
  end

  defp wrap_timeout(fun, nil), do: fun
  defp wrap_timeout(fun, ms), do: fn -> Timeout.run(fun, ms) end

  defp wrap_bulkhead(fun, nil), do: fun
  defp wrap_bulkhead(fun, name), do: fn -> Bulkhead.call(name, fun) end

  defp wrap_breaker(fun, nil), do: fun
  defp wrap_breaker(fun, name), do: fn -> CircuitBreaker.call(name, fun) end
end
