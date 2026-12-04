defmodule Elxr.SingleFlight do
  @moduledoc """
  Collapses concurrent calls for the same key into one.

  When many processes ask for the same thing at the same moment, for example
  a cache entry that just expired, only the first call runs. Everyone else
  waits for that one result instead of hammering the backend. This stops the
  "thundering herd" or "cache stampede" problem.

  The function runs in a supervised task. If it raises or exits, every waiting
  caller gets `{:error, {:exit, reason}}` and the next call for that key runs
  again.

  ## Examples

      iex> Elxr.SingleFlight.run(:doc_key, fn -> {:ok, :computed} end)
      {:ok, :computed}
  """
  use GenServer

  @doc false
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @doc """
  Runs `fun` for `key`, unless a call for `key` is already running, in which
  case it waits for that call's result.

  Waits up to `timeout` ms (default 5_000), then exits like `GenServer.call/3`.
  """
  @spec run(term(), (() -> result), timeout()) :: result | {:error, {:exit, term()}}
        when result: term()
  def run(key, fun, timeout \\ 5_000) when is_function(fun, 0) do
    GenServer.call(__MODULE__, {:run, key, fun}, timeout)
  end

  @doc "Returns the keys whose calls are running right now."
  @spec in_flight() :: [term()]
  def in_flight, do: GenServer.call(__MODULE__, :in_flight)

  ## Callbacks

  @impl true
  def init(_opts) do
    # keys: key => {task_ref, [from]}; refs: task_ref => key
    {:ok, %{keys: %{}, refs: %{}}}
  end

  @impl true
  def handle_call({:run, key, fun}, from, s) do
    case s.keys do
      %{^key => {ref, waiters}} ->
        {:noreply, put_in(s.keys[key], {ref, [from | waiters]})}

      _ ->
        %Task{ref: ref} = Task.Supervisor.async_nolink(Elxr.TaskSupervisor, fun)

        {:noreply,
         %{s | keys: Map.put(s.keys, key, {ref, [from]}), refs: Map.put(s.refs, ref, key)}}
    end
  end

  def handle_call(:in_flight, _from, s), do: {:reply, Map.keys(s.keys), s}

  @impl true
  def handle_info({ref, result}, s) when is_reference(ref) do
    Process.demonitor(ref, [:flush])
    {:noreply, finish(s, ref, result)}
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, s) do
    {:noreply, finish(s, ref, {:error, {:exit, reason}})}
  end

  defp finish(s, ref, reply) do
    case Map.pop(s.refs, ref) do
      {nil, _} ->
        s

      {key, refs} ->
        {{^ref, waiters}, keys} = Map.pop(s.keys, key)
        Enum.each(waiters, &GenServer.reply(&1, reply))
        %{s | keys: keys, refs: refs}
    end
  end
end
