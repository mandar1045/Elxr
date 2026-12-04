defmodule Elxr.Health do
  @moduledoc """
  A one-call summary of everything Elxr is protecting.

  Useful for a `/health` endpoint, an admin page or a quick look in IEx:

      Elxr.Health.report()
      %{
        status: :ok,
        circuit_breakers: %{payments: :closed},
        bulkheads: %{search: %{active: 2, queued: 0, max_concurrent: 10, max_queue: 50}},
        cache: %{hits: 120, misses: 8, hit_rate: 0.9375, size: 64}
      }

  `status` is `:degraded` when any circuit breaker is open or half-open, or
  any bulkhead has callers waiting in its queue.
  """

  alias Elxr.{Bulkhead, Cache, CircuitBreaker}

  @type report :: %{
          status: :ok | :degraded,
          circuit_breakers: %{atom() => CircuitBreaker.state_name()},
          bulkheads: %{atom() => map()},
          cache: map()
        }

  @doc "Builds the health report."
  @spec report() :: report()
  def report do
    breakers = collect(breaker_names(), &CircuitBreaker.state/1)
    bulkheads = collect(bulkhead_names(), &Bulkhead.stats/1)

    %{
      status: status(breakers, bulkheads),
      circuit_breakers: breakers,
      bulkheads: bulkheads,
      cache: Cache.stats()
    }
  end

  @doc "Returns `:ok` or `:degraded` without building the full report."
  @spec status() :: :ok | :degraded
  def status, do: report().status

  @doc "Names of every running circuit breaker."
  @spec breaker_names() :: [atom()]
  def breaker_names, do: registered() |> Enum.filter(&is_atom/1) |> Enum.sort()

  @doc "Names of every running bulkhead."
  @spec bulkhead_names() :: [atom()]
  def bulkhead_names do
    Enum.sort(for {:bulkhead, name} <- registered(), do: name)
  end

  # A breaker or bulkhead can stop between being listed and being asked for
  # its state; leave it out of the report rather than crash.
  defp collect(names, fetch) do
    for name <- names, {:ok, value} <- [safe(fetch, name)], into: %{}, do: {name, value}
  end

  defp safe(fetch, name) do
    {:ok, fetch.(name)}
  catch
    :exit, _ -> :gone
  end

  defp registered do
    Registry.select(Elxr.Registry, [{{:"$1", :_, :_}, [], [:"$1"]}])
  end

  defp status(breakers, bulkheads) do
    tripped? = Enum.any?(breakers, fn {_, state} -> state != :closed end)
    queued? = Enum.any?(bulkheads, fn {_, stats} -> stats.queued > 0 end)
    if tripped? or queued?, do: :degraded, else: :ok
  end
end
