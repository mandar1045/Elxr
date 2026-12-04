defmodule Elxr.Application do
  @moduledoc false
  use Application

  @impl true
  def start(_type, _args) do
    children = [
      Elxr.Events,
      {Registry, keys: :unique, name: Elxr.Registry},
      {Task.Supervisor, name: Elxr.TaskSupervisor},
      Elxr.SingleFlight,
      Elxr.Debounce,
      {Elxr.Cache, Application.get_env(:elxr, Elxr.Cache, [])},
      Elxr.RateLimiter,
      Elxr.SlidingWindow
    ]

    Supervisor.start_link(children, strategy: :one_for_one, name: Elxr.Supervisor)
  end
end
