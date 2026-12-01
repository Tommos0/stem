defmodule VoiceAssistant.VAD.SileroTest do
  # The model-based detector against an in-process `Plug` (SHERPA-14, HARNESS-6):
  # the windows it asks about, the verdict it delivers on the frame that
  # completed them, the session it holds a call's state in, and what it does when
  # the service does not answer. Nothing installed, no key and no network.
  use ExUnit.Case, async: true

  alias VoiceAssistant.VAD
  alias VoiceAssistant.VAD.Energy
  alias VoiceAssistant.VAD.Silero

  @url "http://127.0.0.1:5001"

  # A frame of the transport's own audio: 16 kHz mono PCM16 (XPORT-3).
  @frame_bytes 640
  @window_bytes 1024

  # SHERPA-12: a frame is not a window. What has not filled one is carried, and a
  # window's verdict is delivered on the push of the frame that completed it.
  test "a window is asked about when the frame completes it (SHERPA-12)" do
    plug = plug(fn _ -> 0.9 end)
    detector = detector(plug)

    {detector, event} = VAD.push(detector, frame())
    assert event == :none
    refute_receive {:request, _, _}, 20

    {detector, event} = VAD.push(detector, frame())
    assert event == :none

    # Two frames carry 1280 bytes: one window of 1024, and 256 bytes carried.
    assert_receive {:request, "POST", %{session: session, bytes: @window_bytes}}, 500
    assert is_binary(session) and session != ""

    # 256 bytes were carried out of the first window. The next frame leaves 896,
    # which is not a window, so nothing is asked about yet.
    {detector, :none} = VAD.push(detector, frame())
    refute_receive {:request, _, _}, 20

    # And the frame after that completes the second window.
    {detector, :none} = VAD.push(detector, frame())
    assert_receive {:request, "POST", %{bytes: @window_bytes}}, 500

    {_detector, :none} = VAD.push(detector, frame())
    assert_receive {:request, "POST", %{bytes: @window_bytes}}, 500
  end

  # SHERPA-9, SHERPA-10: onset and end follow the score with the same
  # confirmation and silence windows the level-based detector applies (TURN-3,
  # TURN-10, TURN-11) — four windows of 32 ms confirm 120 ms of speech, and 25
  # windows of silence make 800 ms of it.
  test "onset and end follow the score (SHERPA-9, SHERPA-10)" do
    # The service speaks for the first four windows it is asked about and is
    # silent after that, so one detector sees an onset and then an end.
    plug = plug(fn count -> if count <= 4, do: 0.9, else: 0.0 end)
    detector = detector(plug)

    {detector, :none} = push_windows(detector, 3)
    assert VAD.speaking?(detector) == false

    {detector, event} = push_windows(detector, 1)
    assert event == :speech_start
    assert VAD.speaking?(detector)
    # TURN-11, SHERPA-9: what confirmed the onset is the utterance's own speech.
    assert VAD.spoken_ms(detector) == 128
    # SHERPA-10: the level kept is the model's score, and the hold's threshold is
    # this detector's own rather than the energy detector's.
    assert VAD.level(detector) == 0.9
    assert VAD.end_threshold(detector) == 0.35

    {detector, :none} = push_windows(detector, 24)
    assert VAD.speaking?(detector)

    {detector, event} = push_windows(detector, 1)
    assert event == :speech_end
    refute VAD.speaking?(detector)
  end

  # SHERPA-9: a score under the end threshold but above silence holds the
  # utterance open, and does not count as speech.
  test "a score between the thresholds holds the utterance open (SHERPA-9)" do
    plug = plug(fn count -> if count <= 4, do: 0.9, else: 0.1 end)
    {detector, :speech_start} = push_windows(detector(plug), 4)

    {detector, event} = push_windows(detector, 1)

    assert event == :none
    assert VAD.speaking?(detector)

    # What was already confirmed as speech stays confirmed, and the quiet window
    # is not added to it (TURN-11): the hold waits for the silence window to run
    # out rather than shortening the utterance.
    assert VAD.spoken_ms(detector) == 128
    assert VAD.level(detector) == 0.1
  end

  # SHERPA-11: a detector holds its model state under a session of its own, and
  # closing it tells the service to drop that state.
  test "the session is dropped when the detector closes (SHERPA-11)" do
    plug = plug(fn _ -> 0.0 end)
    detector = detector(plug)

    {_detector, _event} = push_windows(detector, 2)
    assert_receive {:request, "POST", %{session: session}}, 500
    assert session == session_of(detector)

    assert VAD.close(detector) == :ok
    assert_receive {:request, "DELETE", %{session: ^session}}, 500
  end

  # SHERPA-13, PROV-9: a service that does not answer is an error naming the
  # stage — and it says so once rather than once a frame.
  test "a service that does not answer is an error naming the stage (SHERPA-13)" do
    plug = plug(500, ~s({"error": "no model"}))
    detector = detector(plug)

    {detector, {:error, message}} = push_windows(detector, 1)
    assert message =~ "local speech service"
    assert message =~ @url
    assert message =~ "500"

    # The audio it could not score is no speech, and a detector that is down does
    # not say so again on every frame (TURN-9, SHERPA-13).
    {detector, event} = push_windows(detector, 1)
    assert event == :none
    assert VAD.level(detector) == 0.0
  end

  # TURN-13: the detector a call runs is configuration. SHERPA-16: the service's
  # model-based one is what a call runs when none is named.
  test "the configured detector is the one a call runs (TURN-13, SHERPA-16)" do
    plug = plug(fn _ -> 0.9 end)
    detector = VAD.new(provider: Silero, url: @url, plug: plug)

    assert %VAD{provider: Silero} = detector
    assert {detector, :none} = push_windows(detector, 3)
    assert {_detector, :speech_start} = push_windows(detector, 1)

    # SHERPA-16: naming no provider is the service's detector, and opening one
    # asks the service nothing — only a push does.
    assert %VAD{provider: Silero} = VAD.new()
    assert %VAD{provider: Silero} = VAD.new(sample_rate: 16_000)
    assert %VAD{provider: Energy} = VAD.new(provider: Energy)
  end

  ## the service

  defp detector(plug, extra \\ []) do
    VAD.new([provider: Silero, url: @url, plug: plug, timeout_ms: 500] ++ extra)
  end

  # Windows are pushed as the frames that complete them, and what happened is the
  # last verdict of the run.
  defp push_windows(detector, count) do
    Enum.reduce(1..count, {detector, :none}, fn _, {detector, _last} ->
      {detector, event} = VAD.push(detector, window())
      {detector, event}
    end)
  end

  defp frame, do: :binary.copy(<<1::16>>, div(@frame_bytes, 2))
  defp window, do: :binary.copy(<<1::16>>, div(@window_bytes, 2))

  defp session_of(%VAD{detector: %Silero{session: session}}), do: session

  # What the service answers: a score for the windows it was given, or a status
  # of its own when the test asks for one. It runs in the request's own process,
  # so the test's pid is captured here.
  defp plug(score) when is_function(score) do
    test = self()
    counter = :counters.new(1, [])

    fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)

      send(
        test,
        {:request, conn.method,
         %{
           session: conn.query_params["session"],
           bytes: byte_size(body)
         }}
      )

      :counters.add(counter, 1, 1)
      count = div(byte_size(body), @window_bytes)
      scores = for _ <- 1..count//1, do: score.(:counters.get(counter, 1))

      conn
      |> Plug.Conn.put_resp_content_type("application/json")
      |> Plug.Conn.send_resp(200, Jason.encode!(%{"scores" => scores}))
    end
  end

  defp plug(status, body) do
    test = self()

    fn conn ->
      {:ok, request_body, conn} = Plug.Conn.read_body(conn)

      send(
        test,
        {:request, conn.method,
         %{session: conn.query_params["session"], bytes: byte_size(request_body)}}
      )

      conn
      |> Plug.Conn.put_resp_content_type("application/json")
      |> Plug.Conn.send_resp(status, body)
    end
  end
end
