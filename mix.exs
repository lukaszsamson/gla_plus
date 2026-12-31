defmodule GlaPlus.MixProject do
  use Mix.Project

  def project do
    [
      app: :gla_plus,
      version: "0.1.0-beta.4",
      elixir: "~> 1.19",
      start_permanent: Mix.env() == :prod,
      elixirc_paths: if(Mix.env() == :test, do: ["lib", "test/support"], else: ["lib"]),
      test_ignore_filters: [~r"^test/fixtures/", ~r"^test/support/"],
      deps: deps(),
      source_url: "https://github.com/lukaszsamson/gla_plus",
      description:
        "Model checks how Elixir/OTP processes interact: compiles the modules' Core Erlang to TLA+ and explores every schedule with TLC.",
      package: package(),
      # (Mix for the tasks, the compiler application for cerl; ExUnit is
      # used by nothing in lib)
      dialyzer: [
        plt_add_apps: [:mix, :compiler],
        flags: [:error_handling, :unknown],
        ignore_warnings: ".dialyzer_ignore.exs"
      ],
      docs: [
        main: "readme",
        extras: [
          "README.md",
          "guides/getting_started.md",
          "guides/scenarios_and_properties.md",
          "guides/distributed_scenarios.md",
          "guides/stubs.md",
          "guides/what_a_result_means.md",
          "guides/commands.md",
          "CHANGELOG.md"
        ],
        groups_for_extras: [
          Guides: ~r"guides/"
        ],
        groups_for_modules: [
          "Writing and running checks": [
            GlaPlus,
            GlaPlus.Check,
            GlaPlus.Scenario,
            GlaPlus.Laws,
            GlaPlus.Laws.Error,
            GlaPlus.Laws.Distributed,
            GlaPlus.Operation,
            GlaPlus.Model,
            GlaPlus.Node
          ],
          "Comparing with real nodes": [
            GlaPlus.TwoNodes,
            GlaPlus.ThreeNodes
          ],
          "Mix tasks": [
            Mix.Tasks.Gla.Check,
            Mix.Tasks.Gla.Replay,
            Mix.Tasks.Gla.Diff,
            Mix.Tasks.Gla.Profile,
            Mix.Tasks.Gla.Bench,
            Mix.Tasks.Gla.Compare,
            Mix.Tasks.Gla.Coverage,
            Mix.Tasks.Gla.Core,
            Mix.Tasks.Gla.Census,
            Mix.Tasks.Gla.Survey
          ],
          Internals: [
            GlaPlus.Diagnosis,
            GlaPlus.DiagnosisGraph,
            GlaPlus.Shorter,
            GlaPlus.Census,
            GlaPlus.Compiler,
            GlaPlus.Emit,
            GlaPlus.Loader,
            GlaPlus.Prelude,
            GlaPlus.Replay,
            GlaPlus.Replay.Local,
            GlaPlus.Replay.Nodes,
            GlaPlus.RunDir,
            GlaPlus.Survey,
            GlaPlus.TLC,
            GlaPlus.TLC.Output,
            GlaPlus.TLC.Value,
            GlaPlus.Models.Global,
            GlaPlus.Models.Pg,
            GlaPlus.Models.Regex,
            GlaPlus.Models.Registry,
            GlaPlus.Models.TaskStream
          ]
        ]
      ]
    ]
  end

  defp package do
    [
      licenses: ["Apache-2.0"],
      links: %{"GitHub" => "https://github.com/lukaszsamson/gla_plus"},
      files:
        ~w(lib priv guides examples scenarios/results_props.tla mix.exs README.md CHANGELOG.md LICENSE .formatter.exs)
    ]
  end

  # Run "mix help compile.app" to learn about applications.
  # (:compiler: GlaPlus.Compiler works on Core Erlang with :cerl and
  # :cerl_trees, which are OTP's compiler application's)
  def application do
    [
      extra_applications: [:logger, :crypto, :inets, :ssl, :public_key, :compiler]
    ]
  end

  # Run "mix help deps" to learn about dependencies.
  defp deps do
    [
      {:ex_doc, "~> 0.34", only: :dev, runtime: false},
      {:dialyxir, "~> 1.4", only: [:dev, :test], runtime: false},
      {:stream_data, "~> 1.1", only: :test},
      {:gen_stage, "1.3.2", only: :test, runtime: false},
      {:delta_crdt, "0.6.4", only: :test, runtime: false},
      {:merkle_map, "0.2.1", only: :test, runtime: false},
      # (an abstract specification written with TLX, for `refines:`;
      # test/step65_laws_test.exs)
      {:tlx, "~> 0.5", only: :test, runtime: false},
      # (the pool that test/step56_finch_pool_test.exs checks, unmodified;
      # the exact version: the test also builds a mutant from its source)
      {:finch, "0.21.0", only: :test, runtime: false}
    ]
  end
end
