defmodule Elxr.HealthTest do
  use ExUnit.Case, async: false

  alias Elxr.{Bulkhead, CircuitBreaker, Health}

  setup do
    suffix = System.unique_integer([:positive])
    breaker = :"health_breaker_#{suffix}"
    bulkhead = :"health_bulkhead_#{suffix}"
    start_supervised!({CircuitBreaker, name: breaker, threshold: 1, reset_after: 60_000})
    start_supervised!({Bulkhead, name: bulkhead, max_concurrent: 2})
    {:ok, breaker: breaker, bulkhead: bulkhead}
  end

  test "lists breakers and bulkheads", %{breaker: br, bulkhead: bh} do
    report = Health.report()
    assert report.circuit_breakers[br] == :closed
    assert %{active: 0, max_concurrent: 2} = report.bulkheads[bh]
    assert br in Health.breaker_names()
    assert bh in Health.bulkhead_names()
    assert %{hit_rate: _} = report.cache
  end

  test "an open breaker makes the status degraded", %{breaker: br} do
    assert Health.status() == :ok
    CircuitBreaker.call(br, fn -> {:error, :down} end)
    CircuitBreaker.state(br)
    assert %{status: :degraded, circuit_breakers: %{^br => :open}} = Health.report()
  end

  test "a breaker that stops mid-report is left out", %{breaker: br} do
    name = :"health_gone_#{System.unique_integer([:positive])}"
    {:ok, pid} = CircuitBreaker.start_link(name: name)
    Process.unlink(pid)
    :sys.suspend(pid)

    report = Task.async(fn -> Health.report() end)
    Process.sleep(10)
    Process.exit(pid, :kill)

    report = Task.await(report)
    refute Map.has_key?(report.circuit_breakers, name)
    assert Map.has_key?(report.circuit_breakers, br)
  end
end
