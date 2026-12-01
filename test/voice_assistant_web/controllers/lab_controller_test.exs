defmodule VoiceAssistantWeb.LabControllerTest do
  use VoiceAssistantWeb.ConnCase

  alias VoiceAssistant.Lab

  # LAB-2, LAB-10: every page is a route the browser answers, and its socket is
  # the page's own.
  test "every lab page has a route and a socket (LAB-2, LAB-10)", %{conn: conn} do
    for page <- Lab.pages() do
      body = conn |> get(page.route) |> html_response(200)

      assert body =~ page.name
      assert body =~ ~s(data-page="#{page.id}")
      assert body =~ ~s(data-input="#{page.input}")
      assert body =~ ~s(data-socket="#{page.socket}")
    end
  end

  # LAB-3: a page whose first stage is detection takes a microphone and a page
  # that starts at the model or the voice takes a text box.
  test "a page's input is the page's (LAB-3)", %{conn: conn} do
    for page <- Lab.pages() do
      body = conn |> get(page.route) |> html_response(200)

      if page.input == :microphone do
        assert body =~ ~s(id="lab-mic")
        refute body =~ ~s(id="lab-text")
      else
        assert body =~ ~s(id="lab-text")
        refute body =~ ~s(id="lab-mic")
      end
    end
  end

  # LAB-4, LAB-5: what a page shows is its own stages' products — the audio
  # player only on a page that runs synthesis, and the panes are the page's.
  test "a page carries the audio player only when it runs synthesis (LAB-4, LAB-5)", %{conn: conn} do
    for page <- Lab.pages() do
      body = conn |> get(page.route) |> html_response(200)

      assert body =~ ~s(data-shows="#{Enum.join(page.shows, ",")}")

      if :audio in page.shows do
        assert body =~ ~s(id="lab-audio")
      else
        refute body =~ ~s(id="lab-audio")
      end
    end
  end

  # LAB-12, LAB-13, LAB-18: the pages that ask for it carry the pane their
  # captures are shown in — the audio speech to text was given — and a page that
  # asks for none has no such pane.
  test "only the recording page carries the capture pane (LAB-12, LAB-13)", %{conn: conn} do
    for page <- Lab.pages() do
      body = conn |> get(page.route) |> html_response(200)

      if page.capture do
        assert :stt in page.stages
        assert page.input == :microphone
        assert :capture in page.shows
        assert body =~ ~s(id="lab-captures")
      else
        refute :capture in page.shows
        refute body =~ ~s(id="lab-captures")
      end
    end
  end

  # LAB-21, LAB-22, LAB-23: only the trace page carries the panes its trace is
  # drawn in — the timeline's lanes, the rows and the raw input — and the numbers
  # it draws them with, which are configuration's and handed to the client rather
  # than written into it (LAB-24, LAB-26).
  test "only the trace page carries the trace's panes (LAB-21, LAB-22, LAB-23)", %{conn: conn} do
    body = conn |> get("/lab/trace") |> html_response(200)

    assert body =~ ~s(id="lab-trace")
    assert body =~ ~s(id="lab-trace-lanes")
    assert body =~ ~s(id="lab-trace-rows")
    assert body =~ ~s(id="lab-trace-raw")
    assert body =~ ~s(id="lab-trace-hold")
    assert body =~ ~s(id="lab-trace-follow")
    assert body =~ ~s(id="lab-trace-clear")
    assert body =~ ~s(id="lab-trace-save")

    voice = :voice_assistant |> Application.get_env(:voice, [])
    vad = Keyword.get(voice, :vad, [])

    assert body =~ ~s(data-samples="#{Keyword.get(voice, :trace_samples, 500)}")
    assert body =~ ~s(data-sample-ms="#{Keyword.get(voice, :trace_sample_ms, 100)}")
    assert body =~ ~s(data-speech-threshold="#{Keyword.get(vad, :speech_threshold, 0.045)}")
    assert body =~ ~s(data-end-threshold="#{Keyword.get(vad, :end_threshold, 0.02)}")

    for page <- Lab.pages(), page.id != "trace" do
      other = conn |> get(page.route) |> html_response(200)
      refute other =~ ~s(id="lab-trace")
    end
  end

  # LAB-7, LAB-9: a page carries a picker per stage it runs that configuration
  # offers a vendor for, with the vendors, their models and — for synthesis —
  # their voices, and it is the client that sends the choice at a start (LAB-7).
  test "a page carries a picker per stage it offers a vendor for (LAB-7, LAB-9)", %{conn: conn} do
    for page <- Lab.pages() do
      body = conn |> get(page.route) |> html_response(200)

      for stage <- page.stages, Lab.pickable(stage) != [] do
        assert body =~ ~s(id="lab-picker-#{stage}")
        assert body =~ ~s(id="lab-vendor-#{stage}")
        assert body =~ ~s(id="lab-model-#{stage}")

        for vendor <- Lab.pickable(stage) do
          assert body =~ vendor.name

          for model <- vendor.models do
            assert body =~ model
          end

          for voice <- vendor.voices do
            assert body =~ voice
          end
        end
      end

      # no picker for a stage the page does not run
      for stage <- [:stt, :llm, :tts] -- page.stages do
        refute body =~ ~s(id="lab-picker-#{stage}")
      end
    end
  end

  # LAB-32: a picker carries every vendor's models and — for synthesis — its
  # voices, which is what the page offers when its vendor changes (LAB-33): the
  # choices are the server's, so the client invents none of them.
  test "a picker carries each vendor's models and voices (LAB-32)", %{conn: conn} do
    pickers =
      for page <- Lab.pages(),
          stage <- page.stages,
          vendors = Lab.pickable(stage),
          vendors != [] do
        {page, stage, vendors}
      end

    assert pickers != []

    for {page, stage, vendors} <- pickers do
      body = conn |> get(page.route) |> html_response(200)

      carried =
        body
        |> LazyHTML.from_document()
        |> LazyHTML.query("#lab-picker-#{stage}")
        |> LazyHTML.attribute("data-vendors")
        |> List.first()

      offered = Jason.decode!(carried)
      assert Enum.map(offered, & &1["name"]) == Enum.map(vendors, & &1.name)

      for vendor <- vendors do
        entry = Enum.find(offered, &(&1["name"] == vendor.name))
        assert entry["models"] == vendor.models
        assert entry["voices"] == vendor.voices
      end
    end
  end

  # LAB-6, LOG-6: a page carries the call's log, and its length is
  # configuration, handed to the client.
  test "a page carries the log pane, of the length configuration sets (LAB-6, LOG-6)", %{
    conn: conn
  } do
    lines =
      :voice_assistant |> Application.get_env(:voice, []) |> Keyword.get(:call_log_lines, 500)

    body = conn |> get("/lab/stt") |> html_response(200)

    assert body =~ ~s(id="lab-log")
    assert body =~ ~s(data-lines="#{lines}")
  end

  # LAB-10: a route that is not a page is not a page.
  test "a route that is not a page is not found (LAB-10)", %{conn: conn} do
    assert conn |> get("/lab/nowhere") |> response(404) =~ "no such lab page"
  end

  # LAB-2, LAB-12: every page, the recording page among them, is reachable from
  # the call page.
  test "the call page links to every lab page (LAB-2)", %{conn: conn} do
    body = conn |> get(~p"/") |> html_response(200)

    for page <- Lab.pages() do
      assert body =~ ~s(href="#{page.route}")
      assert body =~ page.name
    end
  end
end
