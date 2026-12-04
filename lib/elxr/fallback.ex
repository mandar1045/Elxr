defmodule Elxr.Fallback do
  @moduledoc """
  Returns a backup answer when a call fails.

  A fallback turns a failure into something the caller can still use: a
  default value, a stale cached value or the result of a cheaper backup
  service.

  ## Examples

      iex> Elxr.Fallback.run(fn -> {:error, :down} end, {:ok, []})
      {:ok, []}

      iex> Elxr.Fallback.run(fn -> {:error, :down} end, fn reason -> {:ok, {:default_for, reason}} end)
      {:ok, {:default_for, :down}}

      iex> Elxr.Fallback.run(fn -> {:ok, :fresh} end, {:ok, :stale})
      {:ok, :fresh}
  """

  @type fallback ::
          {:ok, term()} | {:error, term()} | (term() -> {:ok, term()} | {:error, term()})

  @doc """
  Runs `fun`; if it returns `{:error, reason}` or raises, returns `fallback`
  instead.

  `fallback` is either a fixed result or a one-argument function that receives
  the failure reason (or the exception). Use `:only` to fall back only for some
  reasons:

      Elxr.Fallback.run(call, {:ok, []}, only: [:timeout, :circuit_open])

  Every fallback emits `[:elxr, :fallback, :used]` with `%{reason: reason}`.
  """
  @spec run((() -> {:ok, term()} | {:error, term()}), fallback(), only: [term()]) ::
          {:ok, term()} | {:error, term()}
  def run(fun, fallback, opts \\ []) when is_function(fun, 0) do
    only = Keyword.get(opts, :only)

    result =
      try do
        fun.()
      rescue
        e -> {:error, e}
      end

    case result do
      {:error, reason} = error ->
        if only == nil or reason in only do
          Elxr.Events.emit([:elxr, :fallback, :used], %{}, %{reason: reason})
          apply_fallback(fallback, reason)
        else
          error
        end

      other ->
        other
    end
  end

  @doc """
  Returns the last good value of `key` from `Elxr.Cache` when `fun` fails.

  On success the value is stored under `key` for `ttl` ms (default 1 hour) so
  it can serve as the fallback for later failures. Useful for "show slightly
  old data rather than an error" pages.
  """
  @spec stale_on_error(term(), (() -> {:ok, term()} | {:error, term()}), pos_integer()) ::
          {:ok, term()} | {:error, term()}
  def stale_on_error(key, fun, ttl \\ :timer.hours(1)) do
    cache_key = {__MODULE__, key}

    run(
      fn ->
        with {:ok, value} <- fun.() do
          Elxr.Cache.put(cache_key, value, ttl)
          {:ok, value}
        end
      end,
      fn reason ->
        case Elxr.Cache.get(cache_key) do
          {:ok, value} -> {:ok, value}
          :miss -> {:error, reason}
        end
      end
    )
  end

  defp apply_fallback(fun, reason) when is_function(fun, 1), do: fun.(reason)
  defp apply_fallback(value, _reason), do: value
end
