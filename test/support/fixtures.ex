defmodule VoiceAssistant.Fixtures do
  @moduledoc """
  The checked-in audio cases (HARNESS-1): one directory per case, holding the
  clip and a `case.json` saying what the stages must yield for it.

  A clip is raw PCM16, mono, 16 kHz, little-endian — the transport's own format
  (`XPORT-2`) — so nothing has to decode it and a fixture can be sliced into
  frames exactly as a socket would.
  """

  @fixtures Path.expand("../fixtures", __DIR__)

  @type t :: %{name: String.t(), audio: binary(), sample_rate: pos_integer(), expected: map()}

  @doc "Every case's name, sorted."
  def names do
    @fixtures
    |> File.ls!()
    # A case is a directory with a `case.json`: `orchestrator/` holds the
    # decisions the fake model answers with, and is not one.
    |> Enum.filter(&File.exists?(Path.join([@fixtures, &1, "case.json"])))
    |> Enum.sort()
  end

  @doc "One case, with its clip read and its expectations decoded."
  @spec load(String.t()) :: t()
  def load(name) do
    dir = Path.join(@fixtures, name)

    %{"audio" => file, "sample_rate" => rate, "expected" => expected} =
      dir |> Path.join("case.json") |> File.read!() |> Jason.decode!()

    %{
      name: name,
      audio: File.read!(Path.join(dir, file)),
      sample_rate: rate,
      expected: expected
    }
  end

  @doc "One case, cut into frames of `ms` as the transport would send them."
  def frames(%{audio: audio, sample_rate: rate}, ms \\ 20) do
    bytes = div(rate * ms, 1000) * 2

    audio
    |> :binary.bin_to_list()
    |> Enum.chunk_every(bytes)
    |> Enum.map(&:binary.list_to_bin/1)
  end
end
