defmodule VoiceAssistant.Chat.LLM.OpenRouterTest do
  use ExUnit.Case, async: true

  alias VoiceAssistant.Chat.LLM.OpenRouter

  test "sends the conversation and returns the reply text" do
    parent = self()

    plug = fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn, length: 1_000_000)
      send(parent, {:json, body})

      response = %{
        choices: [%{message: %{role: "assistant", content: "  Hi there!  "}}]
      }

      conn
      |> Plug.Conn.put_resp_content_type("application/json")
      |> Plug.Conn.send_resp(200, Jason.encode!(response))
    end

    messages = [
      %{"role" => "system", "content" => "Be brief."},
      %{"role" => "user", "content" => "Hi"}
    ]

    assert {:ok, "Hi there!"} =
             OpenRouter.reply(messages, api_key: "test-key", plug: plug)

    assert_receive {:json, body}
    payload = Jason.decode!(body)
    assert payload["model"] == "openai/gpt-4o-mini"
    assert payload["messages"] == messages
  end

  test "reports provider HTTP errors" do
    plug = fn conn -> Plug.Conn.send_resp(conn, 429, ~s({"error":"rate limited"})) end

    assert {:error, {:http_error, 429, _body}} =
             OpenRouter.reply([%{"role" => "user", "content" => "hi"}],
               api_key: "key",
               plug: plug
             )
  end

  test "reports an unexpected successful payload" do
    plug = fn conn ->
      conn
      |> Plug.Conn.put_resp_content_type("application/json")
      |> Plug.Conn.send_resp(200, ~s({"nope":true}))
    end

    assert {:error, {:unexpected_response, _}} =
             OpenRouter.reply([%{"role" => "user", "content" => "hi"}],
               api_key: "key",
               plug: plug
             )
  end
end
