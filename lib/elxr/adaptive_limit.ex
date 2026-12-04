defmodule Elxr.AdaptiveLimit do
  @moduledoc """
  A concurrency limit that tunes itself (AIMD, like TCP congestion control).

  A fixed `Elxr.Bulkhead` limit is hard to pick: too low wastes capacity, too
  high lets a struggling service drown. An adaptive limit finds the right
  value on its own:

    * every fast, successful call raises the limit a little (additive increase)
    * a failure or a call slower than `:target_latency` cuts it by a fraction
      (multiplicative decrease)

  Calls over the current limit are rejected with `{:error, :limit_exceeded}`.

  ## Usage

      {:ok, _} = Elxr.AdaptiveLimit.start_link(name: :db, initial: 10, target_latency: 50)

      Elxr.AdaptiveLimit.call(:db, fn -> Repo.query(sql) end)

  Every change to the limit emits `[:elxr, :adaptive_limit, :change]` with
  `%{limit: new}` and `%{name: name, reason: :increase | :decrease}`.
  """
  use GenServer

  defstruct [
    :name,
    :limit,
    :min,
    :max,
    :target_latency,
    :backoff,
    in_flight: %{}
  ]

  @doc """
  Starts an adaptive limit.

  Options: `:name` (required), `:initial` (default 10), `:min` (default 1),
  `:max` (default 1_000), `:target_latency` in ms (default 100) and
  `:backoff`, the fraction kept on a decrease (default 0.9).
  """
  def start_link(opts) do
    name = Keyword.fetch!(opts, :name)
    GenServer.start_link(__MODULE__, opts, name: via(name))
  end

  def child_spec(opts) do
    %{id: {__MODULE__, Keyword.fetch!(opts, :name)}, start: {__MODULE__, :start_link, [opts]}}
  end

  @doc """
  Runs `fun` if the limit allows. `fun` should return `{:ok, _}` or
  `{:error, _}`; anything else, or an exception, counts as a failure.
  """
  @spec call(atom(), (-> result)) :: result | {:error, :limit_exceeded} when result: term()
  def call(name, fun) when is_function(fun, 0) do
    ref = make_ref()

    case GenServer.call(via(name), {:acquire, ref}) do
      :ok ->
        started = System.monotonic_time(:millisecond)

        try do
          result = fun.()
          outcome = if match?({:ok, _}, result), do: :ok, else: :error
          GenServer.cast(via(name), {:release, ref, outcome, elapsed(started)})
          result
        rescue
          e ->
            GenServer.cast(via(name), {:release, ref, :error, elapsed(started)})
            reraise e, __STACKTRACE__
        end

      {:error, :limit_exceeded} = error ->
        error
    end
  end

  @doc "Returns `%{limit: n, in_flight: n}`."
  @spec stats(atom()) :: %{limit: pos_integer(), in_flight: non_neg_integer()}
  def stats(name), do: GenServer.call(via(name), :stats)

  ## Callbacks

  @impl true
  def init(opts) do
    {:ok,
     %__MODULE__{
       name: Keyword.fetch!(opts, :name),
       limit: Keyword.get(opts, :initial, 10) * 1.0,
       min: Keyword.get(opts, :min, 1),
       max: Keyword.get(opts, :max, 1_000),
       target_latency: Keyword.get(opts, :target_latency, 100),
       backoff: Keyword.get(opts, :backoff, 0.9)
     }}
  end

  @impl true
  def handle_call({:acquire, ref}, {pid, _}, s) do
    if map_size(s.in_flight) < trunc(s.limit) do
      {:reply, :ok, %{s | in_flight: Map.put(s.in_flight, ref, Process.monitor(pid))}}
    else
      {:reply, {:error, :limit_exceeded}, s}
    end
  end

  def handle_call(:stats, _from, s) do
    {:reply, %{limit: trunc(s.limit), in_flight: map_size(s.in_flight)}, s}
  end

  @impl true
  def handle_cast({:release, ref, outcome, latency}, s) do
    case Map.pop(s.in_flight, ref) do
      {nil, _} ->
        {:noreply, s}

      {mon, in_flight} ->
        Process.demonitor(mon, [:flush])
        {:noreply, adjust(%{s | in_flight: in_flight}, outcome, latency)}
    end
  end

  @impl true
  def handle_info({:DOWN, mon, :process, _, _}, s) do
    in_flight = s.in_flight |> Enum.reject(fn {_, m} -> m == mon end) |> Map.new()
    {:noreply, adjust(%{s | in_flight: in_flight}, :error, 0)}
  end

  ## Helpers

  defp adjust(s, :ok, latency) when latency <= s.target_latency do
    # +1 per "window" of `limit` successful calls
    change(s, min(s.max * 1.0, s.limit + 1 / s.limit), :increase)
  end

  defp adjust(s, _outcome, _latency) do
    change(s, max(s.min * 1.0, s.limit * s.backoff), :decrease)
  end

  defp change(s, new_limit, reason) do
    if trunc(new_limit) != trunc(s.limit) do
      Elxr.Events.emit([:elxr, :adaptive_limit, :change], %{limit: trunc(new_limit)}, %{
        name: s.name,
        reason: reason
      })
    end

    %{s | limit: new_limit}
  end

  defp elapsed(started), do: System.monotonic_time(:millisecond) - started

  defp via(name), do: {:via, Registry, {Elxr.Registry, {:adaptive_limit, name}}}
end
