defmodule VoiceAssistant.VAD.Silero do
  @moduledoc """
  Voice-activity detection scored by silero through the local speech service
  (`specs/sherpa.md`, SHERPA-9 to SHERPA-13).

  The frames the call feeds are cut into the windows a model scores at once —
  512 samples, 32 ms at the transport's rate — and the service answers a score
  between 0 and 1 for each window: what it thinks is the chance that the audio
  it was given is speech. The judgement on that score is
  `VoiceAssistant.VAD.Policy`, the same hysteresis the level-based detector
  applies (TURN-3, TURN-10, TURN-11), and it is why this detector's thresholds
  are scores rather than levels (SHERPA-10).

  A frame is not necessarily a window, so the audio that has not filled one yet
  is carried, and a window's verdict is delivered on the push of the frame that
  completed it — at most one window behind the audio it is about (SHERPA-12). A
  push that completes several windows answers with the last of their verdicts.

  The model keeps state between windows, and the state of one call is not the
  state of another's, so every request carries a session this detector made for
  the call it belongs to, and closing the detector tells the service to drop it
  (SHERPA-11).

  `:plug` points the requests at an in-process `Plug` instead of the service,
  which is how it is tested with nothing installed and no network (SHERPA-14,
  `specs/harness.md`, HARNESS-6). Nothing here reads a key or is handed a proxy:
  the service is on this machine (SHERPA-8).
  """

  @behaviour VoiceAssistant.VAD

  alias VoiceAssistant.VAD.Policy

  # Where the local speech service listens when nothing names another address
  # (`specs/sherpa.md`, SHERPA-2).
  @url "http://127.0.0.1:5001"

  defstruct url: @url,
            session: nil,
            sample_rate: 16_000,
            window_samples: 512,
            carry: <<>>,
            policy: %Policy{},
            level: 0.0,
            timeout_ms: 500,
            plug: nil,
            failed?: false

  @type t :: %__MODULE__{}

  @impl true
  def new(opts \\ []) do
    %__MODULE__{
      url: Keyword.get(opts, :url) || url(),
      session: Keyword.get(opts, :session) || session(),
      sample_rate: Keyword.get(opts, :sample_rate, 16_000),
      window_samples: Keyword.get(opts, :window_samples, 512),
      timeout_ms: Keyword.get(opts, :timeout_ms, 500),
      plug: Keyword.get(opts, :plug),
      # A score is not a level: this detector's own defaults, under whatever the
      # call configured (SHERPA-10).
      policy:
        Policy.new(
          [speech_threshold: 0.5, end_threshold: 0.35]
          |> Keyword.merge(
            Keyword.take(opts, [:speech_threshold, :end_threshold, :silence_ms, :onset_confirm_ms])
          )
        )
    }
  end

  @impl true
  def push(%__MODULE__{} = detector, frame) do
    window_bytes = detector.window_samples * 2
    {windows, carry} = split(detector.carry <> frame, window_bytes)
    detector = %{detector | carry: carry}

    if windows == <<>> do
      {detector, :none}
    else
      case score(detector, windows) do
        {:ok, scores} -> judge(detector, scores)
        {:error, message} -> report(detector, message)
      end
    end
  end

  @impl true
  def speaking?(%__MODULE__{policy: policy}), do: Policy.speaking?(policy)

  @impl true
  def spoken_ms(%__MODULE__{policy: policy}), do: Policy.spoken_ms(policy)

  @impl true
  def level(%__MODULE__{level: level}), do: level

  @impl true
  def end_threshold(%__MODULE__{policy: policy}), do: policy.end_threshold

  @impl true
  def close(%__MODULE__{} = detector) do
    # Best effort: a call that is ending is not held up by a service that is
    # already gone, and its state is dropped with the timeout if this is lost.
    request =
      [url: endpoint(detector, "vad"), params: [session: detector.session], retry: false]
      |> put_plug(detector)

    Req.delete(request)
    :ok
  end

  ## the policy over the scores

  # One verdict per window, applied in the order the windows came in. A push
  # that completes several of them answers with the last verdict, which is where
  # the detector is now (SHERPA-12).
  defp judge(detector, scores) do
    ms = round(detector.window_samples * 1000 / detector.sample_rate)

    {policy, detector, event} =
      Enum.reduce(scores, {detector.policy, detector, :none}, fn score,
                                                                 {policy, detector, last} ->
        {policy, event} = Policy.step(policy, score * 1.0, ms)
        {policy, %{detector | level: score * 1.0}, if(event == :none, do: last, else: event)}
      end)

    {%{detector | policy: policy, failed?: false}, event}
  end

  # A detector that cannot be scored says so once rather than once a frame: the
  # audio it could not score is no speech, and the call counts it as such
  # (SHERPA-13).
  defp report(%__MODULE__{failed?: true} = detector, _message),
    do: {%{detector | level: 0.0}, :none}

  defp report(%__MODULE__{} = detector, message),
    do: {%{detector | failed?: true, level: 0.0}, {:error, message}}

  ## the service

  defp score(detector, windows) do
    request =
      [
        url: endpoint(detector, "vad"),
        params: [session: detector.session],
        body: windows,
        headers: [{"content-type", "application/octet-stream"}],
        receive_timeout: detector.timeout_ms,
        # A window is asked about once; the next frame carries audio that is
        # worth more than a second attempt at this one.
        retry: false
      ]
      |> put_plug(detector)

    case Req.post(request) do
      {:ok, %{status: 200, body: %{"scores" => scores}}} when is_list(scores) ->
        windows = div(byte_size(windows), detector.window_samples * 2)

        if length(scores) == windows and Enum.all?(scores, &is_number/1) do
          {:ok, scores}
        else
          {:error, unexpected(detector, "it scored #{length(scores)} of #{windows} windows")}
        end

      {:ok, %{status: 200, body: body}} ->
        {:error, unexpected(detector, inspect(body))}

      {:ok, %{status: status}} ->
        {:error, unexpected(detector, "it answered #{status}")}

      {:error, reason} ->
        {:error, unexpected(detector, inspect(reason))}
    end
  end

  defp unexpected(detector, reason) do
    "the detector cannot score audio with the local speech service at " <>
      "#{detector.url}: #{reason}"
  end

  # What is not a whole window yet waits for the frame that completes it.
  defp split(bytes, window_bytes) do
    case byte_size(bytes) do
      size when size < window_bytes ->
        {<<>>, bytes}

      size ->
        whole = div(size, window_bytes) * window_bytes
        <<windows::binary-size(whole), rest::binary>> = bytes
        {windows, rest}
    end
  end

  defp endpoint(detector, path) do
    detector.url |> String.trim_trailing("/") |> Kernel.<>("/" <> path)
  end

  defp put_plug(request, detector) do
    case detector.plug do
      nil -> request
      plug -> Keyword.put(request, :plug, plug)
    end
  end

  # This call's own model state (SHERPA-11), named so that two calls on the same
  # machine cannot be scored as one.
  defp session, do: Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)

  # Where the service runs (SHERPA-2): `config/runtime.exs` reads `SHERPA_URL`
  # into the application environment.
  defp url do
    Application.get_env(:voice_assistant, :sherpa, []) |> Keyword.get(:url) || @url
  end
end
