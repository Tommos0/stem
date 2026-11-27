defmodule VoiceAssistantWeb.LabController do
  @moduledoc """
  A lab page (LAB-2, LAB-3, LAB-5, LAB-10).

  The page is looked up by the route's own segment, so a route that is not a
  page is not found, and the page itself is handed to the template: what the
  page takes its input from (LAB-3) and what it shows (LAB-5) are the page's
  facts and not the template's. What it lets you choose is what `:lab`
  configuration offers its stages (LAB-7). The numbers the trace page draws with
  are configuration's too, so they are handed to the client rather than written
  into it (LAB-23, LAB-24, LAB-26).
  """

  use VoiceAssistantWeb, :controller

  alias VoiceAssistant.{Lab, Providers}

  def show(conn, %{"page" => id}) do
    case Lab.page(id) do
      nil ->
        conn |> put_status(:not_found) |> text("no such lab page")

      page ->
        render(conn, :show,
          page: page,
          pickers: pickers(page),
          call_log_lines: log_lines(),
          trace: trace()
        )
    end
  end

  # The pickers a page carries (LAB-7): for each stage it runs that
  # configuration offers a vendor for, the vendors and their models — and the
  # voices, for synthesis — with the stage's own configured provider and model
  # preselected. A stage with no entry offers no picker and the call uses the
  # stage's configured provider (PROV-6).
  defp pickers(page) do
    for stage <- page.stages, vendors = Lab.pickable(stage), vendors != [] do
      vendor = selected(vendors, Providers.provider(stage))
      settings = Providers.settings(stage)

      %{
        stage: stage,
        vendors: vendors,
        vendor: vendor.name,
        models: vendor.models,
        model: pick(vendor.models, settings[:model]),
        voices: vendor.voices,
        voice: pick(vendor.voices, settings[:voice])
      }
    end
  end

  # The vendor a stage is configured to use, when configuration offers it.
  defp selected(vendors, provider),
    do: Enum.find(vendors, &(&1.provider == provider)) || hd(vendors)

  defp pick(offered, wanted) do
    if is_binary(wanted) and wanted in offered, do: wanted, else: List.first(offered)
  end

  # The page keeps the call's log to this many lines (LOG-6), as the call page
  # does; the number is configuration, so it is handed to the client rather than
  # written into it.
  defp log_lines, do: Keyword.get(voice(), :call_log_lines, 500)

  # The trace's own numbers (LAB-23, LAB-24, LAB-26): how many level samples the
  # page keeps, how much audio one of them covers, and the two thresholds the
  # detector's onset and end are decided against — the meter is drawn against
  # the numbers the call actually ran with, not against numbers of the client's.
  defp trace do
    vad = Keyword.get(voice(), :vad, [])

    %{
      samples: Keyword.get(voice(), :trace_samples, 500),
      sample_ms: Keyword.get(voice(), :trace_sample_ms, 100),
      speech_threshold: Keyword.get(vad, :speech_threshold, 0.045),
      end_threshold: Keyword.get(vad, :end_threshold, 0.02)
    }
  end

  defp voice, do: :voice_assistant |> Application.get_env(:voice, [])
end
