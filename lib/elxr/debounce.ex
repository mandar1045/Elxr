defmodule Elxr.Debounce do
  @moduledoc """
  Runs a function only after calls for the same key have gone quiet.

  Typical uses: re-index a document once a burst of edits stops, send one
  "you have new messages" email instead of ten, or save a draft a second after
  the user stops typing.

  Each `call/3` for a key replaces the pending function and restarts its
  timer. When `delay` ms pass with no new call, the latest function runs in a
  supervised task.

  ## Usage

      Elxr.Debounce.call({:reindex, doc_id}, 1_000, fn -> Search.reindex(doc_id) end)

  Use `:max_wait` to make sure a constant stream of calls still runs the
  function at least that often:

      Elxr.Debounce.call(:autosave, 1_000, &save/0, max_wait: 10_000)
  """
  use GenServer

  @doc false
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @doc "Schedules `fun` to run once `key` has been quiet for `delay` ms."
  @spec call(term(), non_neg_integer(), (-> any()), max_wait: pos_integer()) :: :ok
  def call(key, delay, fun, opts \\ []) when is_function(fun, 0) and is_integer(delay) do
    GenServer.cast(__MODULE__, {:call, key, delay, fun, Keyword.get(opts, :max_wait)})
  end

  @doc "Runs the pending function for `key` right away, if there is one."
  @spec flush(term()) :: :ok | :none
  def flush(key), do: GenServer.call(__MODULE__, {:flush, key})

  @doc "Drops the pending function for `key` without running it."
  @spec cancel(term()) :: :ok | :none
  def cancel(key), do: GenServer.call(__MODULE__, {:cancel, key})

  @doc "Keys with a function waiting to run."
  @spec pending() :: [term()]
  def pending, do: GenServer.call(__MODULE__, :pending)

  ## Callbacks

  @impl true
  def init(_opts), do: {:ok, %{}}

  @impl true
  def handle_cast({:call, key, delay, fun, max_wait}, entries) do
    now = System.monotonic_time(:millisecond)

    {first_at, old_timer} =
      case entries do
        %{^key => entry} -> {entry.first_at, entry.timer}
        _ -> {now, nil}
      end

    if old_timer, do: Process.cancel_timer(old_timer)

    wait =
      case max_wait do
        nil -> delay
        max -> max(min(delay, first_at + max - now), 0)
      end

    token = make_ref()
    timer = Process.send_after(self(), {:fire, key, token}, wait)
    {:noreply, Map.put(entries, key, %{fun: fun, timer: timer, token: token, first_at: first_at})}
  end

  @impl true
  def handle_call({:flush, key}, _from, entries) do
    case Map.pop(entries, key) do
      {nil, _} ->
        {:reply, :none, entries}

      {entry, rest} ->
        Process.cancel_timer(entry.timer)
        run(entry.fun)
        {:reply, :ok, rest}
    end
  end

  def handle_call({:cancel, key}, _from, entries) do
    case Map.pop(entries, key) do
      {nil, _} ->
        {:reply, :none, entries}

      {entry, rest} ->
        Process.cancel_timer(entry.timer)
        {:reply, :ok, rest}
    end
  end

  def handle_call(:pending, _from, entries), do: {:reply, Map.keys(entries), entries}

  @impl true
  def handle_info({:fire, key, token}, entries) do
    case entries do
      # Only the latest timer counts; an older one may fire after being cancelled.
      %{^key => %{token: ^token} = entry} ->
        run(entry.fun)
        {:noreply, Map.delete(entries, key)}

      _ ->
        {:noreply, entries}
    end
  end

  defp run(fun), do: Task.Supervisor.start_child(Elxr.TaskSupervisor, fun)
end
