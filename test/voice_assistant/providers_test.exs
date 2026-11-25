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

  test "a stage's provider is configuration, and its own defaults are under it (PROV-6)" do
    assert Providers.provider(:stt) == Groq
    assert Providers.settings(:stt)[:model] == "whisper-large-v3-turbo"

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
