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
          backoff: Enumerable.t(),
          retry_if: (term() -> boolean()),
          on_retry: (pos_integer(), term(), non_neg_integer() -> any())
        ]

  @doc """
  Calls `fun` until it returns `{:ok, value}` or attempts run out.

  Options:

    * `:attempts` - total attempts including the first (default 3)
    * `:base_delay` - first backoff ceiling in ms (default 100)
    * `:max_delay` - largest backoff ceiling in ms (default 5_000)
    * `:backoff` - any stream of delays from `Elxr.Backoff`, used instead of
      `:base_delay` and `:max_delay`; retrying also stops when it runs out
    * `:retry_if` - receives the error reason; return `false` to stop early
    * `:on_retry` - called with `(attempt, reason, delay_ms)` before sleeping
  """
  @spec run((-> {:ok, term()} | {:error, term()}), options()) ::
          {:ok, term()} | {:error, term()}
  def run(fun, opts \\ []) when is_function(fun, 0) do
    attempts = Keyword.get(opts, :attempts, 3)

    delays =
      case Keyword.fetch(opts, :backoff) do
        {:ok, backoff} ->
          Enum.take(backoff, attempts - 1)

        :error ->
          base = Keyword.get(opts, :base_delay, 100)
          max = Keyword.get(opts, :max_delay, 5_000)
          Enum.map(1..(attempts - 1)//1, &ceiling(&1, base, max)) |> Enum.map(&jitter/1)
      end

    config = %{
      retry_if: Keyword.get(opts, :retry_if, fn _ -> true end),
      on_retry: Keyword.get(opts, :on_retry, fn _, _, _ -> :ok end)
    }

    loop(fun, 1, delays, config)
  end

  @doc "Returns the backoff ceiling in ms for retry number `n`."
  @spec ceiling(pos_integer(), non_neg_integer(), non_neg_integer()) :: non_neg_integer()
  def ceiling(n, base, max) when n >= 1, do: min(max, base * Integer.pow(2, n - 1))

  defp jitter(0), do: 0
  defp jitter(ceiling), do: :rand.uniform(ceiling + 1) - 1

  defp loop(fun, attempt, delays, config) do
    case fun.() do
      {:ok, _} = ok ->
        ok

      {:error, reason} = error ->
        cond do
          not config.retry_if.(reason) ->
            error

          delays == [] ->
            Elxr.Events.emit([:elxr, :retry, :exhausted], %{attempts: attempt}, %{reason: reason})
            error

          true ->
            [delay | rest] = delays

            Elxr.Events.emit([:elxr, :retry, :retry], %{attempt: attempt, delay: delay}, %{
              reason: reason
            })

            config.on_retry.(attempt, reason, delay)
            Process.sleep(delay)
            loop(fun, attempt + 1, rest, config)
        end
    end
  end
end
