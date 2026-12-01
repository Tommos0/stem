defmodule VoiceAssistant.Echo do
  @moduledoc """
  The echo gate: the audio a call is playing out, as the reference an inbound
  frame is judged against (TURN-14 to TURN-18).

  The browser cancels what its own speakers put back into the microphone
  (`specs/transport.md`, XPORT-7, XPORT-11), and that is the first line of
  defence. It is not the only one: a browser that does not apply the constraint,
  a page open on a speaker at full volume, or a headset taken off puts the
  assistant's own voice into the inbound stream, where the detector reads it as
  the user being back — a reply barged in on by its own last clause, transcribed
  as a new turn (TURN-8). So the call keeps a reference of the frames it has
  written and estimates the level its playout produces at the microphone; a
  frame that does not rise above that estimate is the assistant's own audio, and
  the detector is handed silence in its place.

  The estimate is measured, not configured (TURN-15): the ratio of an inbound
  frame to the loudest frame of the reference is the gain of the echo path, so a
  page whose echo cancellation runs teaches the call that the echo is very quiet
  — and a voice over it is the user's at any normal level — while a page without
  it teaches the call that its playback does come back, and only a louder voice
  interrupts. Before anything has been counted as the assistant's own, the worst
  a room can do is assumed: as loud as what was played (`:echo_ratio_max`).
  """

  defstruct window_ms: 400,
            ratio_max: 1.0,
            margin: 2.0,
            reference: [],
            own: [],
            frames: 0,
            loudest: 0.0

  @typedoc "What one inbound frame is: the assistant's own audio, or the user's."
  @type verdict :: :own | :user
  @type t :: %__MODULE__{}

  @doc """
  A gate under `opts` (TURN-14 to TURN-16): the window the reference is kept
  for, the ratio assumed before anything is counted, and the bar over the
  estimate a frame has to clear.
  """
  @spec new(keyword()) :: t()
  def new(opts \\ []) do
    %__MODULE__{
      window_ms: Keyword.get(opts, :echo_window_ms, 400),
      ratio_max: Keyword.get(opts, :echo_ratio_max, 1.0),
      margin: Keyword.get(opts, :echo_margin, 2.0)
    }
  end

  @doc """
  Records one outbound frame — its level and when it was written — and forgets
  the ones older than the window (TURN-14).
  """
  @spec write(t(), integer(), float()) :: t()
  def write(%__MODULE__{} = echo, at, level) when is_number(level) do
    %{echo | reference: prune([{at, level} | echo.reference], echo, at)}
  end

  @doc """
  Judges one inbound frame (TURN-16, TURN-17) and returns the gate with what the
  judgement taught it (TURN-15).
  """
  @spec judge(t(), integer(), number()) :: {verdict(), t()}
  def judge(%__MODULE__{} = echo, at, level) when is_number(level) do
    echo = %{echo | reference: prune(echo.reference, echo, at), own: prune(echo.own, echo, at)}

    case loudest(echo.reference) do
      nil ->
        {:user, echo}

      played ->
        if level > echo.margin * estimate(echo, played) do
          {:user, echo}
        else
          {:own, count(echo, at, level, level / played)}
        end
    end
  end

  @doc """
  What this reply's gate came to (TURN-18): the estimate it is running with, how
  many inbound frames it counted as the assistant's own audio, and the loudest
  of them.
  """
  @spec summary(t()) :: %{estimate: float(), own_frames: non_neg_integer(), loudest: float()}
  def summary(%__MODULE__{} = echo) do
    played = loudest(echo.reference) || 0.0
    %{estimate: estimate(echo, played), own_frames: echo.frames, loudest: echo.loudest}
  end

  @doc """
  Forgets what this reply was counted with, keeping what the call has learnt
  about its room: the ratio lives on the frames in the window, which age out by
  themselves (TURN-15, TURN-18).
  """
  @spec reset(t()) :: t()
  def reset(%__MODULE__{} = echo), do: %{echo | frames: 0, loudest: 0.0}

  # A frame at digital silence is no evidence about the room — a microphone that
  # drops out for a frame says nothing about what a speaker gives back — so it is
  # counted as the assistant's own audio and teaches the estimate nothing.
  defp count(echo, at, level, ratio) do
    own = if level > 0.0, do: [{at, ratio} | echo.own], else: echo.own

    %{echo | own: own, frames: echo.frames + 1, loudest: max(echo.loudest, level)}
  end

  # The loudest level the reference holds: what an inbound frame's echo can be
  # at most, and the figure the estimate is read against.
  defp loudest([]), do: nil
  defp loudest(reference), do: reference |> Enum.map(&elem(&1, 1)) |> Enum.max()

  # TURN-15: the ratio an inbound frame had to the loudest frame of the
  # reference, over the frames counted as the assistant's own; with none counted
  # yet, the worst a room can do.
  defp estimate(%__MODULE__{own: []} = echo, played), do: echo.ratio_max * played

  # What has been counted can lower the bar and never raise it: a ratio above
  # `:echo_ratio_max` is a frame that was near the bar rather than the room's
  # answer, and letting it raise the bar would let the assistant talk itself out
  # of being interrupted.
  defp estimate(%__MODULE__{own: own} = echo, played) do
    measured = own |> Enum.map(&elem(&1, 1)) |> Enum.max()
    min(measured, echo.ratio_max) * played
  end

  # Newest first, so the entries past the window are the tail.
  defp prune(entries, %__MODULE__{window_ms: window}, at) do
    Enum.take_while(entries, fn {entry_at, _level} -> at - entry_at <= window end)
  end
end
