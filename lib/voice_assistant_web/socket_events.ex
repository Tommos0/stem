defmodule VoiceAssistantWeb.SocketEvents do
  @moduledoc """
  The call's events, as the JSON a page is sent (XPORT-4).

  The control channel is the same on the call page and on a lab page, so the
  shape of an event is written once, here, and both sockets write it
  (`CallSocket`, `LabSocket`). A page that understands one understands the
  other.
  """

  @doc """
  A control message, as the text frame the transport sends.
  """
  @spec text(map()) :: {:text, String.t()}
  def text(event), do: {:text, Jason.encode!(event)}

  @doc """
  An error a page is told about, as a text frame (XPORT-4).

  A refusal is a message the page can show, never a socket that closes on it:
  a call that could not start leaves the page able to try again.
  """
  @spec error(String.t()) :: {:text, String.t()}
  def error(reason) when is_binary(reason), do: text(%{type: "error", error: reason})

  @doc """
  A call's event, as the message a page receives (XPORT-4).
  """
  @spec encode(tuple()) :: map()
  def encode({:state, state}), do: %{type: "state", state: state}

  def encode({:partial, %{transcript: transcript}}),
    do: %{type: "partial", transcript: transcript}

  def encode({:final, %{transcript: transcript}}), do: %{type: "final", transcript: transcript}

  # The assistant's reply, a delta at a time (XPORT-4, LOG-7): the page appends
  # it to the conversation, where no log line goes.
  def encode({:reply, %{text: text}}), do: %{type: "reply", text: text}

  # The model's reasoning for the turn it is in, a piece at a time (XPORT-19,
  # VIEW-2): the page shows it in that turn's reasoning block and never in the
  # reply's text.
  def encode({:reasoning, %{text: text}}), do: %{type: "reasoning", text: text}

  def encode({:tool, %{name: name, arguments: arguments}}),
    do: %{type: "tool", name: name, arguments: arguments}

  # One request to the model, as the page is sent it (VIEW-13 to VIEW-16): every
  # message it carried, in the order it carried them, with the provider, the
  # model and the tools it offered, so the whole of what the model was asked with
  # is shown behind a button of its own. It is a message of its own and not a log
  # line, because a line is one line (LOG-2) and a request is its context. Read
  # with `Map.get` like a line is, so a request a socket is handed without one of
  # its fields is still a request the page is sent.
  def encode({:request, %{messages: messages} = request}) do
    %{
      type: "request",
      at: Map.get(request, :at),
      source: Map.get(request, :source),
      text: Map.get(request, :text),
      messages: messages,
      figures: Map.get(request, :figures, %{})
    }
  end

  def encode({:interrupted, %{reason: reason}}), do: %{type: "interrupted", reason: reason}
  def encode({:timing, first_audio_ms}), do: %{type: "timing", first_audio_ms: first_audio_ms}
  def encode({:call_end, reason}), do: %{type: "call_end", reason: to_string(reason)}

  # A line carries the source of its event and the figures it is about (LOG-8,
  # LOG-9) beside its time, its kind and its text. Read with `Map.get`, so that a
  # line a socket is handed without them is still a line the page is sent rather
  # than an encoder that raises on it.
  def encode({:log, %{at: at, kind: kind, text: text} = line}) do
    %{
      type: "log",
      at: at,
      source: Map.get(line, :source),
      kind: kind,
      text: text,
      figures: Map.get(line, :figures, %{})
    }
  end

  # The level of the inbound audio, one sample per `:trace_sample_ms` of it
  # (LAB-24), for the page that asked: a control message like any other, JSON and
  # never a binary frame, which only a page that runs synthesis is written
  # (LAB-4, LAB-25).
  def encode({:levels, %{samples: samples}}), do: %{type: "levels", samples: samples}

  # What the recording page hears again (LAB-13, LAB-15): the audio speech to
  # text was fed, as the bytes it was fed, in a control message. It is never an
  # audio frame, which only a page that runs synthesis is written (LAB-4). It
  # says which utterance it is, so a page can put it together with the requests
  # that utterance's stage made of it (LAB-30).
  def encode({:capture, %{audio: audio} = capture}) do
    %{
      type: "capture",
      utterance: Map.get(capture, :utterance),
      ms: Map.get(capture, :ms),
      peak: Map.get(capture, :peak),
      sample_rate: Map.get(capture, :sample_rate),
      truncated: Map.get(capture, :truncated, false),
      transcript: Map.get(capture, :transcript),
      audio: Base.encode64(audio)
    }
  end

  def encode({:error, reason}) when is_binary(reason), do: %{type: "error", error: reason}
  def encode({:error, reason}), do: %{type: "error", error: inspect(reason)}
  def encode(other), do: %{type: "event", event: inspect(other)}
end
