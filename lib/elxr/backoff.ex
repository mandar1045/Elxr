defmodule Elxr.Backoff do
  @moduledoc """
  Backoff strategies as lazy, composable streams of delays in milliseconds.

  Each strategy returns an infinite `Stream`; take as many delays as you need
  and pipe them through the modifiers to cap, jitter or limit them.

  ## Examples

      iex> Elxr.Backoff.exponential(100) |> Enum.take(5)
      [100, 200, 400, 800, 1600]

      iex> Elxr.Backoff.exponential(100) |> Elxr.Backoff.cap(500) |> Enum.take(5)
      [100, 200, 400, 500, 500]

      iex> Elxr.Backoff.linear(50, 25) |> Enum.take(4)
      [50, 75, 100, 125]

      iex> Elxr.Backoff.constant(10) |> Elxr.Backoff.max_retries(3) |> Enum.to_list()
      [10, 10, 10]

      iex> Elxr.Backoff.fibonacci(10) |> Enum.take(6)
      [10, 10, 20, 30, 50, 80]
  """

  @type delays :: Enumerable.t()

  @doc "The same delay every time."
  @spec constant(non_neg_integer()) :: delays()
  def constant(ms) when is_integer(ms) and ms >= 0, do: Stream.repeatedly(fn -> ms end)

  @doc "Starts at `initial` and grows by `step` each time."
  @spec linear(non_neg_integer(), non_neg_integer()) :: delays()
  def linear(initial, step) when initial >= 0 and step >= 0 do
    Stream.iterate(initial, &(&1 + step))
  end

  @doc "Starts at `initial` and multiplies by `factor` (default 2) each time."
  @spec exponential(pos_integer(), number()) :: delays()
  def exponential(initial, factor \\ 2) when initial > 0 and factor >= 1 do
    Stream.iterate(initial, &round(&1 * factor))
  end

  @doc "Grows like the Fibonacci sequence: a gentler curve than exponential."
  @spec fibonacci(pos_integer()) :: delays()
  def fibonacci(initial) when initial > 0 do
    Stream.unfold({initial, initial}, fn {a, b} -> {a, {b, a + b}} end)
  end

  @doc """
  Decorrelated jitter, as described in the AWS Architecture Blog post
  "Exponential Backoff And Jitter".

  Each delay is random between `base` and three times the previous delay,
  capped at `max`. It spreads retries out better than plain exponential
  backoff when many clients fail at once.
  """
  @spec decorrelated_jitter(pos_integer(), pos_integer()) :: delays()
  def decorrelated_jitter(base, max) when base > 0 and max >= base do
    Stream.unfold(base, fn prev ->
      next = min(max, base + :rand.uniform(max(prev * 3 - base, 1)) - 1)
      {next, next}
    end)
  end

  @doc "Caps every delay at `max`."
  @spec cap(delays(), non_neg_integer()) :: delays()
  def cap(delays, max), do: Stream.map(delays, &min(&1, max))

  @doc "Full jitter: replaces each delay with a random value in `0..delay`."
  @spec full_jitter(delays()) :: delays()
  def full_jitter(delays), do: Stream.map(delays, &(:rand.uniform(&1 + 1) - 1))

  @doc "Spreads each delay randomly by up to `fraction` either side, e.g. 0.1 for ±10%."
  @spec randomize(delays(), float()) :: delays()
  def randomize(delays, fraction) when fraction >= 0 and fraction <= 1 do
    Stream.map(delays, fn d ->
      spread = round(d * fraction)
      max(d - spread + :rand.uniform(2 * spread + 1) - 1, 0)
    end)
  end

  @doc "Stops after `n` delays."
  @spec max_retries(delays(), non_neg_integer()) :: delays()
  def max_retries(delays, n), do: Stream.take(delays, n)

  @doc "Stops once the delays add up to more than `budget` ms."
  @spec max_total(delays(), non_neg_integer()) :: delays()
  def max_total(delays, budget) do
    Stream.transform(delays, 0, fn d, total ->
      if total + d > budget, do: {:halt, total}, else: {[d], total + d}
    end)
  end
end
