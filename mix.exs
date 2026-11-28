defmodule GlaPlus.MixProject do
  use Mix.Project

  def project do
    [
      app: :gla_plus,
      version: "0.1.0",
      elixir: "~> 1.21-dev",
      start_permanent: Mix.env() == :prod,
      elixirc_paths: if(Mix.env() == :test, do: ["lib", "test/support"], else: ["lib"]),
      test_ignore_filters: [~r"^test/fixtures/", ~r"^test/support/"],
      deps: deps(),
      description:
        "Model checks how Elixir/OTP processes interact: compiles the modules' Core Erlang to TLA+ and explores every schedule with TLC.",
      package: package(),
      docs: [
        main: "readme",
        extras: [
          "README.md",
          "guides/getting_started.md",
          "guides/scenarios_and_properties.md",
          "guides/what_a_result_means.md"
        ]
      ]
    ]
  end

  # Not publishable yet: a licence has to be chosen (`licenses:`, and a
  # LICENSE file) and `links:` needs the repository's address. `mix
  # hex.build` refuses until both are there.
  defp package do
    [
      files:
        ~w(lib priv guides examples scenarios/results_props.tla mix.exs README.md .formatter.exs)
    ]
  end

  # Run "mix help compile.app" to learn about applications.
  def application do
    [
      extra_applications: [:logger, :crypto]
    ]
  end

  # Run "mix help deps" to learn about dependencies.
  defp deps do
    [
      # {:dep_from_hexpm, "~> 0.3.0"},
      # {:dep_from_git, git: "https://github.com/elixir-lang/my_dep.git", tag: "0.1.0"}
    ]
  end
end
