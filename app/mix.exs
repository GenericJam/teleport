defmodule Teleport.MixProject do
  use Mix.Project

  def project do
    [
      app: :teleport,
      version: "0.1.0",
      elixir: "~> 1.18",
      start_permanent: false,
      deps: deps(),
      aliases: aliases(),
      erlc_paths: ["src"],
      erlc_options: [:debug_info],
      elixirc_paths: elixirc_paths(Mix.env())
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_env), do: ["lib"]

  def application do
    [extra_applications: [:logger]]
  end

  defp deps do
    [
      {:mob, "~> 0.9.35"},
      # 0.7.33: cpp_archive isolate_symbols, which mob_webrtc's native build needs.
      {:mob_dev, "~> 0.7.33", only: :dev, runtime: false},
      # mix mob.icon --source (resizes icon_source.png, made from icon.svg).
      {:image, "~> 0.54", only: :dev, runtime: false},
      {:ecto_sqlite3, "~> 0.18"},
      {:mob_webrtc, "~> 0.1.1"},
      # Fork until elixir-webrtc/ex_ice merges the fix: TURN packets go to the
      # relay candidate of the server that sent them (two UDP TURN servers on
      # one socket crashed ExTURN.Client with FunctionClauseError).
      {:ex_ice, github: "GenericJam/ex_ice", branch: "fix-turn-relay-routing", override: true},
      # The camera, its H264 encoder and the self-view (MobCamera.PreviewView) for video calls.
      {:mob_camera, "~> 0.2.0"},
      {:mint_web_socket, "~> 1.0"},
      # Its CA bundle is compiled into Teleport.Certs: the device has no system bundle OTP reads.
      {:castore, "~> 1.0"},
      # Code quality — Credo + ex_slop (catches AI-generated patterns
      # like blanket rescue, narrator docs, redundant Enum chains, etc).
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:ex_slop, "~> 0.4.2", only: [:dev, :test], runtime: false}
    ]
  end

  # Shorthands for the common mob workflows — `mix deploy` is `mix mob.deploy`,
  # etc. Extra args pass through to the underlying task, so `mix deploy
  # --device <udid>` works as expected.
  defp aliases do
    [
      connect: ["mob.connect"],
      deploy: ["mob.deploy"],
      watch: ["mob.watch"],
      icon: ["mob.icon"],
      ios: ["mob.deploy --ios"],
      "ios.native": ["mob.deploy --native --ios"],
      android: ["mob.deploy --android"],
      "android.native": ["mob.deploy --native --android"]
    ]
  end
end
