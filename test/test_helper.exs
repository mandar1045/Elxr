defmodule Elxr.EventCapture do
  @moduledoc false
  import ExUnit.Callbacks, only: [on_exit: 1]

  @doc """
  Forwards every `event` to the calling test process as
  `{:event, event, measurements, metadata}`, until the test ends.
  """
  def capture(events) when is_list(events) do
    parent = self()
    id = make_ref()
    events = if is_atom(hd(events)), do: [events], else: events

    :ok =
      Elxr.Events.attach_many(id, events, fn e, m, meta ->
        send(parent, {:event, e, m, meta})
      end)

    on_exit(fn -> Elxr.Events.detach(id) end)
    :ok
  end
end

ExUnit.start()
