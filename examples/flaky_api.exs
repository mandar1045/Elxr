# A runnable tour of Elxr protecting a flaky, slow dependency.
#
#     mix run examples/flaky_api.exs
#
# FlakyApi fails 30% of the time and is sometimes very slow. WeatherClient
# wraps it with a rate limit, retries, a bulkhead, a circuit breaker, a
# timeout and a stale-value fallback, and logs what Elxr does along the way.

defmodule FlakyApi do
  @moduledoc false

  def forecast(city) do
    roll = :rand.uniform(100)

    cond do
      roll <= 30 ->
        {:error, :server_error}

      roll <= 40 ->
        Process.sleep(500) && {:ok, "#{city}: slow but sunny"}

      true ->
        {:ok, "#{city}: #{Enum.random(["sunny", "cloudy", "rain"])}, #{Enum.random(5..30)}°C"}
    end
  end
end

defmodule WeatherClient do
  @moduledoc false

  def start do
    {:ok, _} = Elxr.CircuitBreaker.start_link(name: :weather, threshold: 5, reset_after: 1_000)
    {:ok, _} = Elxr.Bulkhead.start_link(name: :weather_pool, max_concurrent: 4, max_queue: 8)
  end

  def forecast(city) do
    Elxr.Fallback.stale_on_error({:forecast, city}, fn ->
      Elxr.protect(fn -> FlakyApi.forecast(city) end,
        rate_limit: {:weather_api, 20, 10},
        retry: [backoff: Elxr.Backoff.exponential(20) |> Elxr.Backoff.full_jitter(), attempts: 3],
        bulkhead: :weather_pool,
        breaker: :weather,
        timeout: 200
      )
    end)
  end
end

Elxr.Events.attach_many(
  "example-logger",
  [
    [:elxr, :retry, :retry],
    [:elxr, :timeout, :timeout],
    [:elxr, :circuit_breaker, :state_change],
    [:elxr, :fallback, :used],
    [:elxr, :rate_limiter, :deny]
  ],
  fn event, measurements, meta ->
    IO.puts(
      "    · #{Enum.join(tl(event), ".")} #{inspect(Map.merge(measurements, Map.drop(meta, [:key])))}"
    )
  end
)

WeatherClient.start()
cities = ~w(Pune Mumbai Delhi Bengaluru Chennai)

for round <- 1..3 do
  IO.puts("\nRound #{round}")

  cities
  |> Task.async_stream(fn city -> {city, WeatherClient.forecast(city)} end, timeout: 5_000)
  |> Enum.each(fn {:ok, {city, result}} ->
    IO.puts("  #{String.pad_trailing(city, 10)} #{inspect(result)}")
  end)
end

IO.puts("\nHealth: #{inspect(Elxr.Health.report(), pretty: true)}")
