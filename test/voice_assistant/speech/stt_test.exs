defmodule VoiceAssistant.Speech.STTTest do
  use ExUnit.Case, async: true

  alias VoiceAssistant.FakeSTT
  alias VoiceAssistant.Speech.STT
  alias VoiceAssistant.TestAudio

  setup do
    %{tag: make_ref()}
  end

  test "a stage is opened and sends a hypothesis while the audio is still arriving (PROV-2, PROV-3)",
       %{tag: tag} do
    stream = open(tag, settings())

    STT.push(stream, TestAudio.tone(200))

    assert_receive {^tag, {:partial, text}}, 500

    # PROV-11: what is read out is the part successive hypotheses agree on, so
    # it is a prefix of what the vendor said — without its last word, which may
    # still be growing.
    assert text != ""
    assert String.starts_with?("heard #{byte_size(TestAudio.tone(200))} bytes", text)
  end

  # PROV-3, PROV-11: a transcript is only read out as it grows, so a hypothesis
  # that says what the one before it said is not a second thing to show.
  test "an unchanged hypothesis is not read out again (PROV-3, PROV-11)", %{tag: tag} do
    stream = open(tag, settings(reply: fn _, _ -> {:ok, "same again"} end))

    STT.push(stream, TestAudio.tone(100))

    assert_receive {^tag, {:partial, "same"}}, 500
    refute_receive {^tag, {:partial, _}}, 150
  end

  # PROV-11: a vendor revises what it heard — "Watch your cut." where the words
  # before were "what your country" — and the transcript already read is not
  # taken back. The revision also costs nothing but a pause: once two
  # hypotheses agree again, the transcript goes on growing.
  test "a revised hypothesis does not take back what was already read (PROV-11)", %{tag: tag} do
    counter = :counters.new(1, [])

    heard = [
      "what your country",
      "what your country can",
      "watch your cut",
      "what your country can do",
      "what your country can do for you"
    ]

    reply = fn _, _ ->
      :counters.add(counter, 1, 1)
      {:ok, heard |> Enum.at(:counters.get(counter, 1) - 1) |> Kernel.||(List.last(heard))}
    end

    stream = open(tag, settings(reply: reply, min_audio_ms: 20))
    STT.push(stream, TestAudio.tone(100))

    texts = partials(tag, 500)
    STT.stop(stream)

    # The two the vendor agreed on, and then only more of the same: every
    # transcript is a prefix of the one after it.
    assert Enum.take(texts, 2) == ["what your", "what your country can"], inspect(texts)

    texts
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.each(fn [earlier, later] ->
      assert String.starts_with?(later, earlier),
             "the transcript went back from #{inspect(earlier)} to #{inspect(later)}"
    end)

    assert Enum.all?(texts, &(not String.contains?(String.downcase(&1), "watch"))),
           "the revised words were read out: #{inspect(texts)}"
  end

  test "closing asks for the final hypothesis and stops the stage (PROV-2, PROV-3)", %{tag: tag} do
    stream = open(tag, settings())
    ref = Process.monitor(stream)

    STT.push(stream, TestAudio.tone(100))
    STT.close(stream)

    # PROV-11: the final is the vendor's transcription of the whole utterance,
    # untouched by the agreement the partials were cut to.
    assert_receive {^tag, {:final, text}}, 500
    assert text == "heard #{byte_size(TestAudio.tone(100))} bytes"
    assert_receive {:DOWN, ^ref, :process, ^stream, :normal}, 500
  end

  test "closing a stage that heard nothing asks its provider for nothing (PROV-2)", %{tag: tag} do
    parent = self()

    reply = fn _, _ ->
      send(parent, :asked)
      {:ok, "should not be asked"}
    end

    stream = open(tag, settings(reply: reply))
    STT.close(stream)

    assert_receive {^tag, {:final, ""}}, 500
    refute_receive :asked, 100
  end

  test "a provider that fails is an event, and the stage carries on (PROV-9)", %{tag: tag} do
    # Fails on the first hypothesis, answers on the second: the stage's next
    # tick is the proof that the failure did not end it.
    # 100 ms of audio is 3_200 bytes: the first hypothesis fails, the one after
    # the next push does not.
    reply = fn audio, _ ->
      if byte_size(audio) < 5_000, do: {:error, :boom}, else: {:ok, "later on"}
    end

    stream = open(tag, settings(reply: reply))

    STT.push(stream, TestAudio.tone(100))

    assert_receive {^tag, {:error, {:stt, :boom}}}, 500

    STT.push(stream, TestAudio.tone(200))

    assert_receive {^tag, {:partial, "later"}}, 500
  end

  test "a provider that raises is an event too (PROV-9)", %{tag: tag} do
    reply = fn _, _ -> raise "the provider blew up" end

    stream = open(tag, settings(reply: reply))
    STT.push(stream, TestAudio.tone(100))

    assert_receive {^tag, {:error, {:stt, message}}}, 500
    assert message =~ "the provider blew up"
  end

  test "a provider that never answers times out, and the stage carries on (PROV-9)", %{tag: tag} do
    reply = fn _, _ -> receive do: (:never -> {:ok, "too late"}) end

    stream = open(tag, settings(timeout_ms: 50, reply: reply))
    STT.push(stream, TestAudio.tone(100))

    assert_receive {^tag, {:error, {:stt, :timeout}}}, 500
  end

  test "a stopped stage abandons the request in flight (PROV-2, PIPE-6)", %{tag: tag} do
    parent = self()

    reply = fn _, _ ->
      send(parent, {:transcribing, self()})
      receive do: (:never -> {:ok, "no"})
    end

    stream = open(tag, settings(reply: reply))
    ref = Process.monitor(stream)

    STT.push(stream, TestAudio.tone(100))
    assert_receive {:transcribing, task}, 500

    task_ref = Process.monitor(task)
    STT.stop(stream)

    assert_receive {:DOWN, ^task_ref, :process, ^task, :killed}, 500
    assert_receive {:DOWN, ^ref, :process, ^stream, :normal}, 500
    refute_receive {^tag, {:final, _}}, 100
  end

  # LOG-1: what the stage asks its vendor, and with how much audio, is a line
  # the call's log carries.
  test "a request to the vendor is a line with the audio it carries (LOG-1)", %{tag: tag} do
    stream = open(tag, settings())

    STT.push(stream, TestAudio.tone(100))

    assert_receive {^tag, {:request, %{kind: :partial, audio_ms: 100}}}, 500
  end

  test "closing asks for the final hypothesis, and the line says so (LOG-1)", %{tag: tag} do
    stream = open(tag, settings())

    STT.push(stream, TestAudio.tone(100))
    STT.close(stream)

    assert_receive {^tag, {:request, %{kind: :final, audio_ms: 100}}}, 500
    assert_receive {^tag, {:final, _text}}, 500
  end

  # PROV-2, PROV-3: the stage asks its vendor about the audio so far on the
  # interval, and it waits for an answer rather than piling a request on one in
  # flight. A stage that armed a timer wherever a hypothesis moved kept two
  # paces: against a vendor taking 200 ms to answer it asked every 501 ms
  # instead of every 702, and in a call — where a barge-in opens a stage while
  # the old one is still answering — as little as 89 ms apart, which is how a
  # few seconds of speech becomes a rate limit.
  test "the vendor is asked on the interval, not for every hypothesis (PROV-2, PROV-3)",
       %{tag: tag} do
    settings =
      settings(
        partial_interval_ms: 500,
        min_audio_ms: 20,
        timeout_ms: 5_000,
        # Every hypothesis differs, as a real vendor's do.
        reply: fn _, _ ->
          Process.sleep(200)
          {:ok, "hypothesis #{System.unique_integer([:positive])}"}
        end
      )

    stream = open(tag, settings)
    STT.push(stream, TestAudio.tone(1_000))

    times = request_times(tag, 3_000)
    STT.stop(stream)

    gaps = times |> Enum.chunk_every(2, 1, :discard) |> Enum.map(fn [a, b] -> b - a end)

    assert length(gaps) >= 3, "expected a few requests, not #{inspect(times)}"

    assert Enum.min(gaps) >= 600,
           "the vendor was asked #{Enum.min(gaps)} ms after the request before it: " <>
             "500 ms of interval and a 200 ms answer is 700"
  end

  defp settings(extra \\ []), do: Keyword.merge(FakeSTT.defaults(), extra)

  # A stage the tests opened themselves, closed with the test: shortened to the
  # call the pipeline makes, so it is the real `open/3` path under test.
  defp open(tag, settings) do
    {:ok, stream} = STT.open(FakeSTT, self(), tag, settings)
    on_exit(fn -> STT.stop(stream) end)
    stream
  end

  # Every transcript the stage read out in `ms`, in the order it read them.
  defp partials(tag, ms), do: collect_partials(tag, System.monotonic_time(:millisecond) + ms, [])

  defp collect_partials(tag, deadline, texts) do
    left = deadline - System.monotonic_time(:millisecond)

    if left <= 0 do
      Enum.reverse(texts)
    else
      receive do
        {^tag, {:partial, text}} ->
          collect_partials(tag, deadline, [text | texts])

        _other ->
          collect_partials(tag, deadline, texts)
      after
        left -> Enum.reverse(texts)
      end
    end
  end

  # When the stage asked its vendor, in a window of `ms`, collected rather than
  # waited for: pacing is a property of a stretch of time, not of one event.
  defp request_times(tag, ms),
    do: collect(tag, System.monotonic_time(:millisecond) + ms, [])

  defp collect(tag, deadline, times) do
    left = deadline - System.monotonic_time(:millisecond)

    if left <= 0 do
      Enum.reverse(times)
    else
      receive do
        {^tag, {:request, _}} ->
          collect(tag, deadline, [System.monotonic_time(:millisecond) | times])
      after
        left -> Enum.reverse(times)
      end
    end
  end
end
