defmodule VoiceAssistant.EchoTest do
  use ExUnit.Case, async: true

  alias VoiceAssistant.Echo

  # TURN-15: nothing has been counted as the assistant's own audio yet, so the
  # estimate is the worst a room can do — as loud as what was played — and a
  # frame has to clear `:echo_margin` times that to be the user's.
  test "with nothing counted the estimate is as loud as the playout (TURN-15)" do
    echo = Echo.new() |> Echo.write(0, 0.2)

    assert {:own, counted} = Echo.judge(echo, 20, 0.2)
    assert %{estimate: 0.2, own_frames: 1, loudest: 0.2} = Echo.summary(counted)

    # Twice the estimate is the bar: at it the frame is the assistant's own, and
    # above it the frame is the user's (TURN-16).
    assert {:own, _} = Echo.judge(echo, 20, 0.4)
    assert {:user, _} = Echo.judge(echo, 20, 0.41)
  end

  # TURN-15: what comes back is what teaches the call how loud its playout is at
  # the microphone, so a page whose echo cancellation runs ends with a bar a
  # normal voice clears.
  test "what comes back lowers the estimate (TURN-15)" do
    echo = Enum.reduce(0..4, Echo.new(), fn n, echo -> Echo.write(echo, n * 20, 0.2) end)

    counted =
      Enum.reduce(0..4, echo, fn n, echo ->
        # A tenth of what is playing: the echo a cancelling browser leaves.
        assert {:own, echo} = Echo.judge(echo, n * 20 + 20, 0.02)
        echo
      end)

    assert %{estimate: 0.02} = Echo.summary(counted)
    assert {:user, _} = Echo.judge(counted, 200, 0.05)
  end

  # TURN-15: and what has been counted can only lower the bar. A frame near the
  # bar is not the room's answer, and if it could raise the bar the assistant
  # would talk itself out of being interrupted.
  test "a frame near the bar does not raise the estimate (TURN-15)" do
    echo = Echo.new() |> Echo.write(0, 0.2)

    # Half the played level, at a ratio of 1.5: above the worst case a room can
    # do, so the estimate stays where it was.
    assert {:own, counted} = Echo.judge(echo, 20, 0.3)
    assert %{estimate: 0.2} = Echo.summary(counted)
  end

  # TURN-15: a frame of digital silence is no evidence about the room — a
  # microphone that drops out for a frame says nothing about what a speaker
  # gives back — so it teaches the estimate nothing.
  test "a frame of digital silence is no evidence about the room (TURN-15)" do
    echo = Echo.new() |> Echo.write(0, 0.2)

    assert {:own, counted} = Echo.judge(echo, 20, 0.0)
    summary = Echo.summary(counted)

    assert summary.estimate == 0.2
    assert summary.own_frames == 1
    assert summary.loudest == 0.0
  end

  # TURN-14: the reference is only what was written inside the window, so a call
  # that has not played anything for `:echo_window_ms` has nothing to protect.
  test "the reference is only as long as the window (TURN-14)" do
    echo = Echo.new(window_ms: 400) |> Echo.write(0, 0.2)

    assert {:user, judged} = Echo.judge(echo, 401, 0.05)
    summary = Echo.summary(judged)

    assert summary.own_frames == 0
    assert summary.estimate == 0.0
  end
end
