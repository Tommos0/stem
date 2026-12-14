defmodule VoiceAssistant.Speech.STT.GroqTest do
  # Groq's transcription API against an in-process `Plug` (PROV-8, HARNESS-6):
  # the request the provider builds and the answer it parses, with no network
  # and no key.
  use ExUnit.Case, async: true

  alias VoiceAssistant.Speech.STT
  alias VoiceAssistant.Speech.STT.Groq
  alias VoiceAssistant.TestAudio

  @url "https://api.groq.com/openai/v1/audio/transcriptions"

  test "the audio is wrapped in a WAV container (PROV-8)" do
    pcm = TestAudio.tone(50)
    bytes = byte_size(pcm)

    assert <<"RIFF", riff_size::little-32, "WAVE", "fmt ", 16::little-32, 1::little-16,
             1::little-16, 16_000::little-32, 32_000::little-32, 2::little-16, 16::little-16,
             "data", ^bytes::little-32, data::binary>> = Groq.wav(pcm)

    assert riff_size == byte_size(Groq.wav(pcm)) - 8
    assert data == pcm
  end

  test "the request uploads the audio with the model and the key (PROV-8)" do
    plug = plug(200, Jason.encode!(%{"text" => "hello there"}))

    assert Groq.transcribe(TestAudio.tone(50), settings(plug)) == {:ok, "hello there"}

    assert_receive {:request, headers, body}
    assert {"authorization", "Bearer secret"} in headers
    assert {_, "multipart/form-data; boundary=" <> _} = List.keyfind(headers, "content-type", 0)

    assert body =~ ~s(name="model")
    assert body =~ "whisper-large-v3-turbo"
    assert body =~ ~s(name="file"; filename="audio.wav")
    assert body =~ "content-type: audio/wav"
    assert body =~ "RIFF"
    assert body =~ ~s(name="response_format")
    assert body =~ "json"
  end

  test "the transcript is parsed out of the response (PROV-8)" do
    plug = plug(200, ~s({"text": "a spoken sentence"}))

    assert Groq.transcribe(TestAudio.tone(50), settings(plug)) == {:ok, "a spoken sentence"}
  end

  test "a missing key fails the stage with a message naming it, not a raise (PROV-7)" do
    assert {:error, message} =
             STT.open(Groq, self(), make_ref(),
               url: @url,
               model: "whisper-large-v3-turbo",
               api_key: nil
             )

    assert message =~ ":stt"
    assert message =~ "no key"
  end

  # PROV-17: what a switch asks before it points a call here — whether the stage
  # could transcribe now. A key is the whole question, and no request is made to
  # ask it.
  test "a provider whose key is there says it could transcribe now (PROV-17)" do
    assert Groq.available(settings(nil)) == :ok
  end

  test "a provider with no key says why it could not transcribe now (PROV-17)" do
    assert {:error, message} =
             Groq.available(url: @url, model: "whisper-large-v3-turbo", api_key: nil)

    assert message =~ ":stt"
    assert message =~ "no key"
  end

  test "a provider that cannot say is one taken as able (PROV-17)" do
    assert STT.available(VoiceAssistant.FakeSTT, []) == :ok
  end

  test "an HTTP error is an error, not a transcript (PROV-9)" do
    plug = plug(500, ~s({"error": "boom"}))

    assert Groq.transcribe(TestAudio.tone(50), settings(plug)) == {:error, {:status, 500}}
  end

  test "a payload that is not a transcript is an error (PROV-9)" do
    plug = plug(200, Jason.encode!(%{"words" => []}))

    assert Groq.transcribe(TestAudio.tone(50), settings(plug)) ==
             {:error, {:unexpected, %{"words" => []}}}
  end

  test "a body that is not JSON at all is an error and never a crash (PROV-9)" do
    plug = plug(200, "not json at all")

    assert {:error, _} = Groq.transcribe(TestAudio.tone(50), settings(plug))
  end

  defp settings(plug) do
    [url: @url, api_key: "secret", model: "whisper-large-v3-turbo", plug: plug]
  end

  # The plug the request runs through: it hands the test what the provider
  # built, and answers with what the test asked for. It runs in the request's
  # own process, so the test's pid is captured here and not read as `self()`.
  defp plug(status, body) do
    test = self()

    fn conn ->
      {:ok, request_body, conn} = Plug.Conn.read_body(conn)
      send(test, {:request, conn.req_headers, request_body})

      conn
      |> Plug.Conn.put_resp_content_type("application/json")
      |> Plug.Conn.send_resp(status, body)
    end
  end
end
