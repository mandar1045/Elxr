defmodule Elxr.CircuitBreaker do
  @moduledoc """
  A circuit breaker that stops calling a failing dependency.

  The breaker has three states:

    * `:closed` - calls go through; failures are counted
    * `:open` - calls fail fast with `{:error, :circuit_open}`
    * `:half_open` - after `reset_after` ms trial calls are let through one
      at a time; `success_threshold` successes in a row close the circuit,
      any failure opens it again

  The guarded function runs in the caller's process, so a slow call never
  blocks other callers of the same breaker.

  ## Failure-rate mode

  By default the circuit opens after `threshold` failures in a row. With
  `:failure_rate` it opens instead when that fraction of the last `:window`
  calls failed, once at least `:min_calls` calls were seen. This suits busy
  services where failures interleave with successes:

      start_link(name: :api, failure_rate: 0.5, window: 20, min_calls: 10)

  Every state change emits `[:elxr, :circuit_breaker, :state_change]` through
  `Elxr.Events`, with metadata `%{name: name, from: old, to: new}`.

  ## Usage

      {:ok, _pid} = Elxr.CircuitBreaker.start_link(name: :payments, threshold: 5)

      Elxr.CircuitBreaker.call(:payments, fn -> PaymentApi.charge(order) end)
  """
  use GenServer

  @type name :: atom()
  @type state_name :: :closed | :open | :half_open

  defstruct name: nil,
            state: :closed,
            failures: 0,
            threshold: 5,
            reset_after: 30_000,
            opened_at: nil,
            trial_in_flight: false,
            success_threshold: 1,
            successes: 0,
            failure_rate: nil,
            window: 20,
            min_calls: 10,
            recent: {0, 0, :queue.new()}

  @doc """
  Starts a breaker.

  Options: `:name` (required), `:threshold` (consecutive failures before
  opening, default 5), `:reset_after` (ms before a trial call, default 30_000)
  and `:success_threshold` (trial successes needed to close, default 1).
  Pass `:failure_rate`, `:window` and `:min_calls` for failure-rate mode.
  """
  def start_link(opts) do
    name = Keyword.fetch!(opts, :name)
    GenServer.start_link(__MODULE__, opts, name: via(name))
  end

  def child_spec(opts) do
    %{id: {__MODULE__, Keyword.fetch!(opts, :name)}, start: {__MODULE__, :start_link, [opts]}}
  end

  @doc """
  Runs `fun` through the breaker.

  `fun` should return `{:ok, value}` or `{:error, reason}`. Raised exceptions
  and exits count as failures and are returned as `{:error, exception}`.
  """
  @spec call(name(), (-> {:ok, term()} | {:error, term()})) :: {:ok, term()} | {:error, term()}
  def call(name, fun) when is_function(fun, 0) do
    case GenServer.call(via(name), :ask) do
      :go ->
        result = safe_run(fun)
        GenServer.cast(via(name), {:report, outcome(result)})
        result

      :reject ->
        {:error, :circuit_open}
    end
  end

  @doc "Returns the current state of the breaker."
  @spec state(name()) :: state_name()
  def state(name), do: GenServer.call(via(name), :state)

  @doc "Forces the breaker back to `:closed`."
  @spec reset(name()) :: :ok
  def reset(name), do: GenServer.call(via(name), :reset)

  ## Callbacks

  @impl true
  def init(opts) do
    {:ok,
     %__MODULE__{
       name: Keyword.fetch!(opts, :name),
       threshold: Keyword.get(opts, :threshold, 5),
       reset_after: Keyword.get(opts, :reset_after, 30_000),
       success_threshold: Keyword.get(opts, :success_threshold, 1),
       failure_rate: Keyword.get(opts, :failure_rate),
       window: Keyword.get(opts, :window, 20),
       min_calls: Keyword.get(opts, :min_calls, 10)
     }}
  end

  @impl true
  def handle_call(:ask, _from, s) do
    new = maybe_half_open(s)

    case new do
      %{state: :closed} ->
        {:reply, :go, track(s, new)}

      %{state: :half_open, trial_in_flight: false} ->
        {:reply, :go, track(s, %{new | trial_in_flight: true})}

      _ ->
        {:reply, :reject, track(s, new)}
    end
  end

  def handle_call(:state, _from, s) do
    new = maybe_half_open(s)
    {:reply, new.state, track(s, new)}
  end

  def handle_call(:reset, _from, s), do: {:reply, :ok, track(s, close(s))}

  @impl true
  def handle_cast({:report, :ok}, %{state: :half_open} = s) do
    successes = s.successes + 1

    if successes >= s.success_threshold do
      {:noreply, track(s, close(s))}
    else
      {:noreply, %{s | successes: successes, trial_in_flight: false}}
    end
  end

  def handle_cast({:report, outcome}, %{failure_rate: rate} = s) when is_float(rate) do
    s = record(s, outcome)
    {calls, failures, _} = s.recent

    if calls >= s.min_calls and failures / calls >= rate do
      {:noreply, track(s, open(s))}
    else
      {:noreply, s}
    end
  end

  def handle_cast({:report, :ok}, s), do: {:noreply, track(s, close(s))}

  def handle_cast({:report, :error}, %{state: :half_open} = s), do: {:noreply, track(s, open(s))}

  def handle_cast({:report, :error}, s) do
    failures = s.failures + 1

    if failures >= s.threshold do
      {:noreply, track(s, open(s))}
    else
      {:noreply, %{s | failures: failures}}
    end
  end

  ## Helpers

  defp track(%{state: same}, %{state: same} = new), do: new

  defp track(old, new) do
    Elxr.Events.emit(
      [:elxr, :circuit_breaker, :state_change],
      %{},
      %{name: new.name, from: old.state, to: new.state}
    )

    new
  end

  defp maybe_half_open(%{state: :open, opened_at: at, reset_after: after_ms} = s) do
    if now() - at >= after_ms,
      do: %{s | state: :half_open, trial_in_flight: false, successes: 0},
      else: s
  end

  defp maybe_half_open(s), do: s

  defp open(s) do
    %{
      s
      | state: :open,
        opened_at: now(),
        failures: 0,
        trial_in_flight: false,
        recent: {0, 0, :queue.new()}
    }
  end

  defp close(s) do
    %{
      s
      | state: :closed,
        failures: 0,
        opened_at: nil,
        trial_in_flight: false,
        recent: {0, 0, :queue.new()}
    }
  end

  # Sliding window of the last `window` outcomes: {calls, failures, queue}
  defp record(s, outcome) do
    {calls, failures, queue} = s.recent
    queue = :queue.in(outcome, queue)
    failures = if outcome == :error, do: failures + 1, else: failures

    if calls + 1 > s.window do
      {{:value, dropped}, queue} = :queue.out(queue)
      failures = if dropped == :error, do: failures - 1, else: failures
      %{s | recent: {calls, failures, queue}}
    else
      %{s | recent: {calls + 1, failures, queue}}
    end
  end

  defp safe_run(fun) do
    fun.()
  rescue
    e -> {:error, e}
  catch
    :exit, reason -> {:error, {:exit, reason}}
  end

  defp outcome({:ok, _}), do: :ok
  defp outcome(:ok), do: :ok
  defp outcome(_), do: :error

  defp via(name), do: {:via, Registry, {Elxr.Registry, name}}

  defp now, do: System.monotonic_time(:millisecond)
end
