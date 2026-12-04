defmodule Elxr.MixProject do
  use Mix.Project

  @version "0.1.0"

  def project do
    [
      app: :elxr,
      version: @version,
      elixir: "~> 1.14",
      start_permanent: Mix.env() == :prod,
      deps: [],
      description:
        "Resilience toolkit for Elixir: TTL cache, rate limiter, circuit breaker and retries.",
      docs: [main: "Elxr"]
    ]
  end

  def application do
    [
      extra_applications: [:logger],
      mod: {Elxr.Application, []}
    ]
  end
end
