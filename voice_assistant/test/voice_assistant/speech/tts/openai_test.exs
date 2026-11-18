defmodule VoiceAssistant.Speech.TTS.OpenAITest do
  use ExUnit.Case, async: true

  alias VoiceAssistant.Speech.TTS.OpenAI

  test "sends the reply text and returns the audio bytes" do
    parent = self()

    plug = fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn, length: 1_000_000)
      send(parent, {:json, body})

      conn
      |> Plug.Conn.put_resp_content_type("audio/mpeg")
      |> Plug.Conn.send_resp(200, <<"MP3BYTES">>)
    end

    assert {:ok, "MP3BYTES"} =
             OpenAI.synthesize("Hello there", api_key: "test-key", plug: plug)

    assert_receive {:json, body}
    payload = Jason.decode!(body)
    assert payload["input"] == "Hello there"
    assert payload["voice"] == "alloy"
    assert payload["model"] == "gpt-4o-mini-tts"
    assert payload["response_format"] == "mp3"
  end

  test "reports provider HTTP errors" do
    plug = fn conn -> Plug.Conn.send_resp(conn, 400, ~s({"error":"bad voice"})) end

    assert {:error, {:http_error, 400, _body}} =
             OpenAI.synthesize("hi", api_key: "key", plug: plug)
  end
end
