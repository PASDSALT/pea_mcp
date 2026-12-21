defmodule PeaMCP.MixProject do
  use Mix.Project

  def project do
    [
      app: :pea_mcp,
      version: "0.2.0",
      description: "Connect Pea to Model Context Protocol servers over stdio or Streamable HTTP.",
      source_url: "https://github.com/PASDSALT/pea_mcp",
      package: [
        licenses: ["MIT"],
        links: %{
          "GitHub" => "https://github.com/PASDSALT/pea_mcp",
          "Changelog" => "https://github.com/PASDSALT/pea_mcp/blob/main/CHANGELOG.md"
        },
        files: ~w(lib mix.exs README.md CHANGELOG.md LICENSE .formatter.exs guides examples)
      ],
      elixir: "~> 1.20",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      dialyzer: dialyzer(),
      aliases: aliases(),
      name: "Pea.MCP",
      docs: &docs/0
    ]
  end

  def cli do
    # `mix check` runs `mix test`, which must not run in :dev.
    [preferred_envs: [check: :test]]
  end

  def application do
    [extra_applications: [:logger]]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      {:pea, "~> 0.2.0"},
      {:nimble_options, "~> 1.1"},
      {:jsv, "~> 0.28.3"},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:dialyxir, "~> 1.4", only: [:dev, :test], runtime: false},
      # :test too, so the `docs` step of `mix check` (preferred env: test) can run.
      {:ex_doc, "~> 0.40.3", only: [:dev, :test], runtime: false}
    ]
  end

  # The gate every step has to pass. Dialyzer is last because it's the slowest.
  defp aliases do
    [
      check: [
        "format --check-formatted",
        "compile --warnings-as-errors",
        "credo --strict",
        "docs --warnings-as-errors",
        "test",
        "dialyzer"
      ]
    ]
  end

  defp docs do
    [
      main: "readme",
      source_ref: "v0.2.0",
      # `mix check` builds docs in :test, where test/support is compiled in.
      filter_modules: fn mod, _meta -> not String.starts_with?(inspect(mod), "Pea.MCP.Test.") end,
      extras: ["README.md", "CHANGELOG.md", "guides/howtos/how-to-connect-an-mcp-server.md"],
      groups_for_extras: ["How-to guides": ~r"guides/howtos/"]
    ]
  end

  defp dialyzer do
    [
      plt_file: {:no_warn, "priv/plts/project.plt"},
      plt_core_path: "priv/plts",
      flags: [:error_handling, :unmatched_returns, :extra_return, :missing_return]
    ]
  end
end
