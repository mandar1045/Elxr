defmodule Elxr.Retry do
  @moduledoc """
  Retries a function with exponential backoff and full jitter.

  The delay before attempt `n` (counting from 1 for the first retry) is a random
  value between 0 and `min(max_delay, base_delay * 2^(n - 1))`.

  Each retry emits `[:elxr, :retry, :retry]` with measurements
  `%{attempt: n, delay: ms}` and metadata `%{reason: reason}`. When every
  attempt fails, `[:elxr, :retry, :exhausted]` is emitted with `%{attempts: n}`.

  ## Examples

      iex> Elxr.Retry.run(fn -> {:ok, :done} end)
      {:ok, :done}

      iex> Elxr.Retry.run(fn -> {:error, :nope} end, attempts: 2, base_delay: 1)
      {:error, :nope}
  """

  @type options :: [
          attempts: pos_integer(),
          base_delay: non_neg_integer(),
          max_delay: non_neg_integer(),
          retry_if: (term() -> boolean()),
          on_retry: (pos_integer(), term(), non_neg_integer() -> any())
        ]

  @doc """
  Calls `fun` until it returns `{:ok, value}` or attempts run out.

  Options:

    * `:attempts` - total attempts including the first (default 3)
    * `:base_delay` - first backoff ceiling in ms (default 100)
    * `:max_delay` - largest backoff ceiling in ms (default 5_000)
    * `:retry_if` - receives the error reason; return `false` to stop early
    * `:on_retry` - called with `(attempt, reason, delay_ms)` before sleeping
  """
  @spec run((() -> {:ok, term()} | {:error, term()}), options()) ::
          {:ok, term()} | {:error, term()}
  def run(fun, opts \\ []) when is_function(fun, 0) do
    config = %{
      attempts: Keyword.get(opts, :attempts, 3),
      base: Keyword.get(opts, :base_delay, 100),
      max: Keyword.get(opts, :max_delay, 5_000),
      retry_if: Keyword.get(opts, :retry_if, fn _ -> true end),
      on_retry: Keyword.get(opts, :on_retry, fn _, _, _ -> :ok end)
    }

    loop(fun, 1, config)
  end

  @doc "Returns the backoff ceiling in ms for retry number `n`."
  @spec ceiling(pos_integer(), non_neg_integer(), non_neg_integer()) :: non_neg_integer()
  def ceiling(n, base, max) when n >= 1, do: min(max, base * Integer.pow(2, n - 1))

  defp loop(fun, attempt, config) do
    case fun.() do
      {:ok, _} = ok ->
        ok

      {:error, reason} = error ->
        if attempt < config.attempts and config.retry_if.(reason) do
          ceiling = ceiling(attempt, config.base, config.max)
          delay = if ceiling == 0, do: 0, else: :rand.uniform(ceiling + 1) - 1

          Elxr.Events.emit([:elxr, :retry, :retry], %{attempt: attempt, delay: delay}, %{
            reason: reason
          })

          config.on_retry.(attempt, reason, delay)
          Process.sleep(delay)
          loop(fun, attempt + 1, config)
        else
          if attempt == config.attempts do
            Elxr.Events.emit([:elxr, :retry, :exhausted], %{attempts: attempt}, %{reason: reason})
          end

          error
        end
    end
  end
end
