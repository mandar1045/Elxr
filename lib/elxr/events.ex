defmodule Elxr.Events do
  @moduledoc """
  A tiny, dependency-free event bus for observing what Elxr does.

  Every Elxr component emits events such as a circuit opening or a request
  being rate limited. Attach a handler to forward them to logs, metrics or a
  dashboard.

  Events follow the same shape as `:telemetry`: a list of atoms for the name,
  a map of measurements and a map of metadata. Handlers run synchronously in
  the process that emits the event, so keep them fast. A handler that raises
  is detached and the error is logged, so a broken handler never breaks the
  call it observes.

  ## Examples

      iex> Elxr.Events.attach("doc-handler", [:doc, :ping], fn event, m, meta ->
      ...>   send(self(), {event, m, meta})
      ...> end)
      :ok
      iex> Elxr.Events.emit([:doc, :ping], %{count: 1}, %{from: :doc})
      :ok
      iex> receive do: (msg -> msg)
      {[:doc, :ping], %{count: 1}, %{from: :doc}}
      iex> Elxr.Events.detach("doc-handler")
      :ok
  """
  use GenServer
  require Logger

  @table __MODULE__

  @type event :: [atom(), ...]
  @type handler :: (event(), map(), map() -> any())

  @doc false
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @doc """
  Calls `fun` whenever `event` is emitted.

  Returns `{:error, :already_exists}` if a handler with `id` is attached.
  """
  @spec attach(term(), event(), handler()) :: :ok | {:error, :already_exists}
  def attach(id, event, fun) when is_list(event) and is_function(fun, 3) do
    GenServer.call(__MODULE__, {:attach, id, event, fun})
  end

  @doc "Attaches one handler to several events."
  @spec attach_many(term(), [event()], handler()) :: :ok | {:error, :already_exists}
  def attach_many(id, events, fun) when is_list(events) and is_function(fun, 3) do
    GenServer.call(__MODULE__, {:attach_many, id, events, fun})
  end

  @doc "Removes the handler with `id`. Returns `{:error, :not_found}` if none."
  @spec detach(term()) :: :ok | {:error, :not_found}
  def detach(id), do: GenServer.call(__MODULE__, {:detach, id})

  @doc "Lists `{id, event}` for every attached handler."
  @spec list() :: [{term(), event()}]
  def list do
    @table
    |> :ets.tab2list()
    |> Enum.map(fn {event, id, _fun} -> {id, event} end)
  end

  @doc "Emits `event` to every handler attached to it."
  @spec emit(event(), map(), map()) :: :ok
  def emit(event, measurements \\ %{}, metadata \\ %{}) when is_list(event) do
    for {^event, id, fun} <- :ets.lookup(@table, event) do
      try do
        fun.(event, measurements, metadata)
      rescue
        e -> handler_failed(id, event, Exception.format(:error, e, __STACKTRACE__))
      catch
        kind, reason -> handler_failed(id, event, Exception.format(kind, reason, __STACKTRACE__))
      end
    end

    :ok
  end

  defp handler_failed(id, event, message) do
    Logger.error(
      "Elxr.Events handler #{inspect(id)} failed on #{inspect(event)} and was detached\n" <>
        message
    )

    detach(id)
  end

  ## Callbacks

  @impl true
  def init(_opts) do
    :ets.new(@table, [:named_table, :protected, :duplicate_bag, read_concurrency: true])
    {:ok, %{}}
  end

  @impl true
  def handle_call({:attach, id, event, fun}, from, state) do
    handle_call({:attach_many, id, [event], fun}, from, state)
  end

  def handle_call({:attach_many, id, events, fun}, _from, state) do
    if attached?(id) do
      {:reply, {:error, :already_exists}, state}
    else
      :ets.insert(@table, Enum.map(events, &{&1, id, fun}))
      {:reply, :ok, state}
    end
  end

  def handle_call({:detach, id}, _from, state) do
    if attached?(id) do
      :ets.match_delete(@table, {:_, id, :_})
      {:reply, :ok, state}
    else
      {:reply, {:error, :not_found}, state}
    end
  end

  defp attached?(id), do: :ets.match_object(@table, {:_, id, :_}, 1) != :"$end_of_table"
end
