defmodule Mix.Tasks.AshAgenticWeb.Gen do
  @shortdoc "Generates AshDesk's agentic web assets from the Ash domain"
  @moduledoc """
  Generates the AshDesk agentic web assets from the compiled Ash domain,
  resource actions, public attributes, arguments and JSON:API routes.

      mix ash_agentic_web.gen
      mix ash_agentic_web.gen --check

  Without flags the task writes the deterministic files under `priv/static/`.
  With `--check` it writes nothing and fails if any file on disk differs from
  the freshly generated output.
  """

  use Mix.Task

  alias AshDesk.AgenticWeb.Generator

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("compile")

    case OptionParser.parse(args, strict: [check: :boolean]) do
      {opts, [], []} ->
        if Keyword.get(opts, :check, false) do
          check!()
        else
          write!()
        end

      _other ->
        Mix.raise("Usage: mix ash_agentic_web.gen [--check]")
    end
  end

  defp write! do
    paths = Generator.write!()
    Mix.shell().info("Generated #{length(paths)} agentic web asset files under priv/static.")
  end

  defp check! do
    case Generator.check() do
      :ok ->
        Mix.shell().info("Agentic web assets are up to date.")

      {:error, stale} ->
        Mix.raise(
          "Agentic web assets are out of date: #{Enum.join(stale, ", ")}. " <>
            "Run mix ash_agentic_web.gen."
        )
    end
  end
end
