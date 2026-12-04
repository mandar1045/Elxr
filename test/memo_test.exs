defmodule Elxr.MemoTest do
  use ExUnit.Case, async: false

  defmodule Calc do
    use Elxr.Memo

    defmemo square(x, counter) do
      :counters.add(counter, 1, 1)
      x * x
    end

    defmemo short_lived(counter), ttl: 20 do
      :counters.add(counter, 1, 1)
      :value
    end

    defmemo no_args() do
      :constant
    end
  end

  setup do
    Elxr.Cache.clear()
    {:ok, counter: :counters.new(1, [])}
  end

  test "caches results per argument", %{counter: c} do
    assert Calc.square(3, c) == 9
    assert Calc.square(3, c) == 9
    assert :counters.get(c, 1) == 1
    assert Calc.square(4, c) == 16
    assert :counters.get(c, 1) == 2
  end

  test "respects ttl", %{counter: c} do
    Calc.short_lived(c)
    Calc.short_lived(c)
    assert :counters.get(c, 1) == 1
    Process.sleep(30)
    Calc.short_lived(c)
    assert :counters.get(c, 1) == 2
  end

  test "forget/3 drops one result", %{counter: c} do
    Calc.square(5, c)
    Elxr.Memo.forget(Calc, :square, [5, c])
    Calc.square(5, c)
    assert :counters.get(c, 1) == 2
  end

  test "zero-argument functions work" do
    assert Calc.no_args() == :constant
  end

  test "pattern arguments are rejected at compile time" do
    code =
      quote do
        defmodule Bad do
          use Elxr.Memo
          defmemo(f({:tuple, x}), do: x)
        end
      end

    assert_raise ArgumentError, ~r/must be variables/, fn -> Code.eval_quoted(code) end
  end
end
