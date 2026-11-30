defmodule VoiceAssistant.DeployTest do
  @moduledoc """
  The shape of the systemd user units the repository ships (specs/deploy.md,
  DEPLOY-1 to DEPLOY-5, DEPLOY-8 to DEPLOY-12 and DEPLOY-14 to DEPLOY-16).

  The unit is a text file in the tree, so what can be decided without a live
  systemd is decided here: that it is a user unit, that it runs `mix phx.server`
  in the project root by a placeholder rather than one checkout's path, that it
  restarts a server that failed and not one that was stopped, and that it takes
  its keys from the project's `.env` and holds none itself. Installing it goes
  through the user's own manager, so that is a review rule (DEPLOY-6).
  """
  use ExUnit.Case, async: true

  @unit_path Path.expand("../../deploy/stem.service", __DIR__)
  @piper_unit_path Path.expand("../../deploy/piper.service", __DIR__)
  @sherpa_unit_path Path.expand("../../deploy/sherpa.service", __DIR__)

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

  describe "the Piper service unit (DEPLOY-8 to DEPLOY-12)" do
    setup do
      assert File.regular?(@piper_unit_path)
      %{piper: File.read!(@piper_unit_path)}
    end

    test "the repository ships the unit (DEPLOY-8)", %{piper: piper} do
      assert piper =~ ~r/^\[Unit\]$/m
      assert piper =~ ~r/^\[Service\]$/m
      assert piper =~ ~r/^\[Install\]$/m
    end

    test "it runs Piper's HTTP server from the installation, by placeholder (DEPLOY-9)", %{
      piper: piper
    } do
      assert piper =~ ~r/^ExecStart=@PIPER_HOME@\S* -m piper\.http_server\b/m

      # No machine's own installation path is baked into the shipped file.
      directives =
        piper |> String.split("\n") |> Enum.reject(&String.starts_with?(String.trim(&1), "#"))

      refute Enum.any?(directives, &String.contains?(&1, "/home/"))
    end

    test "it serves the provider's own address, with the voices installed (DEPLOY-10)", %{
      piper: piper
    } do
      assert piper =~ ~r/^ExecStart=.*--host 127\.0\.0\.1\b/m
      assert piper =~ ~r/^ExecStart=.*--port 5000\b/m
      assert piper =~ ~r/^ExecStart=.*--data-dir @PIPER_HOME@\/voices\b/m
    end

    test "it is installed for default.target (DEPLOY-11)", %{piper: piper} do
      assert piper =~ ~r/^WantedBy=default\.target$/m
    end

    test "it comes back from a failure and stays stopped after a stop (DEPLOY-12)", %{
      piper: piper
    } do
      assert piper =~ ~r/^Restart=on-failure$/m
      assert piper =~ ~r/^RestartSec=\d+$/m
      refute piper =~ ~r/^Restart=always$/m
    end
  end

  describe "the speech service unit (DEPLOY-14 to DEPLOY-16)" do
    setup do
      assert File.regular?(@sherpa_unit_path)
      %{sherpa: File.read!(@sherpa_unit_path)}
    end

    test "the repository ships the unit (DEPLOY-14)", %{sherpa: sherpa} do
      assert sherpa =~ ~r/^\[Unit\]$/m
      assert sherpa =~ ~r/^\[Service\]$/m
      assert sherpa =~ ~r/^\[Install\]$/m
    end

    test "it runs the service from the installation's own environment, by placeholder (DEPLOY-15)",
         %{sherpa: sherpa} do
      assert sherpa =~ ~r/^ExecStart=@SHERPA_HOME@\/venv\/bin\/python\s+\S*server\.py\b/m
      assert sherpa =~ ~r/^WorkingDirectory=@SHERPA_HOME@$/m

      # No machine's own absolute path is baked into the shipped file, and no key
      # is held in it either: the service has none (SHERPA-8, DEPLOY-5).
      directives =
        sherpa |> String.split("\n") |> Enum.reject(&String.starts_with?(String.trim(&1), "#"))

      refute Enum.any?(directives, &String.contains?(&1, "/home/"))
      refute sherpa =~ ~r/(GROQ_API_KEY|OPENROUTER_API_KEY|OPENAI_API_KEY|ELIA_TOKEN)\s*=/
    end

    test "it serves the provider's own default address (DEPLOY-15)", %{sherpa: sherpa} do
      assert sherpa =~ ~r/^ExecStart=.*--host 127\.0\.0\.1\b/m
      assert sherpa =~ ~r/^ExecStart=.*--port 5001\b/m
      assert sherpa =~ ~r/^ExecStart=.*--model-dir @SHERPA_HOME@\/models\b/m
      assert sherpa =~ ~r/^ExecStart=.*--voice-dir @SHERPA_HOME@\/voices\b/m
    end

    test "it is installed for default.target (DEPLOY-16)", %{sherpa: sherpa} do
      assert sherpa =~ ~r/^WantedBy=default\.target$/m
    end

    test "it comes back from a failure and stays stopped after a stop (DEPLOY-16)", %{
      sherpa: sherpa
    } do
      assert sherpa =~ ~r/^Restart=on-failure$/m
      assert sherpa =~ ~r/^RestartSec=\d+$/m
      refute sherpa =~ ~r/^Restart=always$/m
    end
  end
end
