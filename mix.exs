defmodule Bloodline.MixProject do
  use Mix.Project

  @version "0.1.0"
  @source_url "https://github.com/mjrusso/bloodline"
  @homepage_url "https://mjrusso.github.io/bloodline/"

  def project do
    [
      app: :bloodline,
      version: @version,
      elixir: "~> 1.20",
      start_permanent: Mix.env() == :prod,
      compilers: Mix.compilers() ++ [:bloodline],
      bloodline: bloodline(Mix.env()),
      dialyzer: [plt_add_apps: [:mix]],
      deps: deps(),
      description: "Run Blood programs, including a terminal emulator, in separate OS processes.",
      name: "Bloodline",
      source_url: @source_url,
      homepage_url: @homepage_url,
      package: package(),
      docs: &docs/0
    ]
  end

  def application do
    [extra_applications: [:logger]]
  end

  defp bloodline(env) when env in [:dev, :test] do
    [
      programs: [
        terminal: "bloodline.terminal.main",
        echo: "echo.main",
        watch: "watch_example.main",
        image: "image_example.main",
        grep: "grep_example.main",
        highlight: "highlight_example.main"
      ]
    ]
  end

  # This workspace leaves out the examples, so that projects that depend on
  # Bloodline don't fetch the examples' packages.
  defp bloodline(_env) do
    [workspace: "blood", programs: [terminal: "bloodline.terminal.main"]]
  end

  defp deps do
    [
      {:msgpax, "~> 2.4"},
      {:dialyxir, "~> 1.4", only: [:dev, :test], runtime: false},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:ex_dna, "~> 1.5", only: [:dev, :test], runtime: false},
      {:ex_slop, "~> 0.4", only: [:dev, :test], runtime: false},
      {:ex_doc, "~> 0.40", only: :dev, runtime: false}
    ]
  end

  defp package do
    [
      licenses: ["Apache-2.0"],
      links: %{"GitHub" => @source_url, "Website" => @homepage_url},
      exclude_patterns: [~r/_tests\.blood$/],
      files:
        ~w[lib blood/workspace.blood blood/package.lock blood/bloodline blood/terminal] ++
          ~w[mix.exs README.md CHANGELOG.md LICENSE .formatter.exs]
    ]
  end

  # The logo and badges are for GitHub, so the documentation leaves them out.
  defp docs do
    readme_path = Path.join(Mix.Project.build_path(), "docs/README.md")
    banner = ~r{\A!\[[^\n]*\]\(site/assets/bloodline\.png\)\n\n\[!\[Hex\][^\n]*\n+}
    readme = File.read!("README.md")

    unless readme =~ banner do
      Mix.raise(
        "README.md must start with the Bloodline logo and badges. Update docs/0 in mix.exs if they change."
      )
    end

    File.mkdir_p!(Path.dirname(readme_path))
    File.write!(readme_path, String.replace(readme, banner, ""))

    [
      main: "readme",
      extras: [{readme_path, [source: "README.md"]}, "CHANGELOG.md", "LICENSE"],
      source_ref: "v#{@version}"
    ]
  end
end
