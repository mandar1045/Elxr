defmodule Elxr.SlidingWindowTest do
  use ExUnit.Case, async: false
  doctest Elxr.SlidingWindow

  alias Elxr.SlidingWindow

  setup do
    bucket = {:sw, make_ref()}
    on_exit(fn -> SlidingWindow.reset(bucket) end)
    {:ok, bucket: bucket}
  end

  test "allows up to the limit then denies", %{bucket: b} do
    for left <- 2..0//-1, do: assert({:allow, ^left} = SlidingWindow.hit(b, 3, 60_000))
    assert {:deny, 3} = SlidingWindow.hit(b, 3, 60_000)
    assert SlidingWindow.count(b, 60_000) == 3
  end

  test "denied hits are not counted", %{bucket: b} do
    SlidingWindow.hit(b, 1, 60_000)
    for _ <- 1..5, do: SlidingWindow.hit(b, 1, 60_000)
    assert SlidingWindow.count(b, 60_000) == 1
  end

  test "the previous window fades out", %{bucket: b} do
    window = 40
    for _ <- 1..4, do: SlidingWindow.hit(b, 4, window)
    assert {:deny, _} = SlidingWindow.hit(b, 4, window)

    # two full windows later nothing from the old window remains
    Process.sleep(window * 2 + 5)
    assert SlidingWindow.count(b, window) == 0
    assert {:allow, 3} = SlidingWindow.hit(b, 4, window)
  end

  test "concurrent hits never exceed the limit", %{bucket: b} do
    allowed =
      1..200
      |> Task.async_stream(fn _ -> SlidingWindow.hit(b, 50, 60_000) end, max_concurrency: 50)
      |> Enum.count(fn {:ok, r} -> match?({:allow, _}, r) end)

    assert allowed == 50
  end

  test "denials are emitted as events", %{bucket: b} do
    Elxr.EventCapture.capture([:elxr, :sliding_window, :deny])
    SlidingWindow.hit(b, 1, 60_000)
    SlidingWindow.hit(b, 1, 60_000)
    assert_received {:event, _, %{count: 1}, %{bucket: ^b, limit: 1}}
  end

  test "sweep removes windows that have fully passed", %{bucket: b} do
    SlidingWindow.hit(b, 10, 10)
    Process.sleep(35)
    assert SlidingWindow.sweep() >= 1
  end
end
