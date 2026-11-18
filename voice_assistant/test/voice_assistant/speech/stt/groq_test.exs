defmodule VoiceAssistant.Speech.STT.GroqTest do
  use ExUnit.Case, async: false

  alias VoiceAssistant.Speech.STT.Groq

  test "uploads the audio and returns the cleaned transcript" do
    parent = self()

    plug = fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn, length: 1_000_000)
      send(parent, {:multipart, body})

      conn
      |> Plug.Conn.put_resp_content_type("application/json")
      |> Plug.Conn.send_resp(200, ~s({"text":"  hello world  "}))
    end

    assert {:ok, "hello world"} =
             Groq.transcribe(<<"AUDIOBYTES">>, api_key: "test-key", plug: plug)

    assert_receive {:multipart, body}
    assert body =~ "AUDIOBYTES"
    assert body =~ ~s(name="file")
    assert body =~ ~s(filename="audio.webm")
    assert body =~ "whisper-large-v3-turbo"
  end

  test "reports a missing API key" do
    previous = Application.get_env(:voice_assistant, :groq_api_key)
    Application.put_env(:voice_assistant, :groq_api_key, nil)
    on_exit(fn -> Application.put_env(:voice_assistant, :groq_api_key, previous) end)

    assert {:error, {:missing_api_key, "GROQ_API_KEY"}} = Groq.transcribe("audio")
  end

  test "reports provider HTTP errors" do
    plug = fn conn -> Plug.Conn.send_resp(conn, 401, ~s({"error":"unauthorized"})) end

    assert {:error, {:http_error, 401, _body}} =
             Groq.transcribe("audio", api_key: "bad-key", plug: plug)
  end
end
