defmodule VoiceAssistant.Speech.TTS.GroqTest do
  # Groq's speech endpoint against an in-process `Plug` (PROV-8, HARNESS-6): the
  # request the provider builds and the audio it hands the stage out of the
  # answer, with no network and no key.
  use ExUnit.Case, async: true

  alias VoiceAssistant.Audio
  alias VoiceAssistant.Speech.TTS
  alias VoiceAssistant.Speech.TTS.Groq

  @url "https://api.groq.com/openai/v1"

  test "the request carries the model, the voice, the clause and the key (PROV-8)" do
    plug = plug(200, "audio/wav", wav(tone(50, 24_000, 1_000), 24_000))

    assert {{:ok, :spoken}, _spoken} = synth("a clause of the reply", settings(plug))

    assert_receive {:request, method, path, headers, body}
    assert method == "POST"
    assert path == "/openai/v1/audio/speech"
    assert {"authorization", "Bearer secret"} in headers
    assert {_, "application/json" <> _} = List.keyfind(headers, "content-type", 0)

    assert %{
             "model" => "canopylabs/orpheus-v1-english",
             "voice" => "autumn",
             "input" => "a clause of the reply",
             "response_format" => "wav"
           } = Jason.decode!(body)
  end

  test "the audio is parsed out of the WAV answer at the transport's rate (PROV-5, PROV-8)" do
    # What Groq actually answers: 24 kHz, a RIFF and a data length of
    # 0xFFFFFFFF — its encoder streams and does not know them — and a LIST chunk
    # between `fmt ` and `data`.
    clip = tone(1_000, 24_000, 1_000)
    plug = plug(200, "audio/wav", wav(clip, 24_000))

    assert {{:ok, :spoken}, {pcm, _parts}} = synth("a clause", settings(plug))

    # One second in is one second out, at the transport's 16 kHz (XPORT-3) and
    # not at the vendor's 24 kHz, and the tone is where it was.
    assert byte_size(pcm) == 32_000
    assert_in_delta Audio.rms(pcm), Audio.rms(clip), 0.03
    assert_in_delta crossings(pcm), 2_000, 4
  end

  test "a chunked answer is handed over as it is read, and comes to the same bytes (PROV-12)" do
    # The vendor writes its answer as it goes, cut in the middle of its own
    # header and in the middle of its audio. `Req.Plug` hands those pieces to the
    # reader one at a time — though only once the plug has returned — so what
    # this shows is that each piece is parsed as it comes: the audio in more than
    # one stretch, and the same bytes as that same answer read at once.
    clip = tone(1_000, 24_000, 1_000)
    body = wav(clip, 24_000)
    {at, 4} = :binary.match(body, "data")
    middle = at + 8 + div(byte_size(clip), 2)
    <<first::binary-size(20), second::binary-size(middle - 20), third::binary>> = body

    plug = chunked_plug(200, "audio/wav", [first, second, third])
    assert {{:ok, :spoken}, {chunked, parts}} = synth("a clause", settings(plug))
    assert length(parts) > 1

    assert {{:ok, :spoken}, {whole, _parts}} =
             synth("a clause", settings(plug(200, "audio/wav", body)))

    assert chunked == whole
  end

  test "a WAV that declares its own chunk lengths is the same audio (PROV-5, PROV-9)" do
    # Not every encoder streams: one that writes its answer at the end knows the
    # length of its RIFF and of its `data` chunk, and a `data` chunk that declares
    # one is still the audio. Read as a chunk to step over rather than as the
    # audio, a whole clause comes back as an answer with nothing in it.
    clip = tone(1_000, 24_000, 1_000)
    body = wav(clip, 24_000, lengths: :real)

    assert {{:ok, :spoken}, {pcm, _parts}} =
             synth("a clause", settings(plug(200, "audio/wav", body)))

    assert byte_size(pcm) == 32_000
    assert_in_delta Audio.rms(pcm), Audio.rms(clip), 0.03
    assert_in_delta crossings(pcm), 2_000, 4
  end

  test "the rate comes from the answer's own header, not from a number assumed here (PROV-5)" do
    # A second of 48 kHz audio: taken as 24 kHz it would come back as two
    # seconds of it.
    plug = plug(200, "audio/wav", wav(tone(1_000, 48_000, 1_000), 48_000))

    assert {{:ok, :spoken}, {pcm, _parts}} = synth("a clause", settings(plug))
    assert byte_size(pcm) == 32_000
  end

  test "an answer that is not a WAV is taken as raw PCM (PROV-5)" do
    # No RIFF magic: the bytes are the vendor's own, at the vendor's own rate.
    plug = plug(200, "audio/wav", tone(1_000, 24_000, 1_000))

    assert {{:ok, :spoken}, {pcm, _parts}} = synth("a clause", settings(plug))
    assert byte_size(pcm) == 32_000
  end

  test "a missing key fails the stage with a message naming it, not a raise (PROV-7)" do
    assert {:error, message} =
             TTS.open(Groq, self(), make_ref(),
               url: @url,
               model: "canopylabs/orpheus-v1-english",
               voice: "autumn",
               api_key: nil
             )

    assert message =~ ":tts"
    assert message =~ "no key"
  end

  test "an HTTP error is an error, not audio (PROV-9)" do
    plug = plug(429, "application/json", ~s({"error":{"message":"rate limited"}}))

    assert {{:error, {:status, 429}}, _spoken} = synth("a clause", settings(plug))
  end

  test "an answer that is not audio at all is an error (PROV-9)" do
    plug = plug(200, "application/json", ~s({"error":"boom"}))

    assert {{:error, {:content_type, type}}, _spoken} = synth("a clause", settings(plug))
    assert type =~ "application/json"
  end

  test "a WAV that is not PCM16 mono is an error and never a crash (PROV-9)" do
    plug = plug(200, "audio/wav", wav(tone(50, 24_000, 1_000), 24_000, channels: 2))

    assert {{:error, {:wav, :not_pcm16_mono}}, _spoken} = synth("a clause", settings(plug))
  end

  defp settings(plug) do
    [
      url: @url,
      api_key: "secret",
      model: "canopylabs/orpheus-v1-english",
      voice: "autumn",
      plug: plug
    ]
  end

  # What the provider answered, and what it handed the stage's sink: the audio
  # joined, and the stretches it handed it over in (PROV-12). The sink is the
  # test's own process, so what it was handed is read out of its mailbox once
  # the request is over.
  defp synth(text, settings) do
    sink = fn pcm -> send(self(), {:handed_over, pcm}) end
    {Groq.synthesize(text, settings, sink), handed_over()}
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

  # The plug the request runs through: it hands the test what the provider
  # built, and answers with what the test asked for. It runs in the request's
  # own process, so the test's pid is captured here and not read as `self()`.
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

  # And the plug of a vendor that writes its answer as it goes: the body in the
  # pieces it was given, so the reader is handed one at a time.
  defp chunked_plug(status, content_type, pieces) do
    test = self()

    fn conn ->
      {:ok, request_body, conn} = Plug.Conn.read_body(conn)
      send(test, {:request, conn.method, conn.request_path, conn.req_headers, request_body})

      conn = Plug.Conn.put_resp_content_type(conn, content_type)
      conn = Plug.Conn.send_chunked(conn, status)

      Enum.reduce(pieces, conn, fn piece, conn ->
        {:ok, conn} = Plug.Conn.chunk(conn, piece)
        conn
      end)
    end
  end

  # What Groq answers: 16-bit mono PCM in a WAV whose RIFF and data lengths are
  # 0xFFFFFFFF, with a LIST chunk between `fmt ` and `data` — the shape its own
  # encoder writes, measured against the live endpoint. `lengths: :real` is the
  # other shape an encoder writes: the lengths are the answer's own, which is what
  # one that holds the whole answer before it answers knows.
  defp wav(pcm, rate, opts \\ []) do
    channels = Keyword.get(opts, :channels, 1)
    # The encoder's own LIST chunk, padding and all: `ISFT` says what wrote it.
    list = <<"INFOISFT", 13::little-32, "Lavf61.7.100", 0::8, 0::8>>
    lengths = Keyword.get(opts, :lengths, :streaming)

    {riff, data} =
      case lengths do
        :streaming -> {0xFFFFFFFF, 0xFFFFFFFF}
        :real -> {36 + byte_size(list) + byte_size(pcm), byte_size(pcm)}
      end

    <<"RIFF", riff::little-32, "WAVE", "fmt ", 16::little-32, 1::little-16, channels::little-16,
      rate::little-32, rate * 2 * channels::little-32, channels * 2::little-16, 16::little-16,
      "LIST",
      byte_size(list)::little-32>> <>
      list <> <<"data", data::little-32>> <> pcm
  end

  # A tone at a rate that is not the transport's, so a resample is visible.
  defp tone(ms, rate, freq) do
    count = div(rate * ms, 1000)

    for n <- 0..(count - 1), into: <<>> do
      <<round(9_000 * :math.sin(2 * :math.pi() * freq * n / rate))::signed-little-16>>
    end
  end

  # How many times the clip crosses zero: a tone that came back at the frequency
  # it went in at crosses it twice per cycle.
  defp crossings(pcm) do
    pcm
    |> then(fn pcm -> for <<sample::signed-little-16 <- pcm>>, do: sample end)
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.count(fn [a, b] -> a < 0 != b < 0 end)
  end
end
