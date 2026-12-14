defmodule VoiceAssistant.Speech.STT.Sherpa do
  @moduledoc """
  Parakeet, recognised by the local speech service (`specs/sherpa.md`, SHERPA-6
  to SHERPA-8).

  The service transcribes a buffer rather than a socket, so the streaming the
  pipeline needs is built on `VoiceAssistant.Speech.STT.Stream`: the audio so far
  is posted to `{url}/asr` again as the user speaks, and the stable prefix of the
  successive hypotheses is the partial — the same rolling hypothesis every HTTP
  recogniser shares (PROV-11). What goes over the wire is the audio itself, PCM16
  16 kHz mono, which is the format the transport already delivers
  (`specs/transport.md`, XPORT-3), so nothing is wrapped and nothing is
  re-encoded.

  There is no vendor and no key (SHERPA-8, PROV-13): the service is on this
  machine, so this provider reads no key and hands its request no proxy
  (PROV-10).

  `:plug` points the request at an in-process `Plug` instead of the service,
  which is how its request building and response parsing are tested with nothing
  installed and no network (SHERPA-14, PROV-8, `specs/harness.md`, HARNESS-6).
  """

  @behaviour VoiceAssistant.Speech.STT

  alias VoiceAssistant.Speech.STT.Stream

  # Where the local speech service listens when nothing names another address
  # (SHERPA-2).
  @url "http://127.0.0.1:5001"

  @impl true
  def defaults do
    [
      provider: __MODULE__,
      url: url(),
      # The parakeet transducer the service loads, and the two settings that pace
      # a hypothesis (SHERPA-7).
      model: "sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8",
      # Three seconds, not the stage's 500 ms: a hypothesis here is a whole
      # decode of the utterance so far, about 215 ms per second of audio on this
      # machine, so a faster pace would spend more than the utterance lasts and
      # leave the final waiting behind it (SHERPA-7, `specs/latency.md`).
      partial_interval_ms: 3000,
      min_audio_ms: 200,
      timeout_ms: 10_000,
      plug: nil
    ]
  end

  @impl true
  def open(owner, tag, settings), do: Stream.start_link(__MODULE__, owner, tag, settings)

  # PROV-17: what a switch asks before it takes it — the service answers who it is
  # (`info`, SHERPA-2) and says whether it has the model this stage would post to.
  # Nothing is transcribed and no buffer is sent to find out.
  @impl true
  def available(settings) do
    request =
      [
        url: endpoint(settings, "info"),
        retry: false,
        receive_timeout: Keyword.get(settings, :timeout_ms, 10_000)
      ]
      |> put_plug(settings)

    case Req.get(request) do
      {:ok, %{status: 200, body: body}} -> loaded(body, settings)
      {:ok, %{status: status}} -> {:error, unreachable(settings, "it answered #{status}")}
      {:error, reason} -> {:error, unreachable(settings, inspect(reason))}
    end
  end

  # The models the service says it has loaded, which is where a recognition
  # request's `:model` has to be (SHERPA-2, SHERPA-7).
  defp loaded(%{"asr" => %{"models" => models}}, settings) when is_list(models) do
    model = Keyword.fetch!(settings, :model)

    if model in models do
      :ok
    else
      {:error,
       "the local speech service has no recogniser #{inspect(model)}; it has #{loaded(models)}"}
    end
  end

  defp loaded(body, settings) do
    {:error, unreachable(settings, "its info is not what the service promises: #{inspect(body)}")}
  end

  defp loaded([]), do: "none loaded"
  defp loaded(models), do: Enum.join(models, ", ")

  defp unreachable(settings, reason) do
    "the :stt stage cannot reach the local speech service at " <>
      "#{Keyword.fetch!(settings, :url)}: #{reason}"
  end

  @impl true
  def transcribe(audio, settings) do
    request =
      [
        url: endpoint(settings, "asr"),
        params: [model: Keyword.fetch!(settings, :model)] ++ partial(settings),
        body: audio,
        headers: [{"content-type", "application/octet-stream"}],
        receive_timeout: Keyword.get(settings, :timeout_ms, 10_000),
        # A transcription is not worth retrying: the utterance has moved on by
        # the time a second attempt answered.
        retry: false
      ]
      |> put_plug(settings)

    case Req.post(request) do
      {:ok, %{status: 200, body: %{"text" => text}}} when is_binary(text) -> {:ok, text}
      {:ok, %{status: 200, body: body}} -> {:error, {:unexpected, body}}
      {:ok, %{status: status}} -> {:error, {:status, status}}
      {:error, reason} -> {:error, {:request, reason}}
    end
  end

  # A hypothesis says that it is one (SHERPA-17): the service answers a
  # hypothesis it cannot start at once with an empty transcript rather than
  # queueing it in front of a final. A final carries no mark, which is what makes
  # it the request the recogniser answers next.
  defp partial(settings) do
    if Keyword.get(settings, :kind) == :partial, do: [partial: 1], else: []
  end

  defp put_plug(request, settings) do
    case Keyword.get(settings, :plug) do
      nil -> request
      plug -> Keyword.put(request, :plug, plug)
    end
  end

  # The recognition endpoint within the service at `:url` (SHERPA-2, SHERPA-6),
  # built the way the synthesis provider builds its own: `:url` is the address
  # the service listens on, and the model is a parameter of the endpoint
  # (SHERPA-7).
  defp endpoint(settings, path) do
    settings |> Keyword.fetch!(:url) |> String.trim_trailing("/") |> Kernel.<>("/" <> path)
  end

  # Where the service runs (SHERPA-2): `config/runtime.exs` reads `SHERPA_URL`
  # into the application environment.
  defp url do
    Application.get_env(:voice_assistant, :sherpa, []) |> Keyword.get(:url) || @url
  end

  # LAT-9: what the recogniser's final costs is a share of how long the user spoke
  # rather than a fixed number — about 215 ms per second of audio on this machine
  # — so 1200 holds five seconds of speech and still trips past about five and a
  # half (`specs/latency.md`).
  @impl true
  def budget, do: [stt_budget_ms: 1200]
end
