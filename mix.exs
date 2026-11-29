defmodule Eli.MixProject do
  use Mix.Project

  def project do
    [
      app: :eli,
      version: "0.1.0",
      elixir: "~> 1.14",
      start_permanent: false,
      deps: [],
      docs: [main: "readme"]
    ]
  end

  # :iex is needed at runtime for the `h`, `i`, `t`, ... helpers.
  def application do
    [extra_applications: [:logger, :iex]]
  end
end
