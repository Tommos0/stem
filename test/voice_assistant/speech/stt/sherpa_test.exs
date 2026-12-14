defmodule VoiceAssistant.Speech.STT.SherpaTest do
  # The local speech service's recognition against an in-process `Plug`
  # (SHERPA-14, PROV-8, HARNESS-6): the request the provider builds and the
  # transcript it reads out of the answer, with no service installed, no key and
  # no network.
  use ExUnit.Case, async: true

  alias VoiceAssistant.Speech.STT
  alias VoiceAssistant.Speech.STT.Sherpa
  alias VoiceAssistant.TestAudio

  @url "http://127.0.0.1:5001"
  @model "sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8"

  # SHERPA-6, SHERPA-7, SHERPA-8: the audio goes as the buffer the transport
  # delivers — PCM16 16 kHz mono, unwrapped — with the configured model as a
  # parameter of the endpoint, and no key on the request.
  test "the request posts the audio with the model and no key (SHERPA-6, SHERPA-8)" do
    pcm = TestAudio.tone(50)
    plug = plug(200, ~s({"text": "hallo daar"}))

    assert Sherpa.transcribe(pcm, settings(plug)) == {:ok, "hallo daar"}

    assert_receive {:request, method, path, query, headers, body}
    assert method == "POST"
    assert path == "/asr"
    assert query =~ "model=sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8"
    assert body == pcm
    assert {"content-type", "application/octet-stream"} in headers
    refute List.keyfind(headers, "authorization", 0)
  end

  # SHERPA-7: the model and the two settings that pace a hypothesis are the
  # stage's own configuration, and the pacing ones reach the stage.
  test "the pacing settings reach the stage (SHERPA-7)" do
    plug = plug(200, ~s({"text": "hallo daar"}))

    assert {:ok, stream} =
             STT.open(Sherpa, self(), make_ref(),
               url: @url,
               model: "sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8",
               partial_interval_ms: 300,
               min_audio_ms: 100,
               plug: plug
             )

    STT.push(stream, TestAudio.tone(400))
    STT.close(stream)

    assert_receive {tag, {:final, "hallo daar"}}, 1_000
    assert is_reference(tag)

    assert_receive {:request, "POST", "/asr", query, _headers, _body}, 1_000
    assert query =~ "model=sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8"
  end

  # SHERPA-17: a hypothesis is marked as one on the wire and a final is not, and
  # the empty transcript the service answers a dropped hypothesis with becomes no
  # hypothesis at all.
  test "a hypothesis is marked as one and a final is not (SHERPA-17)" do
    test = self()

    plug = fn conn ->
      {:ok, _body, conn} = Plug.Conn.read_body(conn)
      partial? = String.contains?(conn.query_string, "partial=1")
      send(test, {:asked, conn.query_string, partial?})

      answer = if partial?, do: ~s({"text": ""}), else: ~s({"text": "hallo daar"})

      conn
      |> Plug.Conn.put_resp_content_type("application/json")
      |> Plug.Conn.send_resp(200, answer)
    end

    tag = make_ref()

    assert {:ok, stream} =
             STT.open(Sherpa, self(), tag,
               url: @url,
               model: "sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8",
               partial_interval_ms: 50,
               min_audio_ms: 20,
               plug: plug
             )

    STT.push(stream, TestAudio.tone(100))

    assert_receive {:asked, query, true}, 1_000
    assert query =~ "partial=1"

    STT.close(stream)

    assert_receive {^tag, {:final, "hallo daar"}}, 1_000

    # The hypothesis above carried the mark; the final carries none.
    asked = asked()
    assert Enum.any?(asked, fn {query, partial?} -> not partial? and not (query =~ "partial") end)

    # A hypothesis dropped by the service is answered with an empty transcript,
    # and an empty transcript is no hypothesis (SHERPA-17).
    refute_received {^tag, {:partial, _}}
  end

  # SHERPA-13, PROV-9: every way the service can go wrong is an error and never
  # a raise.
  test "an HTTP error is an error, not a transcript (SHERPA-13)" do
    plug = plug(500, ~s({"error": "no model"}))

    assert Sherpa.transcribe(TestAudio.tone(50), settings(plug)) == {:error, {:status, 500}}
  end

  test "a payload that is not a transcript is an error (SHERPA-13)" do
    plug = plug(200, ~s({"scores": [0.1]}))

    assert Sherpa.transcribe(TestAudio.tone(50), settings(plug)) ==
             {:error, {:unexpected, %{"scores" => [0.1]}}}
  end

  test "a body that is not JSON at all is an error and never a crash (SHERPA-13)" do
    plug = plug(200, "not json at all")

    assert {:error, _} = Sherpa.transcribe(TestAudio.tone(50), settings(plug))
  end

  # SHERPA-8, PROV-13: nothing here reads a key, so a stage opens without one.
  test "a stage opens with no key at all (SHERPA-8)" do
    plug = plug(200, ~s({"text": "hallo daar"}))

    assert {:ok, stream} = STT.open(Sherpa, self(), make_ref(), settings(plug))
    STT.stop(stream)
  end

  defp asked(acc \\ []) do
    receive do
      {:asked, query, partial?} -> asked([{query, partial?} | acc])
    after
      100 -> Enum.reverse(acc)
    end
  end

  # PROV-17: what a switch asks before it points a call here — whether the service
  # this stage would post to has the model, asked of its `info` and nothing else
  # (SHERPA-2).
  test "a service that has the model says the stage could transcribe now (PROV-17)" do
    plug = plug(200, Jason.encode!(%{"asr" => %{"models" => [@model]}}))

    assert Sherpa.available(settings(plug)) == :ok

    assert_receive {:request, "GET", "/info", "", _headers, ""}
  end

  test "a service without the model says which ones it has (PROV-17)" do
    plug = plug(200, Jason.encode!(%{"asr" => %{"models" => ["another-model"]}}))

    assert {:error, message} = Sherpa.available(settings(plug))
    assert message =~ "has no recogniser"
    assert message =~ @model
    assert message =~ "another-model"
  end

  test "a service that does not answer is not reachable, and says where (PROV-17)" do
    plug = plug(503, ~s({"error": "loading"}))

    assert {:error, message} = Sherpa.available(settings(plug))
    assert message =~ "cannot reach the local speech service"
    assert message =~ @url
    assert message =~ "503"
  end

  test "an answer that is not the service's info is a reason too (PROV-17)" do
    plug = plug(200, "not json at all")

    assert {:error, message} = Sherpa.available(settings(plug))
    assert message =~ "cannot reach the local speech service"
  end

  defp settings(plug) do
    [url: @url, model: "sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8", plug: plug]
  end

  defp plug(status, body) do
    test = self()

    fn conn ->
      {:ok, request_body, conn} = Plug.Conn.read_body(conn)

      send(
        test,
        {:request, conn.method, conn.request_path, conn.query_string, conn.req_headers,
         request_body}
      )

      conn
      |> Plug.Conn.put_resp_content_type("application/json")
      |> Plug.Conn.send_resp(status, body)
    end
  end
end
