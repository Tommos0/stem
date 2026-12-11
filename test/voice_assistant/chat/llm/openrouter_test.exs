defmodule VoiceAssistant.Chat.LLM.OpenRouterTest do
  # OpenRouter's chat completions against an in-process `Plug` (PROV-8,
  # HARNESS-6): the request the provider builds and the streamed answer it
  # parses, with no network and no key.
  #
  # Not async: one test puts the proxy the environment names into the
  # application's own configuration (PROV-10), which another test would read.
  use ExUnit.Case, async: false

  alias VoiceAssistant.Chat.LLM
  alias VoiceAssistant.Chat.LLM.OpenRouter

  @url "https://openrouter.ai/api/v1"
  @model "openai/gpt-4o-mini"
  @messages [
    %{"role" => "system", "content" => "be brief"},
    %{"role" => "user", "content" => "what is the weather?"}
  ]
  @tools [%{"type" => "function", "function" => %{"name" => "get_weather"}}]

  setup do
    original = Application.get_env(:voice_assistant, :req_options)

    on_exit(fn ->
      if original,
        do: Application.put_env(:voice_assistant, :req_options, original),
        else: Application.delete_env(:voice_assistant, :req_options)
    end)

    %{tag: make_ref()}
  end

  test "the request is a streamed chat completion with the model, the context and the key (PROV-4, PROV-8)",
       %{tag: tag} do
    messages = @messages

    open(tag, plug: plug(200, "data: [DONE]\n\n"), tools: @tools)

    assert_receive {^tag, {:done, :stop}}, 500

    assert_receive {:request, conn, body}, 500
    assert conn.method == "POST"
    assert conn.request_path == "/api/v1/chat/completions"
    assert {"authorization", "Bearer secret"} in conn.req_headers
    assert {"content-type", "application/json"} in conn.req_headers

    assert %{
             "model" => @model,
             "messages" => ^messages,
             "stream" => true,
             "tools" => @tools
           } = Jason.decode!(body)
  end

  test "the reply is read out of the streamed body as it arrives (PROV-4, PROV-8)", %{tag: tag} do
    body = "data: " <> chunk("Hello") <> "\n\ndata: " <> chunk(" world") <> "\n\ndata: [DONE]\n\n"

    open(tag, plug: stream_plug(pieces(body, 13)))

    assert_receive {^tag, {:delta, "Hello"}}, 500
    assert_receive {^tag, {:delta, " world"}}, 500
    assert_receive {^tag, {:done, :stop}}, 500
  end

  # PROV-16: what the model reasoned before it answered is a delta's own field,
  # and it is an event of its own — beside the reply's pieces and never among
  # them, since nothing of it is spoken.
  test "a delta's reasoning is emitted beside the reply (PROV-16)", %{tag: tag} do
    body =
      "data: " <>
        reasoning_chunk("the tower is 330 m") <>
        "\n\ndata: " <> chunk("330 m.") <> "\n\ndata: [DONE]\n\n"

    open(tag, plug: stream_plug(pieces(body, 11)))

    assert_receive {^tag, {:reasoning, "the tower is 330 m"}}, 500
    assert_receive {^tag, {:delta, "330 m."}}, 500
    assert_receive {^tag, {:done, :stop}}, 500
  end

  # PROV-16: a model that thinks silently is a stream with no reasoning in it, and
  # the stage emits none rather than an empty piece.
  test "a stream with no reasoning emits none (PROV-16)", %{tag: tag} do
    body = "data: " <> chunk("Hello") <> "\n\ndata: [DONE]\n\n"

    open(tag, plug: stream_plug(pieces(body, 7)))

    assert_receive {^tag, {:delta, "Hello"}}, 500
    assert_receive {^tag, {:done, :stop}}, 500
    refute_received {^tag, {:reasoning, _}}
  end

  test "a recorded stream parses into the same events however it is chunked (HARNESS-7)",
       %{tag: tag} do
    body = File.read!("test/voice_assistant/chat/llm/openrouter_stream.sse")

    open(tag, plug: stream_plug(pieces(body, 7)))

    assert_receive {^tag, {:delta, "Hello"}}, 500
    assert_receive {^tag, {:delta, " there"}}, 500

    assert_receive {^tag,
                    {:tool_call, %{id: "call_abc123", name: "get_weather", arguments: arguments}}},
                   500

    # The arguments are the vendor's own JSON string: parsing them is the
    # pipeline's, and this provider never guesses a schema.
    assert Jason.decode!(arguments) == %{"location" => "Paris"}
    assert_receive {^tag, {:done, :tool_calls}}, 500
  end

  test "a missing key fails the stage with a message naming it, not a raise (PROV-7)",
       %{tag: tag} do
    assert {:error, message} =
             LLM.open(OpenRouter, self(), tag, @messages, settings(api_key: nil))

    assert message =~ ":llm"
    assert message =~ "no key"
  end

  test "an HTTP error is an error, not a reply (PROV-9)", %{tag: tag} do
    open(tag, plug: plug(500, ~s({"error":"boom"})))

    assert_receive {^tag, {:error, {:llm, {:status, 500}}}}, 500
  end

  test "a payload that is not a chat completion is an error (PROV-9)", %{tag: tag} do
    open(tag, plug: plug(200, ~s(data: {"words": []}\n\ndata: [DONE]\n\n)))

    assert_receive {^tag, {:error, {:llm, {:unexpected, %{"words" => []}}}}}, 500
  end

  test "a body that is not the stream at all is an error and never a crash (PROV-9)",
       %{tag: tag} do
    open(tag, plug: plug(200, "<html>not found</html>"))

    assert_receive {^tag, {:error, {:llm, {:unexpected_line, "<html>not found</html>"}}}}, 500
  end

  test "the request goes through the proxy the environment names (PROV-10)" do
    Application.put_env(:voice_assistant, :req_options,
      finch: [conn_opts: [proxy: {:http, "127.0.0.1", 34128, []}]]
    )

    options = OpenRouter.request_options(@messages, settings([]))

    assert options[:finch] == [conn_opts: [proxy: {:http, "127.0.0.1", 34128, []}]]
    assert options[:url] == @url <> "/chat/completions"
    assert options[:auth] == {:bearer, "secret"}
    assert options[:into] == :self
  end

  ## the provider's own settings, and the stage opened with them

  defp settings(extra) do
    Keyword.merge([url: @url, model: @model, api_key: "secret"], extra)
  end

  defp open(tag, extra) do
    {:ok, stream} = LLM.open(OpenRouter, self(), tag, @messages, settings(extra))
    on_exit(fn -> LLM.stop(stream) end)
    stream
  end

  ## the vendor's answer, as a stream of chunks

  defp chunk(content) do
    Jason.encode!(%{
      "id" => "gen-1",
      "object" => "chat.completion.chunk",
      "model" => @model,
      "choices" => [%{"index" => 0, "delta" => %{"content" => content}, "finish_reason" => nil}]
    })
  end

  # A delta carrying the model's reasoning rather than the reply it gives
  # (PROV-16): the vendor's own `reasoning` field, which is not content.
  defp reasoning_chunk(reasoning) do
    Jason.encode!(%{
      "id" => "gen-1",
      "object" => "chat.completion.chunk",
      "model" => @model,
      "choices" => [
        %{"index" => 0, "delta" => %{"reasoning" => reasoning}, "finish_reason" => nil}
      ]
    })
  end

  defp pieces(<<>>, _size), do: []
  defp pieces(body, size) when byte_size(body) <= size, do: [body]

  defp pieces(body, size) do
    <<part::binary-size(size), rest::binary>> = body
    [part | pieces(rest, size)]
  end

  # The plug the request runs through: it hands the test what the provider
  # built, and answers with what the test asked for. It runs in the request's
  # own process, so the test's pid is captured here and not read as `self()`.
  defp plug(status, body) do
    test = self()

    fn conn ->
      {:ok, request_body, conn} = Plug.Conn.read_body(conn)
      send(test, {:request, conn, request_body})

      conn
      |> Plug.Conn.put_resp_content_type("application/json")
      |> Plug.Conn.send_resp(status, body)
    end
  end

  # An answer that arrives in pieces, as a vendor's streamed one does: each
  # piece is its own chunk, so a line can be split across two of them.
  defp stream_plug(chunks) do
    test = self()

    fn conn ->
      {:ok, request_body, conn} = Plug.Conn.read_body(conn)
      send(test, {:request, conn, request_body})

      conn =
        conn
        |> Plug.Conn.put_resp_content_type("text/event-stream")
        |> Plug.Conn.send_chunked(200)

      Enum.reduce(chunks, conn, fn chunk, conn ->
        {:ok, conn} = Plug.Conn.chunk(conn, chunk)
        conn
      end)
    end
  end
end
