# The code under check, and nothing else: Horde and what it runs on, fetched
# from hex into _gla/horde (see ../env.sh), apart from the dependencies of GLA+.
defmodule HordeCampaign.MixProject do
  use Mix.Project

  def project do
    [app: :horde_campaign, version: "0.0.0", deps: deps(), elixirc_paths: []]
  end

  defp deps do
    [
      {:horde, "0.10.0"},
      {:delta_crdt, "0.6.6"},
      {:merkle_map, "0.2.2"},
      {:libring, "1.8.0"},
      {:telemetry, "1.4.3"},
      {:telemetry_poller, "1.3.0"}
    ]
  end
end
