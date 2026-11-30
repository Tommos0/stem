# A live probe of the reply path with the real vendors and the real clause
# cutting.
#
# This is a developer tool and NOT a test: it uses the network and the keys, and
# no test may. LAT-6's harness is phase 6 and does not exist yet, so this is how
# a real call's first audio is measured today; `specs/plans/build-order.md`
# quotes what it measured for phase 4.
#
#     OPENROUTER_MODEL=<id> CLAUSE_MAX_CHARS=<n> mix run dev/probe_reply.exs
#
# The model stage is asked; its reply is cut with `Pipeline.clauses/2`, the same
# function the call uses; each clause is handed to synthesis as it completes; and
# the first audio frame's time from the request is reported. The audio is written
# to tmp/reply.wav.
#
# Not a test: it uses the network and the keys, and no test may.

defmodule Probe do
  alias VoiceAssistant.Chat.LLM
  alias VoiceAssistant.Pipeline
  alias VoiceAssistant.Providers
  alias VoiceAssistant.Speech.TTS

  def run(prompt) do
    voice = Application.get_env(:voice_assistant, :voice, [])
    llm_settings = Providers.settings(:llm)
    messages = Pipeline.messages(prompt, voice)

    max_chars =
      case System.get_env("CLAUSE_MAX_CHARS") do
        nil -> Pipeline.clause_max_chars(voice)
        value -> String.to_integer(value)
      end

    IO.puts("model:    #{inspect(llm_settings[:model] || llm_settings[:default_model])}")
    IO.puts("clause:   #{max_chars} characters")
    IO.puts("asked:    #{inspect(prompt)}")

    {:ok, llm} = LLM.open(Providers.provider(:llm), self(), :llm, messages, llm_settings)

    loop(llm, voice, %{
      max_chars: max_chars,
      started: now(),
      text: "",
      said: "",
      said_count: 0,
      spoken: 0,
      audio: <<>>,
      first_delta: nil,
      first_clause: nil,
      first_audio: nil,
      tts: nil,
      done?: false,
      stop: nil,
      failed?: false
    })
  end

  defp loop(llm, voice, state) do
    receive do
      {:llm, {:delta, delta}} ->
        text = state.text <> delta
        {clauses, tail} = Pipeline.clauses(state.said, text, state.max_chars)
        # `said` is what has been cut: the text without the tail held back, as
        # the call itself computes it (`utterance.ex`).
        said = binary_part(text, 0, byte_size(text) - byte_size(tail))

        state = %{state | text: text, said: said, first_delta: state.first_delta || now() - state.started}

        state =
          Enum.reduce(clauses, state, fn clause, state ->
            state = say(state, clause)
            %{state | first_clause: state.first_clause || now() - state.started}
          end)

        loop(llm, voice, state)

      {:llm, {:done, reason}} ->
        rest = String.replace_prefix(state.text, state.said, "") |> String.trim()

        # A reply whose first clause is only cut when the model stops — a
        # sentence that never ended, or one longer than the clause length — has
        # its first clause here, and not in the deltas above.
        state =
          if rest == "" do
            state
          else
            say(%{state | first_clause: state.first_clause || now() - state.started}, rest)
          end
        LLM.close(llm)
        if state.tts, do: TTS.close(state.tts)
        state = %{state | done?: true, stop: reason}
        if state.spoken >= state.said_count, do: report(state), else: loop(llm, voice, state)

      {:llm, {:error, reason}} ->
        IO.puts("the model failed: #{inspect(reason)}")
        report(%{state | failed?: true})

      {:llm, {:tool_call, call}} ->
        IO.puts("a tool call the probe ignores: #{inspect(call)}")
        loop(llm, voice, state)

      {:tts, {:audio, pcm}} ->
        loop(llm, voice, %{state | audio: state.audio <> pcm, first_audio: state.first_audio || now() - state.started})

      {:tts, {:spoken, _clause}} ->
        state = %{state | spoken: state.spoken + 1}
        if state.done? and state.spoken >= state.said_count, do: report(state), else: loop(llm, voice, state)

      {:tts, {:error, reason}} ->
        IO.puts("synthesis failed: #{inspect(reason)}")
        report(%{state | failed?: true})

      other ->
        IO.puts("an event the probe does not know: #{inspect(other)}")
        loop(llm, voice, state)
    after
      60_000 ->
        IO.puts("timed out waiting for the reply")
        report(%{state | failed?: true})
    end
  end

  defp say(%{tts: nil} = state, clause) do
    settings = Providers.settings(:tts)
    {:ok, tts} = TTS.open(Providers.provider(:tts), self(), :tts, settings)
    TTS.say(tts, clause)
    %{state | tts: tts, said_count: state.said_count + 1}
  end

  defp say(state, clause) do
    TTS.say(state.tts, clause)
    %{state | said_count: state.said_count + 1}
  end

  defp report(state) do
    File.mkdir_p!("tmp")
    File.write!("tmp/reply.wav", wav(state.audio))
    clauses = state.said_count

    IO.puts("""
    --- measured from the model's request ---
    first token          #{state.first_delta} ms
    first clause ready   #{state.first_clause} ms
    FIRST AUDIO          #{state.first_audio} ms   <- LAT-1's budget is #{budget()} ms
    synthesis first frame #{ttfb(state)} ms   <- from the clause to its first frame
    clauses              #{clauses} said, #{state.spoken} spoken
    audio                #{byte_size(state.audio)} bytes, ~#{div(byte_size(state.audio), 32)} ms
    stop reason          #{inspect(state.stop)}
    the reply            #{inspect(String.slice(state.text, 0, 120))}
    """)

    if state.failed? or state.spoken < clauses, do: System.halt(1), else: System.halt(0)
  end

  # What the first frame of the first clause cost after the clause was handed to
  # synthesis: the term the streaming provider (PROV-12) is meant to shrink from
  # a clause's whole synthesis to the vendor's first bytes.
  defp ttfb(%{first_audio: at, first_clause: from})
       when is_integer(at) and is_integer(from),
       do: at - from

  defp ttfb(_state), do: nil

  # LAT-1's budget, as the configuration has it.
  defp budget, do: Keyword.get(Application.get_env(:voice_assistant, :voice, []), :first_audio_p95_ms, "?")

  defp wav(pcm) do
    rate = 16_000

    <<"RIFF", byte_size(pcm) + 36::little-32, "WAVE", "fmt ", 16::little-32, 1::little-16,
      1::little-16, rate::little-32, rate * 2::little-32, 2::little-16, 16::little-16, "data",
      byte_size(pcm)::little-32, pcm::binary>>
  end

  defp now, do: System.monotonic_time(:millisecond)
end

prompt =
  case System.argv() do
    [] -> "In one short sentence, say what a local voice assistant is good for."
    words -> Enum.join(words, " ")
  end

Probe.run(prompt)
