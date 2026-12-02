defmodule VoiceAssistant.ProvidersTest do
  # What a stage's provider is, and its key, live in global configuration, so
  # these tests put it back as they found it rather than running beside others.
  use ExUnit.Case, async: false

  alias VoiceAssistant.FakeSTT
  alias VoiceAssistant.Providers
  alias VoiceAssistant.Speech.STT.Groq

  setup do
    original = Application.get_env(:voice_assistant, :stt)

    on_exit(fn ->
      if original,
        do: Application.put_env(:voice_assistant, :stt, original),
        else: Application.delete_env(:voice_assistant, :stt)
    end)

    %{original: original}
  end

  # PROV-15: what the tree ships pointed at speech in and speech out is the local
  # speech service, which reads no key (PROV-13), so a call needs none for
  # either; the model is the only stage pointed at a vendor.
  test "the tree ships speech in and out on the local service (PROV-15)" do
    assert Providers.provider(:stt) == VoiceAssistant.Speech.STT.Sherpa
    assert Providers.provider(:tts) == VoiceAssistant.Speech.TTS.Sherpa
    assert Providers.provider(:llm) == VoiceAssistant.Chat.LLM.OpenRouter

    for stage <- [:stt, :tts] do
      refute Keyword.has_key?(Providers.settings(stage), :api_key)
      assert {:error, message} = Providers.key(stage)
      assert message =~ "has no key"
    end

    # The recogniser is the parakeet transducer the service loads, paced by the
    # provider's own three seconds because a hypothesis there is a whole decode
    # (SHERPA-6, SHERPA-7, `specs/sherpa.md`); the voice is the service's own
    # until one is named (SHERPA-4); and both stages reach the service at the
    # address `:sherpa` gives (SHERPA-2).
    assert Providers.settings(:stt)[:model] == "sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8"
    assert Providers.settings(:stt)[:partial_interval_ms] == 3000
    assert Providers.settings(:tts)[:voice] == nil
    assert Providers.settings(:stt)[:url] == Providers.settings(:tts)[:url]
    assert Providers.settings(:stt)[:url] == VoiceAssistant.Speech.STT.Sherpa.defaults()[:url]
  end

  test "a stage's provider is configuration, and its own defaults are under it (PROV-6)" do
    assert Providers.provider(:stt) == VoiceAssistant.Speech.STT.Sherpa

    Application.put_env(:voice_assistant, :stt, provider: FakeSTT, model: "test-model")

    assert Providers.provider(:stt) == FakeSTT
    assert Providers.settings(:stt)[:model] == "test-model"
    # The provider's own defaults are still there, under the configuration.
    assert Providers.settings(:stt)[:partial_interval_ms] == 30
  end

  test "a stage's key can be given as an option, over its configuration (PROV-6, PROV-7)" do
    Application.put_env(:voice_assistant, :stt, provider: FakeSTT, api_key: "configured")

    assert Providers.key(:stt) == {:ok, "configured"}
    assert Providers.key(:stt, api_key: "option") == {:ok, "option"}
  end

  test "a missing key is an error naming the stage, and never a raise (PROV-7)" do
    assert {:error, message} = Providers.key(:stt, api_key: nil)
    assert message =~ ":stt"
    assert message =~ "no key"
    assert message =~ "environment"

    assert {:error, message} = Providers.key(:tts, [])
    assert message =~ ":tts"

    assert {:error, _} = Providers.key(:stt, api_key: "")
  end

  # LAT-9: the budget a stage is held to is the share its own provider declares,
  # so it travels with the provider and not with the machine — and a stage
  # pointed at another provider is held to that provider's share.
  test "a stage's budget is the share its provider declares (LAT-9)" do
    assert Providers.budget(:stt) == [stt_budget_ms: 1200]
    assert Providers.budget(:tts) == [tts_budget_ms: 600]
    assert Providers.budget(:llm) == [llm_budget_ms: 750]

    # The same provider by name, and none at all, are the configured one.
    assert Providers.budget(:tts, nil) == Providers.budget(:tts)
    assert Providers.budget(:tts, VoiceAssistant.Speech.TTS.Sherpa) == [tts_budget_ms: 600]

    # Another vendor: its own share, and a provider that declares none has no
    # budget rather than another vendor's.
    assert Providers.budget(:tts, VoiceAssistant.Speech.TTS.Groq) == [tts_budget_ms: 300]
    assert Providers.budget(:stt, VoiceAssistant.Speech.STT.Groq) == [stt_budget_ms: 450]
    assert Providers.budget(:stt, FakeSTT) == []
  end

  # PROV-14: a stage pointed at another provider than its configured one is
  # built from that provider's own defaults, so the configured vendor's address
  # and key reach no other vendor — which is what a lab page's choice does
  # (`specs/lab.md`, LAB-7).
  test "a stage pointed at another provider takes that provider's own defaults (PROV-14)" do
    Application.put_env(:voice_assistant, :stt,
      provider: Groq,
      model: "whisper-large-v3",
      api_key: "configured-key",
      url: "https://vendor.example/v1",
      options: [partial_interval_ms: 250]
    )

    # The provider it is configured with, and no provider named at all: its
    # configuration as it stands, key and address included (PROV-6).
    assert Providers.settings(:stt, Groq) == Providers.settings(:stt)
    assert Providers.settings(:stt, nil) == Providers.settings(:stt)
    assert Providers.settings(:stt, Groq)[:api_key] == "configured-key"
    assert Providers.settings(:stt)[:url] == "https://vendor.example/v1"

    # Another provider: its own defaults, under the stage's options, and not one
    # setting of the configured vendor's.
    sherpa = Providers.settings(:stt, VoiceAssistant.Speech.STT.Sherpa)

    assert sherpa[:provider] == VoiceAssistant.Speech.STT.Sherpa
    assert sherpa[:url] == VoiceAssistant.Speech.STT.Sherpa.defaults()[:url]
    assert sherpa[:url] != "https://vendor.example/v1"
    refute Keyword.has_key?(sherpa, :api_key)
    assert sherpa[:model] == VoiceAssistant.Speech.STT.Sherpa.defaults()[:model]
    # What is the stage's own rather than a vendor's still applies (PROV-6).
    assert sherpa[:partial_interval_ms] == 250
  end

  test "the proxy the environment names becomes the request options (PROV-10)" do
    assert Providers.req_options("http://127.0.0.1:34128") ==
             [finch: [conn_opts: [proxy: {:http, "127.0.0.1", 34128, []}]]]

    assert [finch: [conn_opts: conn_opts]] = Providers.req_options("https://proxy.internal:8080")
    assert conn_opts[:proxy] == {:https, "proxy.internal", 8080, []}

    # Credentials in the proxy URL are sent to the proxy, not to the vendor.
    assert [finch: [conn_opts: conn_opts]] = Providers.req_options("http://user:pw@proxy:3128")
    assert [{"proxy-authorization", "Basic " <> _}] = conn_opts[:proxy_headers]
  end

  test "the environment's own proxy is what a request gets (PROV-10)" do
    original = System.get_env("https_proxy")

    System.put_env("https_proxy", "http://127.0.0.1:34128")

    on_exit(fn ->
      if original,
        do: System.put_env("https_proxy", original),
        else: System.delete_env("https_proxy")
    end)

    assert [finch: [conn_opts: [proxy: {:http, "127.0.0.1", 34128, []}]]] =
             Providers.req_options()
  end

  test "no proxy, or a value that is not one, is no options at all (PROV-10)" do
    assert Providers.req_options(nil) == []
    assert Providers.req_options("") == []
    assert Providers.req_options("not a url") == []
    assert Providers.req_options("127.0.0.1:34128") == []
  end

  test "the call path's own modules name no vendor (PROV-1)" do
    paths = Path.wildcard("lib/voice_assistant/*.ex") -- ["lib/voice_assistant/providers.ex"]

    for path <- paths do
      refute File.read!(path) =~ ~r/(Speech|Chat)\.[A-Z][A-Za-z]*\.(Groq|OpenAI|OpenRouter)/,
             "#{path} names a vendor module; a stage's provider comes from configuration"
    end
  end
end
