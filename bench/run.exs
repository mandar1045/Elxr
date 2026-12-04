# Micro-benchmarks for the hot paths. Run with:
#
#     mix run bench/run.exs
#
# Each case runs `calls` operations spread over `procs` processes and reports
# throughput, so you can see how each component scales across cores.

defmodule Elxr.Bench do
  @calls 200_000

  def run(label, procs, fun) do
    per_proc = div(@calls, procs)
    # warm up
    for _ <- 1..1_000, do: fun.(0)

    {micros, _} =
      :timer.tc(fn ->
        1..procs
        |> Enum.map(fn p ->
          Task.async(fn -> for i <- 1..per_proc, do: fun.(p * per_proc + i) end)
        end)
        |> Enum.each(&Task.await(&1, :infinity))
      end)

    ops = per_proc * procs / (micros / 1_000_000)

    IO.puts(
      String.pad_trailing(label, 42) <>
        String.pad_leading("#{procs} procs", 9) <>
        String.pad_leading(format(ops), 14) <> " ops/s"
    )
  end

  defp format(n) when n >= 1_000_000, do: "#{Float.round(n / 1_000_000, 2)}M"
  defp format(n) when n >= 1_000, do: "#{Float.round(n / 1_000, 1)}k"
  defp format(n), do: "#{round(n)}"
end

procs = [1, System.schedulers_online()] |> Enum.uniq()
IO.puts("Elxr benchmarks on #{System.schedulers_online()} schedulers\n")

for p <- procs do
  Elxr.Cache.put(:bench_hot, :value, :infinity)
  Elxr.Bench.run("Cache.get (hit)", p, fn _ -> Elxr.Cache.get(:bench_hot) end)
end

for p <- procs do
  Elxr.Bench.run("Cache.put (unique keys)", p, fn i -> Elxr.Cache.put({:bench, i}, i) end)
end

Elxr.Cache.clear()

for p <- procs do
  Elxr.Bench.run("SlidingWindow.hit (per-process bucket)", p, fn _ ->
    Elxr.SlidingWindow.hit({:bench, self()}, 1_000_000_000, 60_000)
  end)
end

for p <- procs do
  Elxr.Bench.run("RateLimiter.hit (per-process bucket)", p, fn _ ->
    Elxr.RateLimiter.hit({:bench, self()}, 1_000_000_000, 1_000_000)
  end)
end

{:ok, _} = Elxr.CircuitBreaker.start_link(name: :bench_breaker)

for p <- procs do
  Elxr.Bench.run("CircuitBreaker.call", p, fn _ ->
    Elxr.CircuitBreaker.call(:bench_breaker, fn -> {:ok, :fine} end)
  end)
end

for p <- procs do
  Elxr.Bench.run("Events.emit (no handlers)", p, fn _ ->
    Elxr.Events.emit([:bench, :nobody_listens], %{}, %{})
  end)
end
