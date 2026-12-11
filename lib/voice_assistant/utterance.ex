defmodule VoiceAssistant.Utterance do
  @moduledoc """
  One utterance's reply: the model's stream, the clauses it is cut into, and
  the audio synthesis produces (PIPE-2, PIPE-3, PIPE-4, PIPE-6).

  A call starts one when the user stops speaking and hands it the turn's final
  transcript when the stage yields it. Everything the reply needs is a child of
  this process — the model's stream and synthesis's stream — and this process
  owns the audio it hands the socket. A barge-in, which terminates it, therefore
  closes both streams and stops the audio with it, rather than leaving a stage
  open to be read later (PIPE-6).

  The frames go to the socket at the rate a speaker plays them — one per frame
  interval, the stage having framed them already — so the call is `:speaking`
  for as long as the audio lasts, which is what a barge-in stopping it and the
  page's own playback both depend on (TURN-4, LAT-2). The first frame of a
  clause is written the moment it arrives, so pacing never delays the reply's
  first audio (LAT-1), and the clauses behind it are written while the model is
  still writing the rest of the reply (PIPE-4).

  A model that asks for a tool rather than answering does not end the turn: the
  tool the call offered runs — in a process of its own, under this one, with a
  deadline this process holds rather than waits on (TOOL-1, TOOL-3, TOOL-5) —
  and the reply goes on with its result in the next request (PIPE-9). A tool
  that runs in the background is not run here at all: the model is answered at
  once that it has started, and the call is told to start it under itself, so
  it outlives this turn (ASYNC-2, ASYNC-3).

  A reply told to be quiet drops the audio it holds and synthesizes nothing
  more, while the model's turn runs to its end (ASYNC-10).
  """

  use GenServer, restart: :temporary

  alias VoiceAssistant.{Chat.LLM, Pipeline, Speech.TTS, Tools}

  @doc """
  Starts an utterance under `supervisor`, answering with its pid and the
  reference the call knows the turn by.

  Options: `:call` (the pid to report to), `:transcript` (the final transcript,
  when it is already in hand), `:stages` (the stages the call runs — this
  process runs the `:llm` and `:tts` of them), `:llm` and `:tts` (each stage's
  settings, provider included), `:voice` (the call's voice settings),
  `:tool_settings` (the tools and the grant the call read when it started,
  TOOL-1, TOOL-2), `:say` (a line to speak with no model in it) and `:frame_ms`
  (the frame interval the audio is written at).
  """
  @spec start(Supervisor.supervisor(), keyword()) :: {:ok, pid(), reference()} | {:error, term()}
  def start(supervisor, opts) do
    ref = make_ref()

    case DynamicSupervisor.start_child(supervisor, {__MODULE__, Keyword.put(opts, :ref, ref)}) do
      {:ok, pid} -> {:ok, pid, ref}
      other -> other
    end
  end

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

  @doc """
  Hands the utterance its turn's final transcript, which is what starts the
  reply (PIPE-3, PIPE-9). A partial hypothesis is never handed over.

  `results` are the background results the call hands this turn, which its
  request carries in front of the transcript (ASYNC-7).
  """
  def ask(utterance, transcript, results \\ []),
    do: GenServer.cast(utterance, {:transcript, transcript, results})

  @doc """
  Points this reply's synthesis stage at another voice (VOICE-2).

  The clause in flight is the one before the switch and is not asked for again;
  the ones after it are spoken by the voice this names. A reply that has not
  opened its stage yet opens it with these settings.
  """
  @spec voice(pid(), keyword()) :: :ok
  def voice(utterance, settings), do: GenServer.cast(utterance, {:voice, settings})

  @doc """
  Silences this reply (ASYNC-10): the frames it holds are dropped, synthesis is
  stopped and nothing more of the reply is synthesized. The model's turn goes
  on — a tool it asked for still runs — and the reply's text is still written.
  """
  @spec quiet(pid()) :: :ok
  def quiet(utterance), do: GenServer.cast(utterance, :quiet)

  @impl true
  def init(opts) do
    Process.flag(:trap_exit, true)
    ref = Keyword.fetch!(opts, :ref)

    state = %{
      ref: ref,
      llm_tag: {ref, :llm},
      tts_tag: {ref, :tts},
      call: Keyword.fetch!(opts, :call),
      stages: Keyword.get(opts, :stages, [:llm, :tts]),
      transcript: Keyword.get(opts, :transcript),
      # What the session said before this turn: the call's own history, which
      # every turn of the call is asked with (SESS-10, CONV-7).
      history: Keyword.get(opts, :history, []),
      # The background results the call handed this turn (ASYNC-7).
      results: Keyword.get(opts, :results, []),
      quiet?: Keyword.get(opts, :quiet, false),
      say: Keyword.get(opts, :say),
      voice: Keyword.get(opts, :voice, []),
      llm_settings: Keyword.get(opts, :llm, []),
      tts_settings: Keyword.get(opts, :tts, []),
      frame_ms: Keyword.get(opts, :frame_ms, 20),
      playout_lead_ms: Keyword.get(opts, :playout_lead_ms, 60),
      tool_settings: Keyword.get(opts, :tool_settings, []),
      # The tools the call offered: the grant was read when the call started and
      # this is what it covered, so the offer is the same for every round of
      # every turn of the call (TOOL-2).
      tools: Tools.granted(Keyword.get(opts, :tool_settings, [])),
      messages: nil,
      tool_calls: [],
      tool: nil,
      llm: nil,
      tts: nil,
      failure: nil,
      text: "",
      spoken: "",
      tail: "",
      clauses: :queue.new(),
      speaking?: false,
      llm_done?: false,
      closed?: false,
      finished?: false,
      llm_at: nil,
      tts_at: nil,
      frames: :queue.new(),
      bytes: 0,
      playing?: false,
      next_at: nil
    }

    {:ok, state, {:continue, :reply}}
  end

  @impl true
  def handle_continue(:reply, state) do
    if state.say != nil or state.transcript != nil do
      reply(state, if(state.say != nil, do: :say, else: :reply))
    else
      {:noreply, state}
    end
  end

  @impl true
  def handle_cast({:transcript, _transcript, _results}, %{say: say} = state) when say != nil,
    do: {:noreply, state}

  def handle_cast({:transcript, transcript, results}, state),
    do: reply(%{state | transcript: transcript, results: state.results ++ results}, :reply)

  # VOICE-2: the stage a reply already has is given the new voice, and a stage it
  # has yet to open opens with it. Nothing else of the reply changes: it goes on
  # being cut into clauses and spoken.
  def handle_cast({:voice, settings}, state) do
    if state.tts, do: TTS.set_voice(state.tts, settings[:provider], settings)
    {:noreply, %{state | tts_settings: settings}}
  end

  # ASYNC-10: what is queued is dropped and synthesis is closed for good, so no
  # frame of this reply reaches the call any more.
  def handle_cast(:quiet, state) do
    stop_stream(state.tts, &TTS.stop/1)

    state = %{
      state
      | quiet?: true,
        tts: nil,
        frames: :queue.new(),
        clauses: :queue.new(),
        speaking?: false,
        playing?: false,
        next_at: nil,
        tts_at: nil
    }

    reply_return(state)
  end

  ## the reply

  defp reply(state, mode) do
    state = open_tts(state)

    state =
      cond do
        state.failure != nil ->
          fail(state, state.failure)

        mode == :say ->
          state |> Map.put(:llm_done?, true) |> clause(state.say)

        :llm in state.stages ->
          open_model(state)

        true ->
          # A call whose reply has no model in it says the transcript itself
          # (PIPE-3).
          state |> Map.put(:llm_done?, true) |> clause(state.transcript)
      end

    reply_return(state)
  end

  # Synthesis is opened first, so that a model which never opens still has a
  # voice to say so with (PIPE-7).
  defp open_tts(%{tts: tts} = state) when tts != nil, do: state

  # A quiet reply opens no synthesis (ASYNC-10).
  defp open_tts(%{quiet?: true} = state), do: state

  defp open_tts(state) do
    if :tts in state.stages do
      case TTS.open(state.tts_settings[:provider], self(), state.tts_tag, state.tts_settings) do
        {:ok, tts} -> %{state | tts: tts}
        {:error, message} -> %{state | failure: {:tts, message}}
      end
    else
      state
    end
  end

  # The turn's first request is the prompt and the transcript (PIPE-9); every
  # request after it is that and the tool results the round has gathered, which
  # is what the model is asked with when it asked for a tool.
  defp open_model(state) do
    messages =
      state.messages ||
        Pipeline.messages(state.transcript, state.voice,
          history: state.history,
          results: state.results
        )

    # REC-9: the messages the model is asked with go to the call, which writes
    # them into the call's record — the prompt a reply was answered from is
    # exactly what a later look at the call wants.
    notify(state, {:messages, messages})

    case LLM.open(
           state.llm_settings[:provider],
           self(),
           state.llm_tag,
           messages,
           request_settings(state)
         ) do
      {:ok, llm} ->
        %{state | messages: messages, llm: llm, llm_at: now(), llm_done?: false, tool_calls: []}

      {:error, message} ->
        fail(%{state | llm: nil}, {:llm, message})
    end
  end

  # The tools the request offers, in the shape a vendor's request carries them
  # (TOOL-1): the ones the call's grant covered, and none at all for a call that
  # granted nothing.
  defp request_settings(state) do
    case Tools.schemas(state.tools) do
      [] -> state.llm_settings
      schemas -> Keyword.put(state.llm_settings, :tools, schemas)
    end
  end

  ## the model's stream

  @impl true
  def handle_info({tag, event}, %{llm_tag: tag} = state) do
    state =
      case event do
        {:delta, text} -> delta(state, text)
        {:reasoning, text} -> reasoning(state, text)
        {:tool_call, call} -> tool_call(state, call)
        {:done, reason} -> model_done(state, reason)
        {:error, reason} -> fail(state, reason)
        _other -> state
      end

    reply_return(state)
  end

  # Synthesis, one clause at a time (PIPE-3, PIPE-4). A frame is written as it
  # arrives — it is already framed for the transport — and written at the rate
  # it plays, so a barge-in stops the reply where it is (LAT-2).
  # A quiet reply's synthesis is closed; anything it still sends is dropped
  # (ASYNC-10).
  def handle_info({tag, _event}, %{tts_tag: tag, quiet?: true} = state),
    do: reply_return(state)

  def handle_info({tag, event}, %{tts_tag: tag} = state) do
    state =
      case event do
        {:audio, frame} -> enqueue(state, frame)
        {:spoken, text} -> spoken(state, text)
        {:error, reason} -> fail(state, reason)
        _other -> state
      end

    reply_return(state)
  end

  # The tool the turn started answered inside its deadline (TOOL-1): its result
  # is what the model is asked with next (PIPE-9).
  def handle_info({:tool_done, ref, result}, %{tool: %{ref: ref}} = state),
    do: reply_return(tool_answered(state, result))

  # The deadline of TOOL-5: the tool is stopped, the model is told it timed out,
  # and the user is told so in speech rather than left in silence.
  def handle_info({:tool_timeout, ref}, %{tool: %{ref: ref}} = state),
    do: reply_return(tool_timed_out(state))

  def handle_info(:next_frame, state), do: reply_return(pump(state))

  def handle_info({:EXIT, _pid, _reason}, state), do: reply_return(state)
  def handle_info(_other, state), do: reply_return(state)

  @impl true
  def terminate(_reason, state) do
    # PIPE-6: a cancelled turn closes every stage it opened. Each stream is
    # unlinked first, so it stops itself and runs its own cleanup — killing the
    # request in flight — rather than losing that race to this process's exit.
    stop_stream(state.llm, &LLM.stop/1)
    stop_stream(state.tts, &TTS.stop/1)
    stop_tool(state)
    :ok
  end

  defp stop_stream(nil, _stop), do: :ok

  defp stop_stream(stream, stop) do
    Process.unlink(stream)
    stop.(stream)
  catch
    # A stage that has already ended has nothing left to close.
    _kind, _reason -> :ok
  end

  defp delta(state, text) do
    state = measure(state, :llm)
    notify(state, {:delta, text})
    text = state.text <> text
    {clauses, tail} = Pipeline.clauses(state.spoken, text, Pipeline.clause_max_chars(state.voice))

    state =
      clauses
      |> Enum.reduce(%{state | text: text, tail: tail}, &clause(&2, &1))
      |> Map.put(:spoken, binary_part(text, 0, byte_size(text) - byte_size(tail)))

    state
  end

  # PIPE-11: what the model reasoned is not the reply — it is not cut into a
  # clause and nothing is synthesized for it — so it is handed to the call as it
  # arrives and the turn's text is left as it was (PROV-16).
  defp reasoning(state, text) do
    notify(state, {:reasoning, text})
    state
  end

  # A tool call is the round's output, so it is what the model's own budget is
  # measured to (LAT-4), the call logs it (LOG-1), and the round runs it when
  # the stream ends asking for one (TOOL-1).
  defp tool_call(state, call) do
    state = measure(state, :llm)
    notify(state, {:tool_call, call})
    %{state | tool_calls: state.tool_calls ++ [call]}
  end

  defp model_done(state, reason) do
    notify(state, {:done, reason})

    case {reason, state.tool_calls} do
      # The model is asking for tools rather than answering (PROV-4): the reply
      # is not over, its tail is still held back, and the turn runs the tools
      # and asks again with their results (TOOL-1, PIPE-9).
      {:tool_calls, [_ | _] = calls} ->
        state
        |> Map.merge(%{llm_done?: false, tool_calls: []})
        |> run_tools(calls)

      # A call the model named without ending the round for one is logged and
      # not run: the vendor's own signal for "run this" is the reason its stream
      # ends with (PROV-4).
      _none ->
        state = %{state | llm_done?: true, tool_calls: []}

        # The last clause of a reply is whatever is left when the stream ends: a
        # sentence the model finished writing has been cut and spoken already.
        case String.trim(state.tail) do
          "" -> %{state | tail: ""}
          last -> clause(%{state | tail: ""}, last)
        end
    end
  end

  ## the tools the model asks for

  # TOOL-1, TOOL-3: one at a time, in the order the model named them. A tool the
  # call did not offer is answered as unavailable and is never run — the offer
  # the call made is the only place a name is looked up in.
  defp run_tools(state, [call | rest]) do
    state = %{state | tool_calls: rest}

    case Tools.find(state.tools, call.name) do
      # ASYNC-2: an asynchronous tool is not run in the turn. The call starts it
      # under itself (ASYNC-3), and the model is answered at once that it has
      # started — never with its result, which the call presents later.
      {:ok, %{async?: true} = tool} ->
        notify(state, {:task_start, call, tool})

        state
        |> answer(call, Pipeline.task_started(call), 0)
        |> next_tool()

      {:ok, tool} ->
        start_tool(state, call, tool)

      :error ->
        # Nothing ran, so nothing took any time.
        state
        |> answer(call, Pipeline.tool_unavailable(call.name), 0)
        |> next_tool()
    end
  end

  # Every result of the round is in hand: the model is asked again with them,
  # which is where the reply the user hears comes from (PIPE-9).
  defp next_tool(state) do
    case state.tool_calls do
      [] -> open_model(state)
      calls -> run_tools(state, calls)
    end
  end

  # The tool runs in a process of its own, under this utterance, so a barge-in
  # takes it with the turn (PIPE-6). Its deadline is a timer here rather than an
  # await: nothing on the reply's path may be blocked by a tool (TOOL-5, LAT-2).
  defp start_tool(state, call, tool) do
    owner = self()
    ref = make_ref()
    settings = state.tool_settings

    {:ok, pid} =
      Task.start_link(fn ->
        send(owner, {:tool_done, ref, Tools.run(tool, call.arguments, settings)})
      end)

    timer = Process.send_after(self(), {:tool_timeout, ref}, Tools.timeout_ms(settings))

    %{state | tool: %{ref: ref, pid: pid, call: call, timer: timer, at: now()}}
  end

  defp tool_answered(%{tool: tool} = state, result) do
    state = %{state | tool: nil}
    cancel_timer(tool.timer)
    state |> answer(tool.call, result_text(tool.call, result), now() - tool.at) |> next_tool()
  end

  defp tool_timed_out(%{tool: tool} = state) do
    Process.exit(tool.pid, :kill)
    cancel_timer(tool.timer)
    state = %{state | tool: nil}
    ms = now() - tool.at

    state
    |> answer(tool.call, Pipeline.tool_timeout(tool.call, ms), ms)
    |> speak_timeout()
    |> next_tool()
  end

  # A result is what the model is asked with next: the call it made and what it
  # got, cut to the length the model is given and saying so when it was (TOOL-8,
  # PIPE-9). The call is told the result and how long the tool took, for its log
  # (LOG-1) and its own budget check (LAT-4).
  defp answer(state, call, text, ms) do
    notify(state, {:tool_result, %{id: call.id, name: call.name, ms: ms, result: text}})
    notify(state, {:stage, :tool, ms})

    limit = Tools.output_limit(state.tool_settings)
    messages = Pipeline.tool_result(state.messages, call, Pipeline.tool_output(text, limit))
    %{state | messages: messages}
  end

  # What a tool has to give the model: what it answered, or — TOOL-3's and
  # TOOL-5's shape, for a tool that failed — that it has nothing (TOOL-5).
  defp result_text(_call, {:ok, text}) when is_binary(text), do: text
  defp result_text(call, {:error, reason}), do: Pipeline.tool_failed(call.name, reason)
  defp result_text(call, other), do: Pipeline.tool_failed(call.name, other)

  # TOOL-5: the assistant says so in speech rather than leaving the user in
  # silence while the turn goes on to ask the model again. The line is not a
  # clause of the reply — it is not the model's text, and nothing is cut from it
  # — so it is handed to synthesis without joining what has been spoken.
  defp speak_timeout(%{tts: nil} = state), do: state

  defp speak_timeout(state) do
    text = Pipeline.tool_timeout_text(state.voice)
    notify(state, {:clause, text})
    say(state, text)
  end

  # A tool in flight goes with the turn it was started for (PIPE-6).
  defp stop_tool(%{tool: nil} = state), do: state

  defp stop_tool(%{tool: tool} = state) do
    Process.exit(tool.pid, :kill)
    cancel_timer(tool.timer)
    %{state | tool: nil}
  end

  defp cancel_timer(nil), do: :ok
  defp cancel_timer(timer), do: Process.cancel_timer(timer)

  ## clauses, and the one clause synthesis is working on

  defp clause(state, text) do
    notify(state, {:clause, text})
    say(%{state | spoken: state.spoken <> text}, text)
  end

  # A clause is handed to synthesis only once the clause before it has been
  # spoken: the silence between two clauses is then one clause's synthesis, and
  # not the reply's text still being written (LAT-3). The stage queues what it
  # is given, so a clause that arrives mid-clause waits in this queue instead.
  defp say(state, text) do
    text = String.trim(text || "")

    cond do
      text == "" or state.tts == nil -> state
      state.speaking? -> %{state | clauses: :queue.in(text, state.clauses)}
      true -> speak(state, text)
    end
  end

  defp speak(state, text) do
    TTS.say(state.tts, text)
    %{state | speaking?: true, tts_at: state.tts_at || now()}
  end

  # A clause is spoken: its text and the length of audio it produced go to the
  # call, which logs them (LOG-1) and puts the text on the page (LOG-7).
  defp spoken(state, text) do
    notify(state, {:spoken, text, state.bytes})
    state = measure(state, :tts)
    state = %{state | speaking?: false, bytes: 0}

    case :queue.out(state.clauses) do
      {{:value, next}, clauses} -> speak(%{state | clauses: clauses}, next)
      {:empty, _clauses} -> state
    end
  end

  # PIPE-7: a stage failure ends the utterance and not the call. The failure
  # goes to the call for the socket, and the assistant says so through synthesis
  # when this turn has a voice — and when the failure was not synthesis's own.
  defp fail(state, reason) do
    # Nothing more of the reply is written, and no clause it wrote is still
    # waiting: what synthesis has already been given is still said. A tool in
    # flight has nothing to answer any more and is stopped with it.
    state = stop_tool(state)
    state = %{state | llm_done?: true, failure: nil, speaking?: false, clauses: :queue.new()}
    state = stop_llm_stream(state)
    notify(state, {:error, reason})

    case reason do
      {:tts, _message} -> state
      _ -> clause(state, Pipeline.stage_failed_text(state.voice))
    end
  end

  defp stop_llm_stream(%{llm: nil} = state), do: state

  defp stop_llm_stream(state) do
    stop_stream(state.llm, &LLM.stop/1)
    %{state | llm: nil}
  end

  ## the audio the call is given

  defp enqueue(state, frame) do
    state = audio_bytes(state, frame)
    state = %{state | frames: :queue.in(frame, state.frames)}
    if state.playing?, do: state, else: pump(state)
  end

  # One frame per frame interval, against the frame's own deadline (XPORT-9):
  # the first frame of a run is the next thing the user hears and goes out at
  # once, a run's lead ahead of its deadline, and the ones behind it a frame
  # apart — so the socket carries the reply at the rate it plays and a barge-in
  # lands mid-clause (LAT-2). The deadline is not moved to the moment a timer
  # fired: a timer that fires a millisecond late takes that millisecond out of
  # the wait before the frame behind it instead of adding one to every frame of
  # the reply, which is what the page hears as a gap in the audio (XPORT-10).
  defp pump(state) do
    case :queue.out(state.frames) do
      {{:value, frame}, frames} ->
        now = now()
        at = state.next_at || now - state.playout_lead_ms
        send(state.call, {:utterance_audio, state.ref, frame})
        deadline = at + state.frame_ms
        Process.send_after(self(), :next_frame, max(deadline - now, 0))
        %{state | frames: frames, playing?: true, next_at: deadline}

      {:empty, _frames} ->
        %{state | playing?: false, next_at: nil}
    end
  end

  # The length of a clause's audio is counted as it goes past, so that the call
  # can log the clause with what it produced (LOG-1).
  defp audio_bytes(state, frame), do: %{state | bytes: state.bytes + byte_size(frame)}

  ## the end of the utterance

  defp reply_return(state) do
    state = settle(state)

    if state.finished? do
      send(state.call, {:utterance_done, state.ref})
      {:stop, :normal, state}
    else
      {:noreply, state}
    end
  end

  # The reply is over when the model is done and every clause it wrote has been
  # spoken: synthesis is closed then, and the utterance — and with it the turn
  # (PIPE-2) — ends once the audio it produced has been written out.
  defp settle(state) do
    state =
      if state.llm_done? and idle?(state) and state.tts != nil and not state.closed? do
        TTS.close(state.tts)
        %{state | closed?: true}
      else
        state
      end

    if state.llm_done? and (state.tts == nil or state.closed?) and :queue.is_empty(state.frames) and
         not state.playing? do
      %{state | finished?: true}
    else
      state
    end
  end

  defp idle?(state), do: not state.speaking? and :queue.is_empty(state.clauses)

  # What a stage took, from the request that started it to the event that ended
  # it, for the call's budget check (LAT-4).
  defp measure(state, :llm) when state.llm_at != nil do
    notify(state, {:stage, :llm, now() - state.llm_at})
    %{state | llm_at: nil}
  end

  defp measure(state, :tts) when state.tts_at != nil do
    notify(state, {:stage, :tts, now() - state.tts_at})
    %{state | tts_at: nil}
  end

  defp measure(state, _stage), do: state

  defp notify(state, event), do: send(state.call, {:utterance_reply, state.ref, event})

  defp now, do: System.monotonic_time(:millisecond)
end
