defmodule VoiceAssistant.PipelineTest do
  use ExUnit.Case, async: false

  alias VoiceAssistant.Fakes
  alias VoiceAssistant.Pipeline

  setup do
    previous =
      for stage <- [:stt, :llm, :tts], into: %{} do
        {stage, Application.get_env(:voice_assistant, stage)}
      end

    Application.put_env(:voice_assistant, :stt, provider: Fakes.STT)

    Application.put_env(:voice_assistant, :llm,
      provider: Fakes.LLM,
      system_prompt: "Be brief.",
      max_history: 4
    )

    Application.put_env(:voice_assistant, :tts, provider: Fakes.TTS)

    on_exit(fn ->
      for {stage, value} <- previous, do: Application.put_env(:voice_assistant, stage, value)
    end)

    :ok
  end

  test "runs audio through speech-to-text, the LLM and text-to-speech" do
    assert {:ok, result} = Pipeline.run("raw audio")

    assert result.transcript == "what is the meaning of life"
    assert result.reply == "Forty two."
    assert result.audio == "fake-mp3-audio"

    assert_received {:stt_call, "raw audio", _opts}

    assert_received {:llm_call, messages, _opts}
    assert Enum.map(messages, & &1["role"]) == ["system", "user"]
    assert hd(messages)["content"] == "Be brief."
    assert List.last(messages)["content"] == "what is the meaning of life"

    assert_received {:tts_call, "Forty two.", _opts}
  end

  test "trims history to the configured number of messages" do
    history = for i <- 1..10, do: %{"role" => "user", "content" => "turn #{i}"}

    assert {:ok, _result} = Pipeline.run("audio", history: history)

    assert_received {:llm_call, messages, _opts}

    # system prompt + 4 kept history messages + the new user message
    assert length(messages) == 6
    assert Enum.at(messages, 1)["content"] == "turn 7"
    assert List.last(messages)["content"] == "what is the meaning of life"
  end

  test "passes provider errors through without calling later stages" do
    Application.put_env(:voice_assistant, :llm, provider: Fakes.ErrorLLM)

    assert {:error, {:http_error, 429, _body}} = Pipeline.run("audio")
    refute_received {:tts_call, _, _}
  end

  test "reports a missing API key instead of calling out" do
    previous_key = Application.get_env(:voice_assistant, :groq_api_key)
    Application.put_env(:voice_assistant, :groq_api_key, nil)
    Application.put_env(:voice_assistant, :stt, provider: VoiceAssistant.Speech.STT.Groq)

    on_exit(fn -> Application.put_env(:voice_assistant, :groq_api_key, previous_key) end)

    assert {:error, {:missing_api_key, "GROQ_API_KEY"}} = Pipeline.run("audio")
    refute_received {:llm_call, _, _}
  end
end
