defmodule VoiceAssistant.Audio do
  @moduledoc """
  PCM16 little-endian mono helpers (XPORT-2).

  The one format the call path knows: signed 16-bit samples, one channel, at
  `:sample_rate` (16 kHz). Nothing here decodes or encodes a container.
  """

  @doc "The root-mean-square level of a frame, 0.0 to 1.0."
  @spec rms(binary()) :: float()
  def rms(frame) when is_binary(frame) do
    case byte_size(frame) do
      0 ->
        0.0

      bytes ->
        sum =
          for <<sample::signed-little-16 <- frame>>, reduce: 0 do
            acc -> acc + sample * sample
          end

        :math.sqrt(sum / (bytes / 2)) / 32_768
    end
  end

  @doc "How many bytes one frame of `ms` holds."
  def frame_bytes(sample_rate, ms), do: div(sample_rate * ms, 1000) * 2

  @doc "Cuts PCM into frames of `ms`, the last one short."
  def frames(pcm, sample_rate, ms) do
    pcm
    |> :binary.bin_to_list()
    |> Enum.chunk_every(frame_bytes(sample_rate, ms))
    |> Enum.map(&:binary.list_to_bin/1)
  end
end
