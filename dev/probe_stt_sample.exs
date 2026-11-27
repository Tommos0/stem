# A recorded sample through the speech-to-text path a call builds: the clip is
# replayed through the same detector, the same hold and the same frames the call
# uses, so each window printed below is what the call uploads for that utterance.
# The vendor is then asked about the whole clip in one request and about each
# window on its own, so a transcript that lost words can be told apart from audio
# that never carried them.
#
#   mix run dev/probe_stt_sample.exs                  # test/fixtures/jfk
#   mix run dev/probe_stt_sample.exs path/to/clip.pcm  # any 16 kHz PCM16 mono
#
# What it answers that the suite cannot (HARNESS-5 keeps the suite off the network
# and the key): the shipped end-of-speech window against real speech (TURN-3), and
# what a vendor makes of the audio held between two utterances (TURN-12).
alias VoiceAssistant.{Audio, Providers, VAD}

defmodule Sample do
  # The call's own hold (Call.hold/3, TURN-12): the newest frames that fit in
  # `:pre_roll_ms` whatever their level, and in front of them the frames above
  # `:end_threshold`, up to `:hold_ms` of audio in all.
  def hold(pending, entry, settings) do
    limit = div(settings[:sample_rate] * 2 * settings[:pre_roll_ms], 1000)
    cap = div(settings[:sample_rate] * 2 * settings[:hold_ms], 1000)
    end_threshold = settings[:vad][:end_threshold]

    [entry | pending]
    |> Enum.reduce_while({[], 0}, fn {_i, frame} = entry, {kept, bytes} ->
      size = byte_size(frame)

      cond do
        bytes + size > cap -> {:halt, {kept, bytes}}
        bytes < limit -> {:cont, {[entry | kept], bytes + size}}
        Audio.rms(frame) >= end_threshold -> {:cont, {[entry | kept], bytes + size}}
        true -> {:cont, {kept, bytes}}
      end
    end)
    |> elem(0)
    |> Enum.reverse()
  end

  # The call's own rule (Call.collect/2, Call.speech_start/2): while the detector
  # is speaking a frame joins the utterance; between utterances only the newest
  # pre-roll is kept, and a confirmed onset begins with it. Every list is kept
  # newest first, as the call keeps it, and turned round at the end.
  def utterances(frames, settings) do
    {open, past, _pending, _vad} =
      Enum.reduce(frames, {[], [], [], VAD.new(settings[:vad])}, fn {frame, i},
                                                                    {open, past, pending, vad} ->
        {vad, event} = VAD.push(vad, frame)

        case event do
          :speech_start ->
            {[%{frames: [{i, frame} | pending], spoken_ms: nil} | open], past, [], vad}

          :speech_end ->
            [current | rest] = open
            {rest, [%{current | spoken_ms: VAD.spoken_ms(vad)} | past], [], vad}

          :none ->
            if VAD.speaking?(vad) do
              [current | rest] = open
              {[%{current | frames: [{i, frame} | current.frames]} | rest], past, pending, vad}
            else
              {open, past, hold(pending, {i, frame}, settings), vad}
            end
        end
      end)

    done = fn list ->
      list
      |> Enum.map(fn utterance ->
        {frames, spoken_ms} = {Enum.reverse(utterance.frames), utterance.spoken_ms}
        indexes = Enum.map(frames, fn {i, _} -> i end)
        audio = frames |> Enum.map(fn {_i, f} -> f end) |> IO.iodata_to_binary()

        %{
          from_ms: Enum.min(indexes) * 20,
          to_ms: (Enum.max(indexes) + 1) * 20,
          spoken_ms: spoken_ms,
          audio: audio
        }
      end)
    end

    {done.(Enum.reverse(past)), done.(Enum.reverse(open))}
  end

  # What the listener said just before a window begins: a window that opens on
  # audio above the speech threshold has had speech cut off its front (TURN-10).
  def before(frames, at_index, ms, threshold) do
    frames
    |> Enum.filter(fn {_frame, i} -> i < at_index and i >= at_index - div(ms, 20) end)
    |> Enum.map(fn {frame, _i} -> Audio.rms(frame) end)
    |> case do
      [] -> 0.0
      levels -> Enum.max(levels)
    end
    |> then(fn level -> {Float.round(level, 4), level >= threshold} end)
  end

  # The clip's own level, 100 ms a bucket, so where the speech is can be seen
  # beside where the detector put the boundaries.
  def envelope(frames, settings) do
    frames
    |> Enum.chunk_every(div(100, 20))
    |> Enum.map(fn bucket ->
      level =
        bucket
        |> Enum.map(fn {f, _i} -> Audio.rms(f) end)
        |> Enum.sum()
        |> Kernel./(length(bucket))

      cond do
        level >= settings[:vad][:speech_threshold] -> "#"
        level >= settings[:vad][:end_threshold] -> "+"
        level >= 0.005 -> "."
        true -> " "
      end
    end)
  end

  def ms(bytes, rate \\ 16_000), do: div(bytes * 1000, 2 * rate)
end

rate = 16_000
voice = Application.get_env(:voice_assistant, :voice, [])
settings = Providers.settings(:stt)
provider = settings[:provider]
tail_ms = 1300

