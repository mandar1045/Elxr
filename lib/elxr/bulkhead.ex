defmodule Elxr.Bulkhead do
  @moduledoc """
  Caps how many calls to one dependency run at the same time.

  A bulkhead keeps a slow dependency from tying up every process in your app.
  Up to `max_concurrent` calls run at once; up to `max_queue` more wait in
  line, first come first served. Anything beyond that is rejected right away
  with `{:error, :bulkhead_full}`.

  Slots are tied to the calling process with a monitor, so a caller that
  crashes mid-call always gives its slot back.

  A call that is turned away emits `[:elxr, :bulkhead, :rejected]` with
  metadata `%{name: name, reason: :bulkhead_full | :bulkhead_timeout}`. A call
  that had to wait for a slot emits `[:elxr, :bulkhead, :queued]` with the
  wait in `%{wait_ms: ms}` once it gets one.

  ## Usage

      {:ok, _pid} = Elxr.Bulkhead.start_link(name: :search, max_concurrent: 10, max_queue: 50)

      Elxr.Bulkhead.call(:search, fn -> SearchApi.query(term) end)
  """
  use GenServer

  @type name :: atom()

  @doc """
  Starts a bulkhead.

  Options: `:name` (required), `:max_concurrent` (default 10) and
  `:max_queue` (default 0, meaning reject as soon as all slots are busy).
  """
  def start_link(opts) do
    name = Keyword.fetch!(opts, :name)
    GenServer.start_link(__MODULE__, opts, name: via(name))
  end

  def child_spec(opts) do
    %{id: {__MODULE__, Keyword.fetch!(opts, :name)}, start: {__MODULE__, :start_link, [opts]}}
  end

  @doc """
  Runs `fun` once a slot is free.

  Waits up to `wait_timeout` ms (default 5_000) for a slot, then returns
  `{:error, :bulkhead_timeout}`. Returns `{:error, :bulkhead_full}` at once if
  the queue is full. Otherwise returns whatever `fun` returns.
  """
  @spec call(name(), (() -> result), timeout()) ::
          result | {:error, :bulkhead_full | :bulkhead_timeout}
        when result: term()
  def call(name, fun, wait_timeout \\ 5_000) when is_function(fun, 0) do
    ref = make_ref()
    started = System.monotonic_time(:millisecond)

    case acquire(name, ref, wait_timeout) do
      result when result in [:ok, :queued] ->
        if result == :queued do
          wait = System.monotonic_time(:millisecond) - started
          Elxr.Events.emit([:elxr, :bulkhead, :queued], %{wait_ms: wait}, %{name: name})
        end

        try do
          fun.()
        after
          GenServer.cast(via(name), {:release, ref})
        end

      {:error, reason} = error ->
        Elxr.Events.emit([:elxr, :bulkhead, :rejected], %{}, %{name: name, reason: reason})
        error
    end
  end

  @doc "Returns `%{active: n, queued: n, max_concurrent: n, max_queue: n}`."
  @spec stats(name()) :: map()
  def stats(name), do: GenServer.call(via(name), :stats)

  defp acquire(name, ref, wait_timeout) do
    GenServer.call(via(name), {:acquire, ref}, wait_timeout)
  catch
    :exit, {:timeout, _} ->
      GenServer.cast(via(name), {:cancel, ref})
      {:error, :bulkhead_timeout}
  end

  ## Callbacks

  @impl true
  def init(opts) do
    {:ok,
     %{
       max_concurrent: Keyword.get(opts, :max_concurrent, 10),
       max_queue: Keyword.get(opts, :max_queue, 0),
       # ref => monitor ref, for running calls
       active: %{},
       # queue of {ref, from, monitor ref}
       queue: :queue.new()
     }}
  end

  @impl true
  def handle_call({:acquire, ref}, {pid, _} = from, s) do
    cond do
      map_size(s.active) < s.max_concurrent ->
        {:reply, :ok, grant(s, ref, pid)}

      :queue.len(s.queue) < s.max_queue ->
        mon = Process.monitor(pid)
        {:noreply, %{s | queue: :queue.in({ref, from, mon}, s.queue)}}

      true ->
        {:reply, {:error, :bulkhead_full}, s}
    end
  end

  def handle_call(:stats, _from, s) do
    {:reply,
     %{
       active: map_size(s.active),
       queued: :queue.len(s.queue),
       max_concurrent: s.max_concurrent,
       max_queue: s.max_queue
     }, s}
  end

  @impl true
  def handle_cast({:release, ref}, s), do: {:noreply, release(s, ref)}

  def handle_cast({:cancel, ref}, s) do
    # The caller gave up waiting. Drop it from the queue, or, if the slot was
    # granted just as it timed out, hand the slot back.
    case take_queued(s.queue, fn {r, _, _} -> r == ref end) do
      {{_, _, mon}, queue} ->
        Process.demonitor(mon, [:flush])
        {:noreply, %{s | queue: queue}}

      :none ->
        {:noreply, release(s, ref)}
    end
  end

  @impl true
  def handle_info({:DOWN, mon, :process, _pid, _reason}, s) do
    case Enum.find(s.active, fn {_ref, m} -> m == mon end) do
      {ref, _} ->
        {:noreply, release(s, ref)}

      nil ->
        queue = :queue.filter(fn {_, _, m} -> m != mon end, s.queue)
        {:noreply, %{s | queue: queue}}
    end
  end

  ## Helpers

  defp grant(s, ref, pid) do
    %{s | active: Map.put(s.active, ref, Process.monitor(pid))}
  end

  defp release(s, ref) do
    case Map.pop(s.active, ref) do
      {nil, _} ->
        s

      {mon, active} ->
        Process.demonitor(mon, [:flush])
        promote(%{s | active: active})
    end
  end

  defp promote(s) do
    case :queue.out(s.queue) do
      {{:value, {ref, {pid, _} = from, mon}}, queue} ->
        Process.demonitor(mon, [:flush])
        GenServer.reply(from, :queued)
        grant(%{s | queue: queue}, ref, pid)

      {:empty, _} ->
        s
    end
  end

  defp take_queued(queue, match?) do
    list = :queue.to_list(queue)

    case Enum.split_with(list, match?) do
      {[item | _], rest} -> {item, :queue.from_list(rest)}
      {[], _} -> :none
    end
  end

  defp via(name), do: {:via, Registry, {Elxr.Registry, {:bulkhead, name}}}
end
