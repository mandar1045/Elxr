defmodule Elxr.Hedge do
  @moduledoc """
  Hedged requests: if a call is slow, start a backup copy and take whichever
  answers first.

  Most calls to a service are fast, but a few land on a slow server or a busy
  connection. Hedging cuts that tail latency: after `delay` ms with no answer,
  a second (third, ...) copy of the same call starts. The first `{:ok, value}`
  wins and the other copies are killed.

  Only hedge calls that are safe to repeat, such as reads.

  ## Examples

      iex> Elxr.Hedge.run(fn -> {:ok, :fast} end, delay: 50)
      {:ok, :fast}
  """

  @doc """
  Runs `fun`, starting another copy every `:delay` ms (default 100) until one
  succeeds or `:max_copies` (default 2) are running.

  Returns the first `{:ok, value}`. If every copy fails, returns the last
  error. Gives up with `{:error, :timeout}` after `:timeout` ms (default
  5_000). Each extra copy emits `[:elxr, :hedge, :hedged]` with `%{copy: n}`.
  """
  @spec run((() -> {:ok, term()} | {:error, term()}), keyword()) ::
          {:ok, term()} | {:error, term()}
  def run(fun, opts \\ []) when is_function(fun, 0) do
    delay = Keyword.get(opts, :delay, 100)
    max_copies = Keyword.get(opts, :max_copies, 2)
    deadline = System.monotonic_time(:millisecond) + Keyword.get(opts, :timeout, 5_000)

    state = %{
      fun: fun,
      delay: delay,
      max: max_copies,
      deadline: deadline,
      tasks: [],
      started: 0,
      last_error: nil
    }

    state |> start_copy() |> await()
  end

  defp start_copy(s) do
    task = Task.Supervisor.async_nolink(Elxr.TaskSupervisor, fn -> safe(s.fun) end)
    started = s.started + 1
    if started > 1, do: Elxr.Events.emit([:elxr, :hedge, :hedged], %{copy: started}, %{})
    %{s | tasks: [task | s.tasks], started: started}
  end

  defp await(s) do
    now = System.monotonic_time(:millisecond)
    remaining = max(s.deadline - now, 0)
    can_hedge? = s.started < s.max
    wait = if can_hedge?, do: min(s.delay, remaining), else: remaining
    refs = Enum.map(s.tasks, & &1.ref)

    receive do
      {ref, result} when is_reference(ref) ->
        if ref in refs do
          Process.demonitor(ref, [:flush])
          handle_result(result, drop(s, ref))
        else
          await(s)
        end

      {:DOWN, ref, :process, _pid, reason} ->
        if ref in refs do
          handle_result({:error, {:exit, reason}}, drop(s, ref))
        else
          await(s)
        end
    after
      wait ->
        cond do
          remaining == 0 -> finish(s, {:error, :timeout})
          can_hedge? -> s |> start_copy() |> await()
          true -> await(s)
        end
    end
  end

  defp handle_result({:ok, _} = ok, s), do: finish(s, ok)

  defp handle_result(error, s) do
    s = %{s | last_error: error}

    cond do
      s.tasks != [] -> await(s)
      s.started < s.max -> s |> start_copy() |> await()
      true -> error
    end
  end

  defp finish(s, result) do
    Enum.each(s.tasks, &Task.shutdown(&1, :brutal_kill))
    result
  end

  defp drop(s, ref), do: %{s | tasks: Enum.reject(s.tasks, &(&1.ref == ref))}

  defp safe(fun) do
    case fun.() do
      {:ok, _} = ok -> ok
      {:error, _} = error -> error
      other -> {:error, {:bad_return, other}}
    end
  rescue
    e -> {:error, e}
  end
end
