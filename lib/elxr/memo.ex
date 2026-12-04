defmodule Elxr.Memo do
  @moduledoc """
  Memoize functions with `defmemo`: results are cached in `Elxr.Cache` and
  concurrent first calls compute the value only once.

      defmodule Prices do
        use Elxr.Memo

        defmemo price(sku), ttl: :timer.minutes(5) do
          PricingApi.fetch(sku)
        end
      end

  `defmemo` defines an ordinary public function. Arguments must be plain
  variables. The cache key is `{module, function, args}`, so different
  arguments are cached separately. The default TTL is 5 minutes; pass
  `ttl: :infinity` to keep results until `forget/3` or `Elxr.Cache.clear/0`.
  """

  @doc false
  defmacro __using__(_opts) do
    quote do
      import Elxr.Memo, only: [defmemo: 2, defmemo: 3]
    end
  end

  @doc "Defines a memoized function. See the module docs."
  defmacro defmemo(head, opts \\ [], body) do
    {opts, body} = split(opts, body)
    {name, args} = name_and_args(head)
    ttl = Keyword.get(opts, :ttl, :timer.minutes(5))

    quote do
      def unquote(name)(unquote_splicing(args)) do
        key = {__MODULE__, unquote(name), unquote(args)}

        {:ok, value} =
          Elxr.Cache.fetch(key, fn -> {:ok, unquote(body)} end, unquote(ttl))

        value
      end
    end
  end

  @doc "Drops the cached result of `module.function(args...)`."
  @spec forget(module(), atom(), list()) :: :ok
  def forget(module, function, args) when is_list(args) do
    Elxr.Cache.delete({module, function, args})
  end

  # `defmemo f(x), ttl: 1 do ... end` arrives as (head, [ttl: 1, do: body]),
  # `defmemo f(x) do ... end` as (head, [do: body]).
  defp split(opts, do: body), do: {opts, body}

  defp split(opts, body) when is_list(body) do
    {Keyword.delete(body, :do) ++ opts, Keyword.fetch!(body, :do)}
  end

  defp name_and_args({:when, _, _}) do
    raise ArgumentError, "defmemo does not support guards"
  end

  defp name_and_args({name, _meta, args}) when is_atom(name) do
    args = args || []

    Enum.each(args, fn
      {var, _, ctx} when is_atom(var) and is_atom(ctx) ->
        :ok

      other ->
        raise ArgumentError, "defmemo arguments must be variables, got: #{Macro.to_string(other)}"
    end)

    {name, args}
  end
end
