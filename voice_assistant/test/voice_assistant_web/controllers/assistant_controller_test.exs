defmodule VoiceAssistantWeb.AssistantControllerTest do
  use VoiceAssistantWeb.ConnCase, async: false

  alias VoiceAssistant.Fakes

  setup do
    previous =
      for stage <- [:stt, :llm, :tts], into: %{} do
        {stage, Application.get_env(:voice_assistant, stage)}
      end

    Application.put_env(:voice_assistant, :stt, provider: Fakes.STT, text: "transcribed question")
    Application.put_env(:voice_assistant, :llm, provider: Fakes.LLM, text: "the answer")
    Application.put_env(:voice_assistant, :tts, provider: Fakes.TTS)

    path =
      Path.join(System.tmp_dir!(), "voice_assistant_#{System.unique_integer([:positive])}.webm")

    File.write!(path, "fake audio bytes")

    on_exit(fn ->
      for {stage, value} <- previous, do: Application.put_env(:voice_assistant, stage, value)
      File.rm(path)
    end)

    upload = %Plug.Upload{path: path, filename: "turn.webm", content_type: "audio/webm"}

    {:ok, upload: upload}
  end

  test "returns the spoken reply with the transcript in headers", %{conn: conn, upload: upload} do
    conn = post(conn, "/api/round", %{"audio" => upload, "history" => "[]"})

    assert response(conn, 200) == "fake-mp3-audio"

    assert [content_type] = get_resp_header(conn, "content-type")
    assert content_type =~ "audio/mpeg"

    assert get_resp_header(conn, "x-transcript") == [URI.encode("transcribed question")]
    assert get_resp_header(conn, "x-reply") == [URI.encode("the answer")]
  end

  test "sends the conversation history to the LLM", %{conn: conn, upload: upload} do
    history =
      Jason.encode!([
        %{"role" => "user", "content" => "earlier question"},
        %{"role" => "assistant", "content" => "earlier answer"}
      ])

    conn = post(conn, "/api/round", %{"audio" => upload, "history" => history})
    assert response(conn, 200)

    assert_received {:llm_call, messages, _opts}
    contents = Enum.map(messages, & &1["content"])
    assert "earlier question" in contents
    assert "earlier answer" in contents
    assert List.last(contents) == "transcribed question"
  end

  test "rejects a request without audio", %{conn: conn} do
    conn = post(conn, "/api/round", %{})
    assert json_response(conn, 400)["error"] =~ "audio"
  end

  test "rejects invalid history", %{conn: conn, upload: upload} do
    conn = post(conn, "/api/round", %{"audio" => upload, "history" => "{not json"})
    assert json_response(conn, 400)["error"] =~ "history"
  end
end
