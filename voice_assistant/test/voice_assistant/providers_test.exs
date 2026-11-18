defmodule VoiceAssistant.ProvidersTest do
  use ExUnit.Case, async: false

  alias VoiceAssistant.Providers

  test "resolves the configured provider for every stage" do
    assert Providers.provider(:stt) == VoiceAssistant.Speech.STT.Groq
    assert Providers.provider(:llm) == VoiceAssistant.Chat.LLM.OpenRouter
    assert Providers.provider(:tts) == VoiceAssistant.Speech.TTS.OpenAI
  end

  test "config/1 returns the stage options" do
    assert Providers.config(:llm)[:model] == "openai/gpt-4o-mini"
    assert is_integer(Providers.config(:llm)[:max_history])
  end

  test "api_key prefers the call options" do
    assert {:ok, "from-call"} =
             Providers.api_key([api_key: "from-call"], "SOME_KEY", :openrouter_api_key)
  end

  test "api_key falls back to the application environment" do
    previous = Application.get_env(:voice_assistant, :openrouter_api_key)
    Application.put_env(:voice_assistant, :openrouter_api_key, "from-config")
    on_exit(fn -> Application.put_env(:voice_assistant, :openrouter_api_key, previous) end)

    assert {:ok, "from-config"} = Providers.api_key([], "OPENROUTER_API_KEY", :openrouter_api_key)
  end

  test "api_key reports a missing key" do
    previous = Application.get_env(:voice_assistant, :openrouter_api_key)
    Application.put_env(:voice_assistant, :openrouter_api_key, nil)
    on_exit(fn -> Application.put_env(:voice_assistant, :openrouter_api_key, previous) end)

    assert {:error, {:missing_api_key, "OPENROUTER_API_KEY"}} =
             Providers.api_key([], "OPENROUTER_API_KEY", :openrouter_api_key)
  end
end
