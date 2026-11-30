defmodule VoiceAssistant.DeployTest do
  @moduledoc """
  The shape of the systemd user unit the repository ships (specs/deploy.md,
  DEPLOY-1 to DEPLOY-5).

  The unit is a text file in the tree, so what can be decided without a live
  systemd is decided here: that it is a user unit, that it runs `mix phx.server`
  in the project root by a placeholder rather than one checkout's path, that it
  restarts a server that failed and not one that was stopped, and that it takes
  its keys from the project's `.env` and holds none itself. Installing it goes
  through the user's own manager, so that is a review rule (DEPLOY-6).
  """
  use ExUnit.Case, async: true

  @unit_path Path.expand("../../deploy/stem.service", __DIR__)

  setup_all do
    assert File.regular?(@unit_path)
    %{unit: File.read!(@unit_path)}
  end

  test "the repository ships the unit (DEPLOY-1)", %{unit: unit} do
    assert unit =~ ~r/^\[Unit\]$/m
    assert unit =~ ~r/^\[Service\]$/m
    assert unit =~ ~r/^\[Install\]$/m
  end

  test "it runs mix phx.server in the project root, by placeholder (DEPLOY-2)", %{unit: unit} do
    assert unit =~ ~r/^ExecStart=\S*mix phx\.server$/m
    assert unit =~ ~r/^WorkingDirectory=@PROJECT_ROOT@$/m

    # No checkout's own absolute path is baked into the shipped file.
    directives =
      unit |> String.split("\n") |> Enum.reject(&String.starts_with?(String.trim(&1), "#"))

    refute Enum.any?(directives, &String.contains?(&1, "/home/"))
  end

  test "it is installed for default.target (DEPLOY-3)", %{unit: unit} do
    assert unit =~ ~r/^WantedBy=default\.target$/m
  end

  test "it comes back from a failure and stays stopped after a stop (DEPLOY-4)", %{unit: unit} do
    assert unit =~ ~r/^Restart=on-failure$/m
    assert unit =~ ~r/^RestartSec=\d+$/m
    refute unit =~ ~r/^Restart=always$/m
  end

  test "it takes its environment from the project's .env and holds no key (DEPLOY-5)", %{
    unit: unit
  } do
    assert unit =~ ~r/^EnvironmentFile=-@PROJECT_ROOT@\/\.env$/m
    refute unit =~ ~r/(GROQ_API_KEY|OPENROUTER_API_KEY|OPENAI_API_KEY|ELIA_TOKEN)\s*=/
  end
end
