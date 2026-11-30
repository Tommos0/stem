defmodule VoiceAssistant.Speech.TTS.SherpaTest do
  # The local speech service's synthesis against an in-process `Plug` (SHERPA-14,
  # PROV-8, HARNESS-6): the request the provider builds and the audio it hands
  # the stage out of the answer, with no service installed, no key and no
  # network.
  use ExUnit.Case, async: true

  alias VoiceAssistant.Audio
  alias VoiceAssistant.Speech.TTS
  alias VoiceAssistant.Speech.TTS.Sherpa

  @url "http://127.0.0.1:5001"

  # SHERPA-3, SHERPA-8: one clause is one POST of that clause to `tts`, and
  # there is no key on it to authorise with.
  test "the request carries the clause as JSON and no key (SHERPA-3, SHERPA-8)" do
    plug = plug(200, "application/octet-stream", wav(tone(50, 22_050, 1_000), 22_050))

    assert {{:ok, :spoken}, {pcm, _parts}} = synth("a clause of the reply", settings(plug))

    # 50 ms of 22.05 kHz audio is 50 ms at the transport's rate, to the sample the
    # filter's edge falls on.
    assert_in_delta byte_size(pcm), Audio.frame_bytes(16_000, 50), 8

    assert_receive {:request, method, path, headers, body}
    assert method == "POST"
    assert path == "/tts"
    refute List.keyfind(headers, "authorization", 0)
    assert Jason.decode!(body) == %{"text" => "a clause of the reply"}
  end

  # SHERPA-4: the voice, its speed and its speaker are sent when they are
  # configured, and nothing is sent for one that is not — the service speaks in
  # its own voice.
  test "a configured voice and its settings are sent (SHERPA-4)" do
    plug = plug(200, "application/octet-stream", wav(tone(50, 22_050, 1_000), 22_050))
    settings = settings(plug, voice: "nl_NL-alex-medium", speed: 1.2, speaker: 3)

    assert {{:ok, :spoken}, _spoken} = synth("een clausule", settings)

    assert_receive {:request, _method, _path, _headers, body}

    assert Jason.decode!(body) == %{
             "text" => "een clausule",
             "voice" => "nl_NL-alex-medium",
             "speed" => 1.2,
             "speaker" => 3
           }
  end

  # SHERPA-4, SHERPA-15, LAB-7: a voice chosen on a lab page arrives as that
  # page's model — for a piper voice the voice *is* the model directory — and a
  # voice configured for the stage arrives as `:voice`, which is the one to send
  # when both are set.
  test "the model a page picked is the voice the service is asked for (SHERPA-4, SHERPA-15)" do
    plug = plug(200, "application/octet-stream", wav(tone(50, 22_050, 1_000), 22_050))

    assert {{:ok, :spoken}, _spoken} =
             synth("a clause", settings(plug, model: "nl_NL-alex-medium"))

    assert_receive {:request, _method, _path, _headers, body}
    assert Jason.decode!(body)["voice"] == "nl_NL-alex-medium"

    assert {{:ok, :spoken}, _spoken} =
             synth(
               "a clause",
               settings(plug, model: "nl_NL-alex-medium", voice: "en_US-lessac-medium")
             )

    assert_receive {:request, _method, _path, _headers, body}
    assert Jason.decode!(body)["voice"] == "en_US-lessac-medium"
  end

  # SHERPA-3, XPORT-3: the rate is the answer's own — the piper voice's 22.05 kHz
  # — and what the stage is handed is at the transport's 16 kHz.
  test "the audio is resampled from the rate the answer's own header names (SHERPA-3)" do
    clip = tone(1_000, 22_050, 1_000)
    plug = plug(200, "application/octet-stream", wav(clip, 22_050))

    assert {{:ok, :spoken}, {pcm, _parts}} = synth("a clause", settings(plug))

    assert byte_size(pcm) == 32_000
    assert_in_delta Audio.rms(pcm), Audio.rms(clip), 0.03
    assert_in_delta crossings(pcm), 2_000, 4
  end

  # SHERPA-13, PROV-9: every way the service can go wrong is an error and never a
  # raise, and an answer with no audio in it is not a clause that was spoken.
  test "a clause that cannot be spoken is an error, not a raise (SHERPA-13)" do
    assert {{:error, {:status, 500}}, _spoken} =
             synth("a clause", settings(plug(500, "application/json", ~s({"error":"nope"}))))

    # An answer that is not a WAV at all. There is no rate to take its bytes as
    # audio at, so it is the malformed answer it is.
    assert {{:error, {:wav, :not_riff}}, _spoken} =
             synth("a clause", settings(plug(200, "application/octet-stream", "nope")))

    assert {{:error, {:wav, :no_audio}}, _spoken} =
             synth("a clause", settings(plug(200, "application/octet-stream", wav(<<>>, 22_050))))
  end

  # SHERPA-3, PROV-1, PROV-2: a stage is opened for a reply, speaks the clauses
  # it is given in the order they were given, and ends when the reply is closed.
  test "a stage is opened, speaks its clauses and closes (SHERPA-3)" do
    tag = make_ref()

    assert {:ok, stream} = TTS.open(Sherpa, self(), tag, settings(service()))
    ref = Process.monitor(stream)

    TTS.say(stream, "a clause of the reply")
    TTS.close(stream)

    assert_receive {^tag, {:spoken, "a clause of the reply"}}, 1_000
    assert_receive {:DOWN, ^ref, :process, ^stream, :normal}, 1_000
  end

  # SHERPA-5, PROV-7: opening a stage asks the service who it is, and a service
  # that is not there is a stage that says so — naming itself and the address —
  # rather than a reply that fails clause by clause.
  test "opening asks the service who it is (SHERPA-5)" do
    assert {:ok, stream} = TTS.open(Sherpa, self(), make_ref(), settings(service()))
    assert_receive {:request, "GET", "/info", _headers, _body}, 500
    TTS.stop(stream)
  end

  test "a service that does not answer is a stage that says so (SHERPA-5)" do
    assert {:error, message} =
             TTS.open(Sherpa, self(), make_ref(), settings(plug(503, "text/plain", "")))

    assert message =~ ":tts"
    assert message =~ @url
  end

  ## the service

  defp settings(plug, extra \\ []) do
    [url: @url, chunk_ms: 20, timeout_ms: 2_000, plug: plug] ++ extra
  end

  # What the provider handed the stage's sink, and what it answered: the audio
  # joined, and the stretches it was handed in (PROV-12).
  defp synth(text, settings) do
    sink = fn pcm -> send(self(), {:handed_over, pcm}) end
    {Sherpa.synthesize(text, settings, sink), handed_over()}
  end

  defp handed_over(parts \\ []) do
    receive do
      {:handed_over, pcm} -> handed_over([pcm | parts])
    after
      0 ->
        parts = Enum.reverse(parts)
        {IO.iodata_to_binary(parts), parts}
    end
  end

  defp plug(status, content_type, body) do
    test = self()

    fn conn ->
      {:ok, request_body, conn} = Plug.Conn.read_body(conn)
      send(test, {:request, conn.method, conn.request_path, conn.req_headers, request_body})

      conn
      |> Plug.Conn.put_resp_content_type(content_type)
      |> Plug.Conn.send_resp(status, body)
    end
  end

  # The service as it answers: `GET /info` with what it has loaded and
  # `POST /tts` with a clause's audio (`specs/sherpa.md`, SHERPA-2).
  defp service(pcm \\ tone(50, 22_050, 1_000)) do
    test = self()
    audio = wav(pcm, 22_050)

    fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test, {:request, conn.method, conn.request_path, conn.req_headers, body})

      case conn.request_path do
        "/info" ->
          conn
          |> Plug.Conn.put_resp_content_type("application/json")
          |> Plug.Conn.send_resp(
            200,
            ~s({"service":"sherpa-onnx","tts":{"voices":["nl_NL-alex-medium"]}})
          )

        "/tts" ->
          conn
          |> Plug.Conn.put_resp_content_type("application/octet-stream")
          |> Plug.Conn.send_resp(200, audio)
      end
    end
  end

  # What the service writes: 16-bit mono PCM in a WAV whose RIFF and `data`
  # lengths are the ones it wrote, at the voice's own rate.
  defp wav(pcm, rate) do
    <<"RIFF", 36 + byte_size(pcm)::little-32, "WAVE", "fmt ", 16::little-32, 1::little-16,
      1::little-16, rate::little-32, rate * 2::little-32, 2::little-16, 16::little-16, "data",
      byte_size(pcm)::little-32>> <> pcm
  end

  defp tone(ms, rate, freq) do
    count = div(rate * ms, 1000)

    for n <- 0..(count - 1), into: <<>> do
      <<round(9_000 * :math.sin(2 * :math.pi() * freq * n / rate))::signed-little-16>>
    end
  end

  defp crossings(pcm) do
    pcm
    |> then(fn pcm -> for <<sample::signed-little-16 <- pcm>>, do: sample end)
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.count(fn [a, b] -> a < 0 != b < 0 end)
  end
end
