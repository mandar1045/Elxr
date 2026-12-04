defmodule Elxr.Timeout do
  @moduledoc """
  Gives up on a call that takes too long.

  The function runs in a separate, unlinked task. If it has not
  finished within the time limit the task is killed and the caller gets
  `{:error, :timeout}` instead of waiting forever.

  A call that runs out of time emits `[:elxr, :timeout, :timeout]` with
  measurements `%{limit: ms}`.

  ## Examples

      iex> Elxr.Timeout.run(fn -> {:ok, :fast} end, 100)
      {:ok, :fast}

      iex> Elxr.Timeout.run(fn -> Process.sleep(1_000) end, 10)
      {:error, :timeout}
  """

  @doc """
  Runs `fun` and returns its result, or `{:error, :timeout}` after `ms`
  milliseconds.

  Exceptions raised by `fun` are returned as `{:error, exception}` and exits
  as `{:error, {:exit, reason}}`, so a crash in the call never takes the
  caller down with it.
  """
  @spec run((() -> result), timeout()) ::
          result | {:error, :timeout | Exception.t() | {:exit, term()}}
        when result: term()
  def run(fun, ms)
      when is_function(fun, 0) and ((is_integer(ms) and ms >= 0) or ms == :infinity) do
    task = Task.Supervisor.async_nolink(Elxr.TaskSupervisor, fn -> capture(fun) end)

    case Task.yield(task, ms) || Task.shutdown(task, :brutal_kill) do
      {:ok, {:raised, exception}} ->
        {:error, exception}

      {:ok, {:returned, value}} ->
        value

      {:exit, reason} ->
        {:error, {:exit, reason}}

      nil ->
        Elxr.Events.emit([:elxr, :timeout, :timeout], %{limit: ms}, %{})
        {:error, :timeout}
    end
  end

  defp capture(fun) do
    {:returned, fun.()}
  rescue
    e -> {:raised, e}
  end
end
