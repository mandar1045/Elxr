defmodule Elxr do
  @moduledoc """
  Elxr is a small resilience toolkit built on OTP primitives.

  It ships four independent building blocks:

    * `Elxr.Cache` - an ETS-backed key/value cache with per-entry TTL
    * `Elxr.RateLimiter` - a token-bucket rate limiter keyed by any term
    * `Elxr.CircuitBreaker` - a circuit breaker that guards flaky calls
    * `Elxr.Retry` - retries with exponential backoff and jitter

  Each piece can be used alone, or combined through `protect/3`, which runs a
  function through a rate limiter and a circuit breaker and retries failures.
  """

  alias Elxr.{CircuitBreaker, RateLimiter, Retry}

  @type protect_opt ::
          {:rate_limit, {RateLimiter.bucket(), pos_integer(), pos_integer()}}
          | {:breaker, atom()}
          | {:retry, Retry.options()}

  @doc """
  Runs `fun` behind the protections given in `opts`.

  Options:

    * `:rate_limit` - `{bucket, capacity, refill_per_second}`; returns
      `{:error, :rate_limited}` when the bucket is empty
    * `:breaker` - the name of a started `Elxr.CircuitBreaker`
    * `:retry` - options passed to `Elxr.Retry.run/2`

  `fun` must return `{:ok, value}` or `{:error, reason}`.

  ## Examples

      iex> Elxr.protect(fn -> {:ok, 42} end)
      {:ok, 42}
  """
  @spec protect((() -> {:ok, term()} | {:error, term()}), [protect_opt()]) ::
          {:ok, term()} | {:error, term()}
  def protect(fun, opts \\ []) when is_function(fun, 0) do
    with :ok <- check_rate(Keyword.get(opts, :rate_limit)) do
      call = wrap_breaker(fun, Keyword.get(opts, :breaker))

      case Keyword.get(opts, :retry) do
        nil -> call.()
        retry_opts -> Retry.run(call, retry_opts)
      end
    end
  end

  defp check_rate(nil), do: :ok

  defp check_rate({bucket, capacity, refill}) do
    case RateLimiter.hit(bucket, capacity, refill) do
      {:allow, _remaining} -> :ok
      {:deny, _retry_after_ms} -> {:error, :rate_limited}
    end
  end

  defp wrap_breaker(fun, nil), do: fun
  defp wrap_breaker(fun, name), do: fn -> CircuitBreaker.call(name, fun) end
end
