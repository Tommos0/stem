defmodule VoiceAssistant.RecordingTest do
  # Not async: the one test that turns recording off (REC-14) turns it off for
  # the whole application, as configuration is application-wide.
  use ExUnit.Case, async: false

  alias VoiceAssistant.{Recording, Session}

  # A record of a call of the test's own, under a session of its own (REC-2).
  defp start(opts \\ []) do
    session = Session.begin()

    opts =
      Keyword.merge(
        [
          session: session,
          call: "call-1",
          started_at: -1,
          sample_rate: 16_000,
          stages: [
            stt: [provider: :groq, model: "whisper-large-v3"],
            tts: [provider: :groq, model: "playai-tts", voice: "alloy"]
          ]
        ],
        opts
      )

    {:ok, rec} = Recording.start(self(), opts)
    {session, rec}
  end

  defp file(session, call, name) do
    Path.join(Recording.dir(session, call), name)
  end

  defp lines(session, call \\ "call-1") do
    file(session, call, "events.ndjson")
    |> File.read!()
    |> String.split("\n", trim: true)
    |> Enum.map(&Jason.decode!/1)
  end

  # REC-2: a call's record is a directory of its own under its session's, named
  # by the call's id.
  test "a record is a directory under its session's, named by the call (REC-2)" do
    {session, rec} = start()

    assert Recording.dir(session, "call-1") ==
             Path.join([Session.dir(session), "calls", "call-1"])

    assert File.dir?(Recording.dir(session, "call-1"))
    assert Recording.close(rec) == :ok
  end

  # REC-2: a call id names a directory and reaches here from a page, so one that
  # is not a name is encoded rather than joined into a path.
  test "a call id that is not a name cannot reach outside the record (REC-2)" do
    {session, rec} = start(call: "../../etc/passwd")

    dir = Recording.dir(session, "../../etc/passwd")

    assert dir |> Path.expand() |> String.starts_with?(Session.dir(session))
    refute dir =~ ".."
    assert File.dir?(dir)

    assert Recording.close(rec) == :ok
  end

  # REC-3: the first line of a record names the call, its session, when it
  # began, and the stages it runs with the provider, model and voice of each.
  test "the first line names the call, its session and its stages (REC-3)" do
    {session, rec} = start()

    assert [%{"kind" => "record", "call" => "call-1", "session" => ^session} = first | _] =
             lines(session)

    assert first["started_at"] == -1
    assert first["sample_rate"] == 16_000

    assert first["stages"] == %{
             "stt" => %{"provider" => "groq", "model" => "whisper-large-v3"},
             "tts" => %{"provider" => "groq", "model" => "playai-tts", "voice" => "alloy"}
           }

    assert Recording.close(rec) == :ok
  end

  # REC-4, REC-5: every frame the call is given and produces is written in the
  # order it went, as the raw PCM it was.
  test "the audio is written frame by frame, in order (REC-4, REC-5)" do
    {session, rec} = start()

    for frame <- [<<1, 2, 3, 4>>, <<5, 6>>, <<7, 8, 9>>], do: Recording.audio(rec, :in, frame)
    for frame <- [<<10, 11>>, <<12, 13, 14, 15>>], do: Recording.audio(rec, :out, frame)
    Recording.close(rec)

    assert File.read!(file(session, "call-1", "input.pcm")) == <<1, 2, 3, 4, 5, 6, 7, 8, 9>>
    assert File.read!(file(session, "call-1", "output.pcm")) == <<10, 11, 12, 13, 14, 15>>
  end

  # REC-6: every event is one line, with the wall-clock time it happened, the
  # time since the call started, its source, its kind, its text and its figures.
  test "an event is one line with its times, source, kind, text and figures (REC-6)" do
    {session, rec} = start()

    Recording.event(rec, %{
      ms: 1234,
      source: "stt",
      kind: "final",
      text: ~s(final "hello"),
      figures: %{characters: 5, model: "whisper-large-v3"}
    })

    Recording.close(rec)

    assert [_first, line] = lines(session)
    assert line["call"] == "call-1"
    assert line["session"] == session
    assert line["ms"] == 1234
    assert line["source"] == "stt"
    assert line["kind"] == "final"
    assert line["text"] == ~s(final "hello")
    assert line["figures"] == %{"characters" => 5, "model" => "whisper-large-v3"}
    assert {:ok, _at, _offset} = DateTime.from_iso8601(line["at"])
  end

  # REC-7: an event about audio says where in the stored audio it is.
  test "an event about audio carries the range it is about (REC-7)" do
    {session, rec} = start()

    Recording.event(rec, %{
      ms: 10,
      source: "stt",
      kind: "stt",
      text: "final request",
      figures: %{},
      audio: %{input: %{from: 640, to: 12_800}}
    })

    Recording.close(rec)

    assert [_first, line] = lines(session)
    assert line["audio"] == %{"input" => %{"from" => 640, "to" => 12_800}}
  end

  # REC-6: a figure the record cannot encode as it stands is written as the text
  # it inspects to, so a line is kept rather than lost (REC-13).
  test "a figure that cannot be encoded is written as text (REC-6)" do
    {session, rec} = start()

    Recording.event(rec, %{
      ms: 1,
      source: "call",
      kind: "error",
      text: "boom",
      figures: %{pid: self()}
    })

    Recording.close(rec)

    assert [_first, line] = lines(session)
    assert line["figures"]["pid"] =~ "#PID"
  end

  # REC-12: nothing of the call waits on the record. A frame and an event are
  # handed over — a cast, which returns whether or not the record has run it —
  # rather than asked of it, so a record stopped where it stands does not hold
  # the call's audio path up.
  test "a frame is handed to the record and not waited on (REC-12)" do
    {session, rec} = start()

    :sys.suspend(rec)
    assert Recording.audio(rec, :in, <<1, 2>>) == :ok
    assert Recording.event(rec, %{ms: 1, source: "call", kind: "state", text: "listening"}) == :ok
    :sys.resume(rec)

    assert Recording.close(rec) == :ok
    assert File.read!(file(session, "call-1", "input.pcm")) == <<1, 2>>
    assert length(lines(session)) == 2
  end

  # REC-13: a record is written as the call happens and never rewritten; the
  # lines and the audio a call wrote are on disk when it ends.
  test "what a call wrote is on disk, and the record is shut (REC-13)" do
    {session, rec} = start()

    Recording.audio(rec, :in, <<1, 2>>)
    Recording.event(rec, %{ms: 1, source: "call", kind: "state", text: "listening"})
    assert Recording.close(rec) == :ok

    assert File.read!(file(session, "call-1", "input.pcm")) == <<1, 2>>
    assert length(lines(session)) == 2

    # Closing it twice, and handing it a frame after it is closed, is nothing
    # rather than an error: a call's last events race its own end.
    assert Recording.close(rec) == :ok
    Recording.audio(rec, :in, <<3>>)
    assert File.read!(file(session, "call-1", "input.pcm")) == <<1, 2>>
  end

  # REC-12, REC-13: the record follows the call rather than the call following
  # the record — a call that dies takes its record with it, and the record is
  # not what keeps the call alive.
  test "a call that dies closes its record (REC-12, REC-13)" do
    session = Session.begin()
    call = spawn(fn -> Process.sleep(:infinity) end)

    {:ok, rec} =
      Recording.start(call, session: session, call: "call-9", sample_rate: 16_000, stages: [])

    Recording.event(rec, %{ms: 1, source: "call", kind: "state", text: "listening"})
    ref = Process.monitor(rec)
    Process.exit(call, :kill)

    assert_receive {:DOWN, ^ref, :process, ^rec, :normal}, 1_000
    assert length(lines(session, "call-9")) == 2
  end

  # REC-14: recording is configuration, and a call whose recording is off writes
  # no record.
  test "a call whose recording is off writes no record (REC-14)" do
    previous = Application.get_env(:voice_assistant, :recording)
    Application.put_env(:voice_assistant, :recording, false)
    session = Session.begin()

    try do
      assert Recording.start(self(), session: session, call: "call-1", stages: []) ==
               {:error, :off}

      refute File.dir?(Recording.dir(session, "call-1"))
    after
      Application.put_env(:voice_assistant, :recording, previous)
    end
  end
end
