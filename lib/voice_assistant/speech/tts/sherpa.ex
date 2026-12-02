defmodule VoiceAssistant.Speech.TTS.Sherpa do
  @moduledoc """
  Piper voices, spoken by the local speech service (`specs/sherpa.md`, SHERPA-3
  to SHERPA-5).

  The service is sherpa-onnx behind an HTTP interface: `POST {url}/tts` with the
  clause as JSON, answered with that clause's audio as a WAV. There is no vendor
  and no key — the service is on this machine, so nothing here reads one
  (SHERPA-8, PROV-13) — and the request is handed no proxy, because the
  environment's proxy is not what reaches it (PROV-10).

  The answer is read out of its own header: the rate it names is the rate its
  audio is taken to be at, and it is brought to the transport's 16 kHz
  (`specs/transport.md`, XPORT-3). A clause is answered whole, so the silence
  between two clauses is one clause's synthesis (`specs/latency.md`, LAT-3), and
  whether that fits a call is a measurement of the voice on the machine that
  runs it (LAT-8).

  Opening the stage asks the service who it is (SHERPA-5): a service that is not
  running is a call that says so at once, rather than a reply that fails clause
  by clause.

  `:plug` points the requests at an in-process `Plug` instead of the service,
  which is how its request building and response parsing are tested with nothing
  installed, no key and no network (SHERPA-14, PROV-8, `specs/harness.md`,
  HARNESS-6).
  """

  @behaviour VoiceAssistant.Speech.TTS

  alias VoiceAssistant.Speech.TTS.Stream
  alias VoiceAssistant.Speech.TTS.WAV

  # Where the local speech service listens when nothing names another address
  # (SHERPA-2).
  @url "http://127.0.0.1:5001"

  @impl true
  def defaults do
    [
      provider: __MODULE__,
      url: url(),
      # The voice and its settings are the service's own until one is named: a
      # request carries the ones that are configured and no others (SHERPA-4).
      voice: nil,
      speed: nil,
      speaker: nil,
      # How the clause's audio is cut up on the way out: the transport's own
      # framing, so a frame is written to the socket as it is (XPORT-2).
      chunk_ms: 20,
      timeout_ms: 10_000,
      plug: nil
    ]
  end

  @impl true
  def open(owner, tag, settings) do
    case reachable(settings) do
      :ok -> Stream.start_link(__MODULE__, owner, tag, settings)
      {:error, message} -> {:error, message}
    end
  end

  @impl true
  def synthesize(text, settings, sink) do
    request =
      [
        url: endpoint(settings, "tts"),
        json: body(text, settings),
        # The answer is audio and not JSON, and a clause is not worth retrying:
        # the reply has moved on by the time a second attempt answered.
        decode_body: false,
        retry: false,
        # The answer as it arrives, for what it settles of it: this service
        # answers with a clause's whole WAV, and the walk hands its audio over
        # where it lands (SHERPA-3).
        into: reader(sink)
      ]
      |> put_plug(settings)

    case Req.post(request) do
      {:ok, %{status: 200} = response} ->
        response
        |> Req.Response.get_private(:reader, WAV.new(sink, nil))
        |> WAV.finish()

      {:ok, %{status: status}} ->
        {:error, {:status, status}}

      {:error, reason} ->
        {:error, {:request, reason}}
    end
  end

  ## the answer, as it is read

  # The callback the body of an answer arrives through, one stretch at a time.
  # There is no rate to fall back on here — the WAV names the voice's own — so
  # bytes that are not a WAV are the malformed answer they are rather than audio
  # at a rate assumed in this file (SHERPA-3, SHERPA-13).
  defp reader(sink) do
    fn {:data, chunk}, {request, response} ->
      # An answer that is not a 200 carries no clause's audio (SHERPA-13).
      if response.status != 200 do
        {:halt, {request, response}}
      else
        reader =
          WAV.push(Req.Response.get_private(response, :reader, WAV.new(sink, nil)), chunk)

        response = Req.Response.put_private(response, :reader, reader)

        # A malformed answer is not worth reading to the end of (SHERPA-13).
        if WAV.error(reader) do
          {:halt, {request, response}}
        else
          {:cont, {request, response}}
        end
      end
    end
  end

  ## the service

  # Opening the stage asks the service who it is (SHERPA-5), so a service that
  # is not running fails the stage with the address it reached for rather than
  # one clause at a time.
  defp reachable(settings) do
    request =
      [url: endpoint(settings, "info"), decode_body: false, retry: false]
      |> put_plug(settings)

    case Req.get(request) do
      {:ok, %{status: 200}} -> :ok
      {:ok, %{status: status}} -> {:error, unreachable(settings, "it answered #{status}")}
      {:error, reason} -> {:error, unreachable(settings, "#{inspect(reason)}")}
    end
  end

  defp unreachable(settings, reason) do
    "the :tts stage cannot reach the local speech service at " <>
      "#{Keyword.fetch!(settings, :url)}: #{reason}"
  end

  # What the service is asked to speak: the clause, and the voice and its
  # settings when they are configured (SHERPA-4). It speaks in its own voice
  # when none is named, so an unset one is left out rather than sent as null.
  defp body(text, settings) do
    %{text: text}
    |> put_value(:voice, voice(settings))
    |> put_value(:speed, Keyword.get(settings, :speed))
    |> put_value(:speaker, Keyword.get(settings, :speaker))
  end

  # A voice chosen on a lab page arrives as the model that page picked, and a
  # voice configured for the stage arrives as `:voice` (SHERPA-4, SHERPA-15,
  # `specs/lab.md`, LAB-7).
  defp voice(settings), do: Keyword.get(settings, :voice) || Keyword.get(settings, :model)

  defp put_value(body, _key, nil), do: body
  defp put_value(body, key, value), do: Map.put(body, key, value)

  defp endpoint(settings, path) do
    settings |> Keyword.fetch!(:url) |> String.trim_trailing("/") |> Kernel.<>("/" <> path)
  end

  defp put_plug(request, settings) do
    case Keyword.get(settings, :plug) do
      nil -> request
      plug -> Keyword.put(request, :plug, plug)
    end
  end

  # Where the service runs (SHERPA-2): `config/runtime.exs` reads `SHERPA_URL`
  # into the application environment.
  defp url do
    Application.get_env(:voice_assistant, :sherpa, []) |> Keyword.get(:url) || @url
  end

  # LAT-9: a clause answered whole is counted when its last frame arrives, 426 to
  # 542 ms for 66 to 82 characters on this machine, so 600 is one clause with
  # headroom — and still a trip on the cold start, which is what the number is
  # for (`specs/latency.md`).
  @impl true
  def budget, do: [tts_budget_ms: 600]
end
