# Probe: one clause through the app's Piper provider, against the service
# running on this machine (PIPER-1, PIPER-2, PIPER-4, PIPER-6). Run it with the
# service up: `PIPER_URL` and the voices come from the app's own configuration,
# so this measures the path a call takes and not the service alone.
defmodule Probe do
  alias VoiceAssistant.Speech.TTS.Piper
  alias VoiceAssistant.Speech.TTS.Stream

  def run(voice) do
    settings =
      Piper.defaults()
      |> Keyword.put(:url, Application.get_env(:voice_assistant, :piper)[:url])
      |> Keyword.put(:voice, voice)

    started = System.monotonic_time(:millisecond)

    case Piper.open(self(), :tts, settings) do
      {:ok, stream} ->
        IO.puts("voice #{inspect(voice)}: stage open in #{System.monotonic_time(:millisecond) - started} ms")
        Stream.say(stream, "Hallo, dit is een test van de stem van Piper op deze machine.")
        collect(stream, started, %{frames: 0, bytes: 0, first_ms: nil})

      {:error, reason} ->
        IO.puts("voice #{inspect(voice)}: open -> {:error, #{inspect(reason)}}")
    end
  end

  defp collect(stream, started, acc) do
    now = fn -> System.monotonic_time(:millisecond) - started end

    receive do
      {:tts, {:audio, chunk}} when is_binary(chunk) ->
        acc = %{acc | frames: acc.frames + 1, bytes: acc.bytes + byte_size(chunk), first_ms: acc.first_ms || now.()}
        collect(stream, started, acc)

      {:tts, {:spoken, text}} ->
        IO.puts("  spoke #{inspect(text)}: #{acc.frames} frames, #{acc.bytes} bytes, first frame #{acc.first_ms} ms, clause done #{now.()} ms")
        Stream.close(stream)

      {:tts, {:error, reason}} ->
        IO.puts("  error: #{inspect(reason)}")
        Stream.close(stream)

      {:tts, other} ->
        IO.puts("  event: #{inspect(other)}")
        collect(stream, started, acc)
    after
      20_000 -> IO.puts("  timeout")
    end
  end
end

IO.puts("url -> #{inspect(Application.get_env(:voice_assistant, :piper)[:url])}")
Enum.each([nil, "nl_NL-mls-medium", "en_US-lessac-medium"], &Probe.run/1)
