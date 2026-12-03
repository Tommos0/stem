defmodule VoiceAssistant.Tools.Elia do
  @moduledoc """
  Elia, as a tool: a sentence in, and Elia's own answer out (ELIA-1 to ELIA-11).

  Elia is the coding agent on this machine — it does work in a project folder and
  says what it did — and this tool is the only way a call reaches it. The text
  the model writes is posted to Elia's API as one plain-text request, and the
  reply's body is what the model is given: no chat, no call and no operation of
  Elia's ever reaches this side, so nothing here changes when Elia gains one
  (ELIA-3, ELIA-10). Asking the same tool again is how a caller learns how Elia
  is getting on, and how it answers what Elia is waiting for.

  It is the slow tool LAT-5's filler was written for and never had: Elia's turn
  is minutes where the clock answers at once, so it is asynchronous (ASYNC-1).
  Its call starts a background task the call owns, the model is told at once
  that Elia is on it, and Elia's reply is presented when the call is free; what
  bounds it is the call's task deadline, `:task_timeout_ms`, and not the turn's
  (ASYNC-14, TOOL-9). A request that fails is not retried: there is no second
  request, because Elia's turn carries on whether or not this side hears about
  it.

  What it can reach is Elia and nothing else — one route, one request, and no
  shell, no file and no jail of its own. What Elia then does is Elia's business,
  and the grant that offers this tool is what authorises it: `elia:operate` is
  the capability, and it is coarse (TOOL-1, TOOL-4, `specs/elia.md`).
  """

  @behaviour VoiceAssistant.Tools

  # Elia's own development server, which is where it runs on this machine.
  @default_url "http://localhost:7000/api/elia"

  @impl true
  def capability, do: "elia:operate"

  # ASYNC-1: Elia's turn outlasts any turn of a call, so its call runs in the
  # background and its reply is presented when it comes.
  @impl true
  def async?, do: true

  @impl true
  def schema do
    %{
      "type" => "function",
      "function" => %{
        "name" => "ask_elia",
        "description" =>
          "Ask Elia, the coding agent on this machine, to do something or to say " <>
            "how it is getting on. Elia works in the background: this answers at once " <>
            "that Elia is on it, and Elia's answer comes later as a background " <>
            "result. Say what you want " <>
            "in plain language, the way you would say it out loud. Ask again with " <>
            "the same tool to hear how a task is going, and to answer Elia when " <>
            "it is waiting for you.",
        "parameters" => %{
          "type" => "object",
          "properties" => %{
            "text" => %{
              "type" => "string",
              "description" => "What to tell Elia."
            }
          },
          "required" => ["text"],
          "additionalProperties" => false
        }
      }
    }
  end

  @impl true
  def run(arguments, settings) do
    case text(arguments) do
      "" -> {:error, :no_text}
      text -> post(text, settings)
    end
  end

  defp text(arguments) do
    case Map.get(arguments, "text") do
      text when is_binary(text) -> String.trim(text)
      _none -> ""
    end
  end

  # One request, and no second one (ELIA-3): `retry: false`, since Elia's own
  # turn carries on regardless and a retry would spend the deadline twice.
  #
  # No proxy, as for a stage that reaches a service on this machine (PIPER-7):
  # the environment's proxy is not what reaches Elia, and an install behind one
  # would otherwise fail to see a service beside it.
  defp post(text, settings) do
    request =
      [
        url: url(settings),
        body: text,
        headers: [{"content-type", "text/plain"}, {"x-elia-token", token(settings)}],
        decode_body: false,
        retry: false
      ]
      |> put_plug(settings)

    case Req.post(request) do
      {:ok, %{status: 200, body: body}} -> {:ok, body}
      {:ok, %{status: 401}} -> {:error, :token_refused}
      {:ok, %{status: 409}} -> {:error, :still_working}
      {:ok, %{status: 422}} -> {:error, :nothing_to_say}
      {:ok, %{status: status}} -> {:error, {:elia, status}}
      {:error, reason} -> {:error, {:unreachable, reason}}
    end
  end

  # ELIA-11: the client is configuration, so a test offers an in-process `Plug`
  # in Elia's place and no test reaches the network (HARNESS-5).
  defp put_plug(request, settings) do
    case Keyword.get(settings, :plug) do
      nil -> request
      plug -> Keyword.put(request, :plug, plug)
    end
  end

  defp url(settings) do
    case Keyword.get(settings, :elia_url) do
      url when is_binary(url) and url != "" -> url
      _none -> @default_url
    end
  end

  # ELIA-5: the token comes from configuration, which reads it from the
  # environment — never from this repo.
  defp token(settings) do
    case Keyword.get(settings, :elia_token) do
      token when is_binary(token) -> token
      _none -> ""
    end
  end
end