# The sample is a checked-in case (HARNESS-1); its clip is read here by path
# rather than through the suite's loader, which is compiled for the tests only.
fixture = "test/fixtures/jfk"

# A user stops talking by going quiet, so the clip is fed as it was recorded and
# then silence, which is what closes its last utterance.
{clip, speech} =
  case System.argv() do
    [path] -> {path, File.read!(path)}
    [] -> {"fixture jfk", File.read!(Path.join(fixture, "audio.pcm"))}
    _ -> raise ArgumentError, "one clip at a time"
  end

fed = speech <> :binary.copy(<<0::signed-little-16>>, div(rate * tail_ms, 1000))
bytes = div(rate * voice[:frame_ms], 1000) * 2

IO.puts("""
clip: #{clip}, #{Sample.ms(byte_size(speech))} ms of speech, then #{tail_ms} ms of silence
stage: #{inspect(provider)} #{settings[:model]}
voice: frame_ms #{voice[:frame_ms]}, vad #{inspect(voice[:vad])}, pre_roll_ms #{voice[:pre_roll_ms]}, hold_ms #{voice[:hold_ms]}, min_utterance_ms #{voice[:min_utterance_ms]}
key: #{if settings[:api_key] in [nil, ""], do: "MISSING", else: "present"}
""")

frames =
  fed
  |> :binary.bin_to_list()
  |> Enum.chunk_every(bytes)
  |> Enum.map(&:binary.list_to_bin/1)
  |> Enum.with_index()

{heard, open} = Sample.utterances(frames, Keyword.merge(voice, sample_rate: rate))
utterances = Enum.filter(heard, &(&1.spoken_ms >= voice[:min_utterance_ms]))
threshold = voice[:vad][:speech_threshold]

ask = fn name, audio ->
  t0 = System.monotonic_time(:millisecond)
  result = provider.transcribe(audio, settings)

  case result do
    {:ok, text} ->
      IO.puts(
        "#{name} #{Sample.ms(byte_size(audio))} ms of audio, #{System.monotonic_time(:millisecond) - t0} ms -> #{inspect(text)}"
      )

    other ->
      IO.puts("#{name} #{Sample.ms(byte_size(audio))} ms of audio -> #{inspect(other)}")
  end
end

IO.puts(
  "the clip, 100 ms a character — # above the speech threshold #{threshold}, + above :end_threshold #{voice[:vad][:end_threshold]}, . quieter, space silent"
)

Sample.envelope(frames, Keyword.merge(voice, sample_rate: rate))
|> Enum.chunk_every(10)
|> Enum.each(fn bucket ->
  IO.puts(
    "#{String.pad_leading("#{hd(bucket)}", 0) |> String.pad_leading(5)} ms |#{Enum.join(bucket, "")}|"
  )
end)

IO.puts("\nwhere the call cut the utterance, and what it did with the audio")
uploaded = Enum.sum(Enum.map(utterances, &byte_size(&1.audio)))

for {utterance, i} <- Enum.with_index(utterances, 1) do
  {level, speech?} = Sample.before(frames, div(utterance.from_ms, 20), 500, threshold)

  IO.puts(
    "  utterance #{i}: clip #{utterance.from_ms} ms -> #{utterance.to_ms} ms (#{Map.get(utterance, :spoken_ms)} ms of speech above the threshold)" <>
      " — the 500 ms before it peaked at #{level}#{if speech?, do: " (SPEECH CUT OFF)", else: ""}"
  )
end

IO.puts(
  "  uploaded #{Sample.ms(uploaded)} ms of the #{Sample.ms(byte_size(fed))} ms fed: #{Sample.ms(byte_size(fed) - uploaded)} ms never reached a vendor"
)

IO.puts(
  "  still open at the end: #{if open == [], do: "none", else: inspect(Enum.map(open, &{&1.from_ms, &1.to_ms}))}"
)

IO.puts("\nwhole clip in one request — what one utterance would have carried")
ask.("  one:", fed)

IO.puts("\nwindows, cut the way the call cuts them (#{length(utterances)} utterances)")
for {utterance, i} <- Enum.with_index(utterances, 1), do: ask.("  #{i}:", utterance.audio)

# What the cut left out: the audio between two windows is in neither of them, and
# the union of the windows is what the call heard of the clip.
gaps =
  utterances
  |> Enum.chunk_every(2, 1, :discard)
  |> Enum.map(fn [a, b] -> {a.to_ms, b.from_ms} end)

slice = fn from_ms, to_ms ->
  binary_part(fed, div(from_ms * rate * 2, 1000), div((to_ms - from_ms) * rate * 2, 1000))
end

for {from_ms, to_ms} <- gaps, to_ms > from_ms do
  IO.puts("\nthe gap between two windows, clip #{from_ms} ms -> #{to_ms} ms")
  ask.("  gap:", slice.(from_ms, to_ms))
end

labels = Enum.map(utterances, &{&1.from_ms, &1.to_ms})
IO.puts("\neverything the call heard, its windows back to back: #{inspect(labels)}")
windows_joined = Enum.map(utterances, & &1.audio) |> IO.iodata_to_binary()
ask.("  windows:", windows_joined)
