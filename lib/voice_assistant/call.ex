defmodule VoiceAssistant.Call do
  @moduledoc """
  One call: its socket, its voice-activity detection, its state (TURN-1) and
  the utterance it has in flight (PIPE-1).

  The state machine is the whole of this module. `:idle` waits for speech,
  `:listening` collects an utterance and feeds its audio to speech to text as
  it arrives (PROV-3), `:thinking` has one in flight — the reply's model and
  synthesis, in the utterance's own process (PIPE-2) — and `:speaking` is
  playing its audio back. Speech detected in either of the last two is a
  barge-in (TURN-4, TURN-5): the utterance's process is terminated, with the
  stages under it, and the call is listening again before the next frame is
  looked at.

  The call also owns what outlives a turn (`specs/async-conversation.md`): the
  background tasks an asynchronous tool starts, which run under the call's own
  supervisor and not under the utterance (ASYNC-3); the results they leave,
  pending until a turn hands them to the model (ASYNC-4, ASYNC-7); the policy
  that starts a turn for a result only when the call is free (ASYNC-6); and
  silence mode, a hard block on the audio of any reply, which only the user's
  own next turn lifts (ASYNC-9 to ASYNC-13).

  Which pending thing is said, and when, is the call's model's decision
  (`specs/orchestrator.md`, ORC): when the call is free with something pending,
  it asks one short request in a process of its own, never on the user's path,
  and executes the answer — or, when there is none it can read, presents the
  oldest event or result as it did before (ORC-9).
  """

  require Logger

  use GenServer, restart: :temporary

  alias VoiceAssistant.{
    Audio,
    CallLog,
    Echo,
    Lab,
    Orchestrator,
    Pipeline,
    Providers,
    Recording,
    Session,
    Tools,
    Watch,
    Utterance,
    VAD
  }

  alias VoiceAssistant.Speech.STT
  alias VoiceAssistant.Speech.TTS

  @registry VoiceAssistant.CallRegistry
  @supervisor VoiceAssistant.CallSupervisor

  @doc """
  Starts a call. `opts` are the call's own (`:id`, `:socket`), `:session` for
  the session it belongs to — an id to continue one (SESS-8, SESS-10), `:none`
  for a call that belongs to no session at all (a lab page's, REC-1), and
  nothing to begin one (SESS-11) — the `:stages` it runs (all of them by
  default), each stage's settings under `:stt`, `:llm` and `:tts` — for a test
  that wants a stage of its own — `:voice` for a setting this call overrides, a
  budget included (LAT-4), and `:tools` for the tools it offers the model and
  the grant that decides which (TOOL-1, TOOL-2).
  """
  def start(id, socket, opts \\ []) do
    DynamicSupervisor.start_child(@supervisor, {__MODULE__, [id: id, socket: socket] ++ opts})
  end

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: via(Keyword.fetch!(opts, :id)))
  end

  def via(id), do: {:via, Registry, {@registry, id}}

  @doc "Feeds one inbound audio frame."
  def audio(id, frame), do: GenServer.cast(via(id), {:audio, frame})

  def close(id), do: GenServer.cast(via(id), :close)

  @doc """
  Turns silence mode on (ASYNC-13): the `quiet` tool's way to the call it runs
  for. A reply being spoken stops at once (ASYNC-10).
  """
  @spec quiet(GenServer.server()) :: :ok
  def quiet(call) when is_binary(call), do: GenServer.call(via(call), :quiet)
  def quiet(call), do: GenServer.call(call, :quiet)

  @doc """
  Starts a turn from text rather than from speech (LAB-3): what it says, in the
  text box, is the turn's transcript. A turn already in flight is interrupted
  first.
  """
  def text(id, text), do: GenServer.cast(via(id), {:text, text})

  @doc "The call's state, or `nil` for a call that is not running."
  def state(id) do
    GenServer.call(via(id), :state)
  catch
    :exit, _ -> nil
  end

  @doc """
  The session a call belongs to, or `nil` for a call that belongs to none
  (SESS-8, REC-1). The socket tells the page the session with the call, so a
  call that began one is as good an answer as a call that continued one
  (XPORT-4, SESS-11).
  """
  def session(id) do
    GenServer.call(via(id), :session)
  catch
    :exit, _ -> nil
  end

  @doc """
  Points a running call's synthesis stage at another provider, model or voice
  (VOICE-1).

  The choice is a vendor, a model and — for synthesis — a voice, exactly as a lab
  page names them (`specs/lab.md`, LAB-7). It is settled before it is taken: a
  choice configuration does not offer is refused with the message saying so
  (VOICE-3), and so is a provider that cannot be opened (VOICE-4); either way the
  call goes on speaking with the voice it had. What comes back is what can be
  said about it — the voice the call now speaks with, or the reason it did not
  change — and never a raise, since the caller is a turn that has to go on
  (VOICE-7).
  """
  @spec choose_voice(GenServer.server(), map() | keyword()) ::
          {:ok, String.t()} | {:error, String.t()}
  def choose_voice(call, choice) when is_binary(call) or is_atom(call),
    do: GenServer.call(via(call), {:choose_voice, choice}, :infinity)

  def choose_voice(call, choice), do: GenServer.call(call, {:choose_voice, choice}, :infinity)

  @doc """
  What this call speaks with now, and what it may speak with instead (VOICE-13).

  The choices are the ones configuration offers for synthesis and no others —
  the list a switch accepts is the list a switch is checked against, both being
  `VoiceAssistant.Lab.pickable/1` (VOICE-14) — and nothing is opened to answer it,
  so no vendor is asked and a call answers at once (VOICE-16). A list of choices
  is not a promise: a voice the machine cannot reach is refused by the switch
  that tries it (VOICE-4).
  """
  @spec list_voices(GenServer.server()) :: {:ok, String.t()} | {:error, String.t()}
  def list_voices(call) when is_binary(call) or is_atom(call),
    do: GenServer.call(via(call), :list_voices)

  def list_voices(call), do: GenServer.call(call, :list_voices)

  @doc """
  Points a running call's speech-to-text stage at another provider and model
  (HEAR-1).

  The choice is a vendor and a model, exactly as a lab page names them
  (`specs/lab.md`, LAB-7). It is settled before it is taken: a choice
  configuration does not offer is refused with the message saying so (HEAR-5),
  and so is a provider that could not transcribe now (HEAR-6) — one with no key,
  or a local service that does not answer for the model. Either way the call goes
  on hearing with the provider it had. From the next utterance on, what the user
  says is transcribed by the provider the switch named (HEAR-2): the stage is one
  per utterance (`specs/pipeline.md`, PIPE-2), so nothing is handed over mid
  stream. What comes back is what can be said about it — what the call hears with
  now, or the reason it did not change — and never a raise, since the caller is a
  turn that has to go on (HEAR-9).
  """
  @spec choose_hearing(GenServer.server(), map() | keyword()) ::
          {:ok, String.t()} | {:error, String.t()}
  def choose_hearing(call, choice) when is_binary(call) or is_atom(call),
    do: GenServer.call(via(call), {:choose_hearing, choice}, :infinity)

  def choose_hearing(call, choice), do: GenServer.call(call, {:choose_hearing, choice}, :infinity)

  @doc """
  What this call hears with now, and what it may hear with instead (HEAR-15).

  The choices are the ones configuration offers for speech to text and no others
  — the list a switch accepts is the list a switch is checked against, both being
  `VoiceAssistant.Lab.pickable/1` (HEAR-16) — and nothing is opened to answer it,
  so no key is asked for and no service is reached, and the call answers at once
  (HEAR-18). A list of choices is not a promise: a provider the machine cannot
  reach is refused by the switch that tries it (HEAR-6).
  """
  @spec list_hearings(GenServer.server()) :: {:ok, String.t()} | {:error, String.t()}
  def list_hearings(call) when is_binary(call) or is_atom(call),
    do: GenServer.call(via(call), :list_hearings)

  def list_hearings(call), do: GenServer.call(call, :list_hearings)

  @impl true
  def init(opts) do
    # What the call belongs to (SESS-8, SESS-10, SESS-11): an id continues that
    # session, `:none` is a call that belongs to none (a lab page's, REC-1), and
    # a call started for neither begins a session of its own — which is the
    # session it answers with.
    case resolve_session(Keyword.get(opts, :session)) do
      {:ok, session} -> init(opts, session)
      {:stop, reason} -> {:stop, reason}
    end
  end

  # Each stage's settings: those of the provider the call was handed for it —
  # a lab page's choice — or of the configured one when it was handed none
  # (PROV-6, PROV-14). What the caller gave goes over them, and a choice of
  # another provider than the configured one brings that provider's own
  # defaults, so no configured vendor's address or key reaches another.
  defp stage_settings(stage, opts) do
    given = Keyword.get(opts, stage, [])
    Providers.settings(stage, Keyword.get(given, :provider)) |> Keyword.merge(given)
  end

  # LAT-9: the settings a call runs with. Each stage's budget is the share its
  # own provider declares, under what the call or the machine names, so a call
  # is held to the number of the stage it actually runs and a machine that
  # settles on a number of its own still has the last word.
  defp voice_settings(stages, given) do
    Enum.reduce(stages, given, fn {stage, settings}, voice ->
      Keyword.merge(Providers.budget(stage, settings[:provider]), voice)
    end)
  end

  defp init(opts, session) do
    stt = stage_settings(:stt, opts)
    llm = stage_settings(:llm, opts)
    tts = stage_settings(:tts, opts)

    # What this call names for itself, over what the machine names (:voice) —
    # kept on its own, because a stage's budget is its provider's share and a
    # switch of voice takes the new provider's with it, not the old one's
    # (LAT-9).
    configured =
      Application.get_env(:voice_assistant, :voice, [])
      |> Keyword.merge(Keyword.get(opts, :voice, []))

    # LAT-9: what the call runs with is the machine's block, each stage's own
    # provider's budget under it, and what the call named over both.
    settings = voice_settings(%{stt: stt, llm: llm, tts: tts}, configured)

    # The grant is read here and nowhere else: what this call offers the model is
    # what the user had granted when it started, for the whole of the call
    # (TOOL-1, TOOL-2). The call's own process is with them, so a tool that acts
    # on the call it runs for can reach it: pointing this call at another voice
    # is the model's tool call and this call's own change (VOICE-6).
    # The session is with them too: a tool that keeps something for the
    # conversation rather than the call — the topic Elia is asked in
    # (`specs/elia.md`, ELIA-13) — keeps it in the session's own directory.
    tool_settings =
      Tools.settings(Keyword.get(opts, :tools, []))
      |> Keyword.put(:call, self())
      |> Keyword.put(:session, session)

    # What the session said before this call: the context every turn of this
    # call is asked with, read once, when the call starts (SESS-10, CONV-4,
    # CONV-7).
    history = if session, do: Pipeline.history(Session.read(session)), else: []

    # MON-2: a watch a restart interrupted is resumed by the first call of its
    # session, with that call's settings.
    if session, do: Watch.resume(session, tool_settings)

    # MON-11: the events the session's watch kept while no call was up are this
    # call's to tell, and the ones that arrive while it is up are broadcast to
    # it (MON-10).
    events = if session, do: kept_events(session), else: []
    {events, pending_seq} = number_pending(events, 0)

    if session, do: Phoenix.PubSub.subscribe(VoiceAssistant.PubSub, "session:" <> session)

    state = %{
      id: Keyword.fetch!(opts, :id),
      session: session,
      socket: Keyword.fetch!(opts, :socket),
      sample_rate: Keyword.get(settings, :sample_rate, 16_000),
      frame_ms: Keyword.get(settings, :frame_ms, 20),
      playout_lead_ms: Keyword.get(settings, :playout_lead_ms, 60),
      idle_timeout_ms: Keyword.get(settings, :idle_timeout_ms, 120_000),
      vad: VAD.new(Keyword.get(settings, :vad, [])),
      echo: Echo.new(Keyword.get(settings, :echo, [])),
      started_at: now(),
      voice: settings,
      voice_given: configured,
      stages: Keyword.get(opts, :stages, [:stt, :llm, :tts]),
      turn: 0,
      state: :idle,
      buffer: [],
      pending: [],
      pre_roll_ms: Keyword.get(opts, :pre_roll_ms, Keyword.get(settings, :pre_roll_ms, 300)),
      hold_ms: Keyword.get(opts, :hold_ms, Keyword.get(settings, :hold_ms, 1000)),
      min_utterance_ms:
        Keyword.get(opts, :min_utterance_ms, Keyword.get(settings, :min_utterance_ms, 240)),
      utterance: nil,
      utterance_pid: nil,
      # The background tasks the call runs, by reference, and the results they
      # left that no turn has taken yet, oldest first (ASYNC-3, ASYNC-4).
      tasks: %{},
      results: [],
      # MON-10, MON-11: the events of the session's watch no turn has presented
      # yet, oldest first.
      events: events,
      # ORC-3, ORC-5: how many things have become pending in this call, which
      # names each one and orders results and events together.
      pending_seq: pending_seq,
      # ORC-2: the one orchestrator request outstanding, if any.
      orchestrator: nil,
      # ORC-3: when the user last spoke or typed in this call, and what.
      user_at: nil,
      last_user: nil,
      # Silence mode, off when the call starts (ASYNC-9), and the phrases that
      # turn it on (ASYNC-11).
      silent?: false,
      quiet_phrases: quiet_phrases(Keyword.get(settings, :quiet_phrases, [])),
      sup: nil,
      stamps: %{},
      idle_timer: nil,
      # What the call was given for its stage, as it was given: a switch is merged
      # over the provider it names, and a test's plug travels with it (HEAR-1,
      # PROV-14).
      stt_given: Keyword.get(opts, :stt, []),
      stt_provider: Keyword.fetch!(stt, :provider),
      stt_settings: stt,
      # HEAR-3: the settings the open stream was opened with, so that a switch
      # landing mid-utterance does not rename what was already heard.
      stt_open: nil,
      llm_provider: Keyword.get(llm, :provider),
      llm_settings: llm,
      tts_provider: Keyword.get(tts, :provider),
      tts_settings: tts,
      # What the caller gave the stage — a lab page's choice, a test's own plug —
      # as it was given, since a switch is merged over the provider it names and
      # not over the one the call started with (VOICE-3, PROV-14).
      tts_given: Keyword.get(opts, :tts, []),
      tool_settings: tool_settings,
      # The session's turns before this call, and the lines of the turn this
      # call is in: what the next turn's context is built from (CONV-4, CONV-7).
      history: history,
      turn_lines: [],
      # What the model reasoned in this turn and has not been written yet
      # (CONV-13, REC-15): gathered as it arrives and written once as a line.
      reasoning: "",
      # The call's record, and where its audio is in it (REC-2, REC-4, REC-7):
      # the bytes written in each direction, where the utterance's own audio
      # begins in the input, and where the turn's audio begins in the output.
      rec: nil,
      in_bytes: 0,
      out_bytes: 0,
      utterance_from: 0,
      turn_audio_from: nil,
      clause_to: nil,
      stt: nil,
      stt_tag: nil,
      # The page's ask for the audio this stage is fed, and the utterance's audio
      # as it is kept for it (LAB-13, LAB-14, LAB-17).
      capture?: Keyword.get(opts, :capture, false),
      capture: nil,
      capture_max_bytes: capture_bytes(settings),
      # How many utterances the call has begun: the number a request's own line
      # and the capture of its utterance agree on (LAB-30). `:utterance` above is
      # the one in flight, which is a reference and not a count.
      utterance_number: 0,
      # The page's ask for the level of its inbound audio, and the window of
      # frames collected towards the sample it is sent (LAB-24).
      levels?: Keyword.get(opts, :levels, false),
      trace_sample_ms: Keyword.get(settings, :trace_sample_ms, 100),
      level_window: empty_window()
    }

    {:ok, sup} = DynamicSupervisor.start_link(strategy: :one_for_one)

    state =
      state
      |> Map.put(:sup, sup)
      |> write("call_start", %{stages: stages_figure(state)})
      |> open_record()

    state
    |> notify_state()
    |> arm_idle()
    # MON-11: the events the session kept while no call was up are told at the
    # start of the call, which is free to speak the moment it is up.
    |> maybe_present()
    |> then(&{:ok, &1})
  end

  @impl true
  def handle_call(:state, _from, state), do: {:reply, state.state, state}

  def handle_call(:session, _from, state), do: {:reply, state.session, state}

  # ASYNC-13: the model asked for quiet.
  def handle_call(:quiet, _from, state),
    do: {:reply, :ok, state |> silence(true, "tool") |> settle_orchestrator()}

  # VOICE-13: the voices are read from configuration and the call's own settings,
  # so this answers on the call's own process with nothing opened (VOICE-16).
  def handle_call(:list_voices, _from, state) do
    if :tts in state.stages do
      {:reply, {:ok, voices_text(state)}, state}
    else
      {:reply, {:error, "this call runs no synthesis stage, so it has no voice"}, state}
    end
  end

  # HEAR-15, HEAR-18: what the call hears with and what it may hear with instead
  # are configuration and the call's own settings, so this answers on the call's
  # own process with nothing opened and no vendor asked.
  def handle_call(:list_hearings, _from, state) do
    if :stt in state.stages do
      {:reply, {:ok, hearings_text(state)}, state}
    else
      {:reply, {:error, "this call runs no speech-to-text stage, so it cannot hear"}, state}
    end
  end

  # HEAR-1, HEAR-14: the switch is settled off this process — the check asks a
  # vendor for its key or a service whether it has the model — so the audio path
  # goes on while it is checked, and the call answers once it is.
  def handle_call({:choose_hearing, choice}, from, state) do
    if :stt in state.stages do
      {:noreply, check_hearing(state, from, choice)}
    else
      # HEAR-13: a call with no speech-to-text stage has nothing to hear with,
      # and says so rather than pretending it changed.
      {:reply, {:error, "this call runs no speech-to-text stage, so it has nothing to hear with"},
       state}
    end
  end

  # VOICE-1, VOICE-12: the switch is settled off this process — opening the
  # provider asks a vendor for its key or a service on this machine whether it is
  # there — so the audio path goes on while it is checked, and the call answers
  # once it is.
  def handle_call({:choose_voice, choice}, from, state) do
    if :tts in state.stages do
      {:noreply, check_voice(state, from, choice)}
    else
      # VOICE-11: a call with no synthesis stage has no voice to change, and says
      # so rather than pretending it did.
      {:reply, {:error, "this call runs no synthesis stage, so it has no voice to change"}, state}
    end
  end

  @impl true
  # ORC-7: a frame that made the call busy — speech heard, a barge-in — cancels
  # an orchestrator request outstanding.
  def handle_cast({:audio, frame}, state),
    do: {:noreply, state |> frame(frame) |> settle_orchestrator()}

  # TURN-19 to TURN-21: a message the user typed is a turn of its own. What is
  # in flight goes first — a reply being spoken stops at once, and an utterance
  # being collected is stopped rather than transcribed (TURN-20) — and the idle
  # timeout starts again, so a call the user is typing in does not end for want
  # of speech (TURN-21).
  def handle_cast({:text, text}, state) do
    state = if state.state == :idle, do: state, else: interrupt(state, :typed)
    # ORC-11: the user's turn is started first; an orchestrator request it made
    # obsolete is cancelled after it (ORC-7).
    {:noreply, state |> arm_idle() |> text_turn(text) |> settle_orchestrator()}
  end

  def handle_cast(:close, state),
    do: {:stop, :normal, state |> flush_levels() |> cancel_utterance() |> stop_stage()}

  # ASYNC-10: while silence mode is on no frame of a reply is written — the
  # gate is here, on the one path audio takes to the socket, and not in any
  # agent's hands.
  @impl true
  def handle_info({:utterance_audio, _ref, _frame}, %{silent?: true} = state),
    do: {:noreply, state}

  def handle_info({:utterance_audio, ref, frame}, %{utterance: ref} = state) do
    state =
      if state.state == :thinking,
        do: state |> stamp(:first_audio_at) |> Map.put(:state, :speaking) |> notify_state(),
        else: state

    send(state.socket, {:voice, {:audio, frame}})

    # TURN-14: what the call plays is the reference the inbound stream is judged
    # against, so the level of every frame it writes is kept with the moment it
    # was written.
    echo = Echo.write(state.echo, now(), Audio.rms(frame))

    {:noreply, record_audio(%{state | echo: echo}, :out, frame)}
  end

  def handle_info({:utterance_done, ref}, %{utterance: ref} = state),
    do: {:noreply, turn_over(state)}

  # What the reply's stages report as they go (PIPE-3, LOG-1): each of the
  # model's deltas, each clause the reply was cut into, the text of a clause
  # that was spoken together with the audio it produced, a tool call the model
  # asked for, and a stage over its budget (LAT-4). The reply's text reaches
  # the page (LOG-7).
  def handle_info({:utterance_reply, ref, event}, %{utterance: ref} = state),
    do: {:noreply, reply(state, event)}

  def handle_info({:utterance_audio, _ref, _frame}, state), do: {:noreply, state}
  def handle_info({:utterance_done, _ref}, state), do: {:noreply, state}
  def handle_info({:utterance_reply, _ref, _event}, state), do: {:noreply, state}

  # What the check found (VOICE-3, VOICE-4): the switch is taken here, on the
  # call's own process, and the caller that asked for it is answered with what
  # the assistant can say about it.
  def handle_info({:voice_settled, from, result}, state) do
    {answer, state} = voice_settled(state, result)
    GenServer.reply(from, answer)
    {:noreply, state}
  end

  # What the recogniser check found (HEAR-5, HEAR-6): the switch is taken here, on
  # the call's own process, and the caller that asked for it is answered with what
  # the assistant can say about it.
  def handle_info({:hearing_settled, from, result}, state) do
    {answer, state} = hearing_settled(state, result)
    GenServer.reply(from, answer)
    {:noreply, state}
  end

  # ASYNC-4: a task answered or failed.
  def handle_info({:task_done, ref, result}, state) do
    case Map.pop(state.tasks, ref) do
      {nil, _tasks} ->
        {:noreply, state}

      {task, tasks} ->
        end_task(task)

        {outcome, detail} =
          case result do
            {:ok, text} when is_binary(text) -> {:answered, text}
            {:error, reason} -> {:failed, reason}
            other -> {:failed, other}
          end

        {:noreply, %{state | tasks: tasks} |> task_result(task, outcome, detail)}
    end
  end

  # ASYNC-14: a task past its deadline is stopped, and its result is a timeout.
  def handle_info({:task_timeout, ref}, state) do
    case Map.pop(state.tasks, ref) do
      {nil, _tasks} ->
        {:noreply, state}

      {task, tasks} ->
        end_task(task)
        Process.exit(task.pid, :kill)
        ms = now() - task.at
        {:noreply, %{state | tasks: tasks} |> task_result(task, :timed_out, ms)}
    end
  end

  # A task that went down without answering — an exit no tool's rescue caught —
  # has failed (ASYNC-4).
  # ORC-9: the orchestrator request's process went down without answering —
  # a failed request.
  def handle_info(
        {:DOWN, monitor, :process, _pid, reason},
        %{orchestrator: %{monitor: monitor}} = state
      ) do
    {:noreply, orchestrator_failed(state, "failure", inspect(reason))}
  end

  def handle_info({:DOWN, monitor, :process, _pid, reason}, state) do
    case Enum.find(state.tasks, fn {_ref, task} -> task.monitor == monitor end) do
      nil ->
        {:noreply, state}

      {ref, task} ->
        end_task(task)
        state = %{state | tasks: Map.delete(state.tasks, ref)}
        {:noreply, task_result(state, task, :failed, {:exit, reason})}
    end
  end

  # ORC-5 to ORC-9: the model answered the outstanding request. An answer to a
  # request the call cancelled is not this clause's, and is discarded (ORC-7).
  def handle_info({:orchestrator_answer, ref, result}, %{orchestrator: %{ref: ref}} = state),
    do: {:noreply, orchestrator_answered(state, result)}

  def handle_info({:orchestrator_answer, _ref, _result}, state), do: {:noreply, state}

  # ORC-9: no decision within `:orchestrator_timeout_ms`.
  def handle_info({:orchestrator_timeout, ref}, %{orchestrator: %{ref: ref}} = state),
    do: {:noreply, orchestrator_failed(state, "timeout", "no answer")}

  def handle_info({:orchestrator_timeout, _ref}, state), do: {:noreply, state}

  def handle_info(:idle_timeout, state) do
    if state.state == :idle do
      state = log(state, "call", "call_end", "idle timeout", %{reason: "idle timeout"})
      notify(state, {:call_end, :idle_timeout})
      {:stop, :normal, stop_stage(state)}
    else
      {:noreply, arm_idle(state)}
    end
  end

  # The speech-to-text stage's hypotheses (PROV-3): a partial while the user is
  # still speaking, the final when the utterance ends, and an error for a stage
  # that failed (PROV-9, PIPE-7). The tag is the utterance's, so a hypothesis
  # from a stage the call has moved on from is not the call's business.
  def handle_info({tag, {:partial, text}}, %{stt_tag: tag} = state) do
    notify(state, {:partial, %{transcript: text}})
    figures = stage_figures(:stt, state) |> Map.merge(hypothesis("partial", text))

    state =
      state
      |> log("stt", "stt", "partial #{inspect(text)}", figures)
      |> write("partial", %{transcript: text, characters: String.length(text)})

    {:noreply, state}
  end

  def handle_info({tag, {:final, text}}, %{stt_tag: tag} = state) do
    notify(state, {:final, %{transcript: text}})
    figures = stage_figures(:stt, state) |> Map.merge(hypothesis("final", text))

    state =
      %{state | stt: nil, stt_tag: nil, stt_open: nil}
      |> log("stt", "stt", "final #{inspect(text)}", figures)
      # ASYNC-11: what was said decides silence mode before the reply is
      # written, and the results a turn that is not silenced is handed stand in
      # front of its transcript (ASYNC-7).
      |> silence_by(text, "spoken")
      |> Map.merge(%{user_at: now(), last_user: text})

    # The reply was started when the speech ended, before what was said was
    # known: a turn that leaves silence on is a quiet one (ASYNC-10).
    state = if state.silent?, do: hush(state), else: state

    {results, state} = if state.utterance_pid, do: take_results(state), else: {[], state}

    state =
      state
      |> write("final", %{transcript: text, characters: String.length(text)})
      |> measure_stt()

    # The turn's transcript is what starts the reply (PIPE-9); a call with
    # nothing to answer with — no reply stage — is over with this turn.
    state = if(state.utterance_pid, do: ask(state, text, results), else: turn_over(state))

    # A page that asked for this stage's input is given it with the hypothesis it
    # produced (LAB-13) — after the reply is under way, so that what a page asked
    # to be shown is never what holds the answer's first audio back (LAT-1).
    {:noreply, send_capture(state, text)}
  end

  # What the stage asked its vendor, and with how much audio (LOG-1) — and of
  # which utterance, which is what puts the request together with the audio it
  # was given (LAB-30).
  def handle_info({tag, {:request, %{kind: kind, audio_ms: ms}}}, %{stt_tag: tag} = state) do
    # The final request is what the stage's own budget is measured from (LAT-4).
    state = if kind == :final, do: stamp(state, :stt_request_at), else: state

    figures =
      stage_figures(:stt, state)
      |> Map.merge(%{request: to_string(kind), audio_ms: ms, utterance: state.utterance_number})
      |> input_range(state)

    {:noreply, log(state, "stt", "stt", "#{kind} request, #{ms} ms of audio", figures)}
  end

  # A stage that failed is stopped rather than merely forgotten: left running
  # it would go on asking its vendor about the utterance for the rest of the
  # call, invisibly, which is how one failure becomes a rate limit (PROV-7,
  # PROV-9, PIPE-6).
  def handle_info({tag, {:error, reason}}, %{stt_tag: tag} = state) do
    figures = stage_figures(:stt, state) |> Map.merge(%{reason: inspect(reason)})

    state =
      state
      |> stop_stage()
      |> log("stt", "error", inspect(reason), figures)
      |> write("error", %{stage: "stt", reason: inspect(reason)})

    notify(state, {:error, reason})

    # A turn that was waiting for this stage's final has nothing to answer
    # with now: the assistant says the stage failed (PIPE-7).
    {:noreply, if(state.state == :thinking, do: say_stage_failed(state), else: state)}
  end

  # MON-10: the session's watch has something the caller has not heard. It joins
  # the pending events, and a turn is started for it when the call is free
  # (MON-14).
  def handle_info({:watch_event, event}, state) do
    {:noreply,
     state
     |> add_event(event)
     |> log("watch", "event", "arrived: #{event.source}", %{
       event: event.source,
       id: event.id,
       chat: event.chat
     })
     |> maybe_present()}
  end

  # MON-18: a watch's own line, on the page's log while this call is up to show
  # it.
  def handle_info({:watch_log, source, kind, text, figures}, state) do
    {:noreply, log(state, source, kind, text, figures)}
  end

  def handle_info(_other, state), do: {:noreply, state}

  # SESS-3: a call that ends, whether it finished or crashed, writes its final
  # state to its transcript with the reason.
  @impl true
  def terminate(reason, state) do
    # ASYNC-3: the call's end stops its background tasks.
    Enum.each(state.tasks, fn {_ref, task} ->
      end_task(task)
      Process.exit(task.pid, :kill)
    end)

    # CONV-13: a call that ends while the model is still thinking keeps what it
    # thought, as the line of the turn it was in.
    flush_reasoning(state)

    # MON-13: an event this call did not present — silence mode on, or the call
    # ending first — is kept for the next call in the session rather than lost.
    keep_events(state)

    write(state, "call_end", %{
      reason: reason_text(reason),
      turns: state.turn,
      ms: now() - state.started_at
    })

    # REC-16: and the record says how the call ended, as its last event, so that
    # reading it back gives the call an end as well as a start (VIEW-4).
    record(state, %{
      source: "call",
      kind: "call_end",
      text: reason_text(reason),
      figures: %{turns: state.turn}
    })

    # REC-13: what the record holds is on disk and its files are shut. A call
    # killed rather than stopped has no terminate to run, and the record's own
    # monitor closes it there (REC-12).
    Recording.close(state.rec)

    # SHERPA-11: a model-based detector's state for this call is dropped with
    # the call, rather than left for the service to time out.
    VAD.close(state.vad)

    :ok
  end

  ## the state machine

  defp frame(state, frame) do
    state = record_audio(state, :in, frame)

    # TURN-14 to TURN-17: a frame the gate counts as the assistant's own audio
    # reaches the detector as silence — no onset, no spoken audio, no stage —
    # and every frame above the bar is fed as it is, so a barge-in is still
    # heard while the assistant speaks. The record keeps the frame either way
    # (REC-4) and the level the page is shown is the one measured (LAB-13), so
    # only what the detector hears is substituted.
    {verdict, echo} = Echo.judge(state.echo, now(), Audio.rms(frame))
    state = %{state | echo: echo}
    heard = if verdict == :own, do: Audio.muted(frame), else: frame

    {vad, event} = VAD.push(state.vad, heard)
    state = %{state | vad: vad} |> measure_level(frame)

    case event do
      :speech_start ->
        state
        |> log("detector", "speech", "start, level #{CallLog.level(VAD.level(vad))}", %{
          event: "start",
          level: VAD.level(vad)
        })
        |> speech_start(heard)

      :speech_end ->
        state
        |> log("detector", "speech", "end, level #{CallLog.level(VAD.level(vad))}", %{
          event: "end",
          level: VAD.level(vad)
        })
        |> speech_end()

      {:error, message} ->
        state
        |> log("detector", "error", message, %{event: "error"})
        |> collect(heard)

      :none ->
        collect(state, heard)
    end
  end

  # Mid-utterance a frame joins the buffer; between utterances the audio held is
  # kept, so a confirmed onset begins with the sound that announced it (TURN-10)
  # and with what the confirmation missed in front of that sound (TURN-12). It is
  # bounded, so a call that sits quiet holds a bounded amount of audio.
  defp collect(state, frame) do
    if VAD.speaking?(state.vad) do
      state |> Map.put(:buffer, [frame | state.buffer]) |> push(frame)
    else
      Map.put(state, :pending, hold(state.pending, {frame, VAD.level(state.vad)}, state))
    end
  end

  # What is held between two utterances, newest first like the buffer: the newest
  # frames that fit in `:pre_roll_ms`, whatever their level, and in front of them
  # the frames above `:end_threshold`, up to `:hold_ms` of audio in all. What it
  # drops is silence, and only silence (TURN-12) — the pre-roll alone would lose
  # a word shorter than the confirmation window, and one spoken after a pause
  # longer than the pre-roll. The frame's level is the one the detector just
  # measured (LOG-3), so no second reading of the audio is paid for here.
  defp hold(pending, entry, state) do
    limit = div(state.sample_rate * 2 * state.pre_roll_ms, 1000)
    cap = div(state.sample_rate * 2 * state.hold_ms, 1000)
    end_threshold = VAD.end_threshold(state.vad)

    [entry | pending]
    |> Enum.reduce_while({[], 0}, fn {frame, level} = entry, {kept, bytes} ->
      size = byte_size(frame)

      cond do
        bytes + size > cap -> {:halt, {kept, bytes}}
        bytes < limit -> {:cont, {[entry | kept], bytes + size}}
        level >= end_threshold -> {:cont, {[entry | kept], bytes + size}}
        true -> {:cont, {kept, bytes}}
      end
    end)
    |> elem(0)
    |> Enum.reverse()
  end

  defp speech_start(state, frame) do
    state =
      if state.state in [:speaking, :thinking], do: interrupt(state, :barge_in), else: state

    # The pre-roll is the utterance's first audio, so confirming the onset costs
    # no syllable; the stage is fed from the front of it (TURN-10), and the audio
    # held in front of the pre-roll is the utterance's too (TURN-12).
    buffer = [frame | Enum.map(state.pending, fn {frame, _level} -> frame end)]

    state =
      state
      |> open_stage()
      |> Map.merge(%{state: :listening, buffer: buffer, pending: []})

    # REC-7: where this utterance's audio begins in the record's input. The
    # pre-roll is the utterance's first audio (TURN-10), and the frames the
    # detector dropped as silence in front of it are inside the span rather than
    # part of what the stage was given.
    state = %{state | utterance_from: max(state.in_bytes - buffer_bytes(buffer), 0)}

    state =
      state
      |> notify_state()
      |> write("utterance_start", %{
        utterance: state.utterance_number,
        sample_rate: state.sample_rate
      })

    # The pre-roll is the stage's first audio and so the page's first frames of
    # the utterance, in the same order (LAB-13).
    Enum.reduce(Enum.reverse(buffer), state, fn frame, state -> push(state, frame) end)
  end

  defp speech_end(%{state: :listening} = state) do
    state =
      write(state, "utterance_end", %{
        utterance: state.utterance_number,
        spoken_ms: VAD.spoken_ms(state.vad)
      })

    if VAD.spoken_ms(state.vad) < state.min_utterance_ms do
      discard(state)
    else
      end_of_speech(state)
    end
  end

  defp speech_end(state), do: state

  # Too little speech to be worth a request: the stage is stopped rather than
  # closed, so no vendor is asked for a final, nothing is transcribed and the
  # call does not move (TURN-11).
  defp discard(state) do
    state
    |> Map.merge(%{buffer: [], pending: []})
    |> stop_stage()
    |> log("detector", "utterance", "discarded, #{VAD.spoken_ms(state.vad)} ms of speech", %{
      spoken_ms: VAD.spoken_ms(state.vad),
      min_utterance_ms: state.min_utterance_ms
    })
    |> maybe_present()
  end

  defp end_of_speech(state) do
    cond do
      # A call that runs no speech to text has nothing to answer speech with
      # (LAB-1): it stays where it is.
      :stt not in state.stages ->
        %{state | buffer: []}

      # The stage that would have transcribed the utterance failed: the
      # assistant says so rather than the call entering a turn that cannot end
      # (PIPE-7).
      state.stt == nil ->
        state |> enter_turn() |> say_stage_failed()

      true ->
        state
        |> enter_turn()
        |> start_reply()
        |> close_stage()
    end
  end

  defp enter_turn(state) do
    state
    |> close_turn()
    |> Map.merge(%{buffer: [], state: :thinking})
    |> stamp(:speech_end_at)
    |> Map.update!(:turn, &(&1 + 1))
    |> notify_state()
  end

  # PIPE-2: one utterance, from the end of the speech to the end of its audio,
  # running the reply's stages as children of its own process (PIPE-6).
  defp start_reply(state) do
    if reply_stages?(state) do
      {:ok, pid, ref} = start_utterance(state, [])
      %{state | utterance: ref, utterance_pid: pid}
    else
      state
    end
  end

  # LAB-3, TURN-19: a turn that starts from text has no speech to detect and
  # nothing to transcribe, so the text is the turn's transcript. The turn's
  # start is stamped like the end of speech, which is what the time to its
  # first audio is measured from (TURN-3). The line says the turn was typed
  # rather than spoken (CONV-11).
  defp text_turn(state, text) do
    if reply_stages?(state) do
      # ASYNC-12: a typed message decides silence mode as a spoken final does,
      # and a turn that is not silenced is handed the pending results (ASYNC-7).
      {results, state} =
        state
        |> enter_turn()
        |> silence_by(text, "typed")
        |> Map.merge(%{user_at: now(), last_user: text})
        |> take_results()

      state =
        write(state, "final", %{
          transcript: text,
          characters: String.length(text),
          input: "typed"
        })

      {:ok, pid, ref} =
        start_utterance(state, transcript: text, results: results, quiet: state.silent?)

      %{state | utterance: ref, utterance_pid: pid}
    else
      state
    end
  end

  defp reply_stages?(state), do: Enum.any?(state.stages, &(&1 in [:llm, :tts]))

  defp start_utterance(state, opts) do
    # A line with no model in it runs synthesis alone: `:say` is the failure
    # line, and a turn made of it opens no vendor but the voice's (PIPE-7).
    stages = if opts[:say], do: [:tts], else: state.stages

    Utterance.start(
      state.sup,
      [
        call: self(),
        stages: stages,
        voice: state.voice,
        frame_ms: state.frame_ms,
        playout_lead_ms: state.playout_lead_ms,
        llm: state.llm_settings,
        tts: state.tts_settings,
        tool_settings: state.tool_settings,
        history: state.history
      ] ++ opts
    )
  end

  defp ask(state, text, results) do
    Utterance.ask(state.utterance_pid, text, results)
    state
  end

  # PIPE-7: the assistant says the stage failed. An utterance still waiting for
  # a transcript that will not come is cancelled first, and the line is spoken
  # through synthesis when the call has one; a call without one says nothing
  # and is listening again.
  defp say_stage_failed(state) do
    state = cancel_utterance(state)

    if :tts in state.stages do
      {:ok, pid, ref} = start_utterance(state, say: Pipeline.stage_failed_text(state.voice))
      %{state | utterance: ref, utterance_pid: pid}
    else
      turn_over(state)
    end
  end

  defp cancel_utterance(state) do
    if state.utterance_pid, do: DynamicSupervisor.terminate_child(state.sup, state.utterance_pid)
    %{state | utterance: nil, utterance_pid: nil} |> reset_audio()
  end

  # A turn is over: the call is listening again, and the time to its first
  # audio is measured from the end of the speech (TURN-3).
  defp turn_over(state) do
    if state.state in [:thinking, :speaking] do
      state =
        state
        |> Map.merge(%{state: :listening, utterance: nil, utterance_pid: nil})
        |> reset_audio()
        |> notify_state()
        |> arm_idle()

      ms = first_audio_ms(state)
      text = if(ms, do: "#{ms} ms to first audio", else: "no first audio")

      # A turn with no audio to time has no figure to carry (LOG-9).
      figures = if(ms, do: %{first_audio_ms: ms}, else: %{})

      state =
        state
        |> log("call", "timing", text, figures)
        |> write("timing", figures)
        |> log_echo()

      send(state.socket, {:voice, {:timing, ms}})

      # ASYNC-6: the call is free again, so a result that waited is presented.
      maybe_present(state)
    else
      state
    end
  end

  # PIPE-6: the utterance's process goes, and the model's and synthesis's
  # streams are children of it, so a barge-in closes both rather than leaving
  # one to be read later.
  defp interrupt(state, reason) do
    # What stopped it is in the line: a voice over the assistant's own (TURN-4)
    # or a message typed over it (TURN-20).
    {source, kind, text} =
      case reason do
        :typed -> {"call", "typed", "typed while #{state.state}"}
        _speech -> {"detector", "barge_in", "spoken over while #{state.state}"}
      end

    state =
      log(state, source, kind, text, %{
        level: VAD.level(state.vad),
        from: to_string(state.state)
      })

    state = cancel_utterance(state)

    if state.state == :speaking, do: notify(state, {:interrupted, %{reason: reason}})

    state
    |> stop_stage()
    |> Map.put(:buffer, [])
    |> log_echo()
  end

  ## background tasks (specs/async-conversation.md, ASYNC)

  # ASYNC-3: the task runs under the call's own supervisor — beside the
  # utterances, not under one — so a barge-in or the end of the turn leaves it
  # running, and the call's end stops it. Its deadline is the call's task
  # deadline and not the turn's (ASYNC-14, TOOL-9).
  defp start_task(state, call, tool) do
    owner = self()
    ref = make_ref()
    settings = state.tool_settings

    run = fn -> send(owner, {:task_done, ref, Tools.run(tool, call.arguments, settings)}) end

    {:ok, pid} =
      DynamicSupervisor.start_child(state.sup, %{
        id: ref,
        start: {Task, :start_link, [run]},
        restart: :temporary
      })

    task = %{
      pid: pid,
      monitor: Process.monitor(pid),
      timer: Process.send_after(self(), {:task_timeout, ref}, Tools.task_timeout_ms(settings)),
      id: call.id,
      name: call.name,
      arguments: call.arguments,
      at: now()
    }

    # ASYNC-15: the start is a line on the page and in the transcript.
    %{state | tasks: Map.put(state.tasks, ref, task)}
    |> log("task", "task", "start #{call.name}", %{event: "start", name: call.name, id: call.id})
    |> write("task", %{event: "start", id: call.id, name: call.name, arguments: call.arguments})
  end

  defp end_task(task) do
    Process.cancel_timer(task.timer)
    Process.demonitor(task.monitor, [:flush])
  end

  # ASYNC-4, ASYNC-5, ASYNC-15: what a task left is a pending result, naming the
  # tool and what became of it, kept in the order results arrive. It is written
  # to the transcript as it arrives — as a final, since it is something the next
  # turn answers — but kept out of this turn's lines until a turn takes it, so the
  # model is handed it once and where it was handed it (ASYNC-7).
  defp task_result(state, task, outcome, detail) do
    text =
      task.name
      |> Pipeline.task_result(task.arguments, outcome, detail)
      |> Pipeline.tool_output(Tools.output_limit(state.tool_settings))

    line =
      transcript_line(state, "final", %{
        transcript: text,
        characters: String.length(text),
        input: "task",
        id: task.id,
        name: task.name,
        outcome: to_string(outcome)
      })

    seq = state.pending_seq + 1

    result = %{
      name: task.name,
      outcome: outcome,
      text: text,
      line: line,
      seq: seq,
      at: now()
    }

    figures = %{event: "result", name: task.name, id: task.id, outcome: to_string(outcome)}

    %{state | results: state.results ++ [result], pending_seq: seq}
    |> log("task", "task", "#{outcome} #{task.name}: #{inspect(text)}", figures)
    |> maybe_present()
  end

  # ASYNC-7: the pending results leave with the turn that takes them, and their
  # lines join that turn's — in front of what the turn says — so the turns after
  # it are asked with them where this one was. A turn taken while silence mode is
  # on takes none: they wait for one the user hears.
  defp take_results(%{silent?: true} = state), do: {[], state}
  defp take_results(%{results: []} = state), do: {[], state}

  defp take_results(state) do
    lines = state.results |> Enum.map(& &1.line) |> Enum.reject(&is_nil/1)
    texts = Enum.map(state.results, & &1.text)
    {texts, %{state | results: [], turn_lines: state.turn_lines ++ lines}}
  end

  # ASYNC-6, ASYNC-9, ORC-1, ORC-2: the output policy. When nothing else is
  # going on — silence mode off, no speech being collected or heard, no reply in
  # flight — and something is pending, the call asks its model what to say now,
  # once per opportunity: this is called when the call becomes free and when
  # something becomes pending, and does nothing while a request is outstanding.
  # What a decision starts is a turn as any other (ASYNC-8, MON-14, ORC-10).
  defp maybe_present(%{events: [], results: []} = state), do: state
  defp maybe_present(%{orchestrator: %{}} = state), do: state

  defp maybe_present(state) do
    if free?(state), do: orchestrate(state), else: state
  end

  defp free?(state) do
    not state.silent? and reply_stages?(state) and state.utterance_pid == nil and
      state.state in [:idle, :listening] and state.stt == nil and not VAD.speaking?(state.vad)
  end

  ## the orchestrator (specs/orchestrator.md, ORC)

  # ORC-1, ORC-3, ORC-4, ORC-11, ORC-12: the request is the call's own model
  # (PROV-6), offered no tools, in a process under the call's supervisor — not
  # an utterance, so it is no reply in flight, writes nothing to the transcript
  # and produces no audio — and the call holds its deadline rather than waiting
  # on it. A call that runs no model has nobody to ask: the fixed policy.
  defp orchestrate(state) do
    items = pending_items(state)
    snapshot = Orchestrator.snapshot(items, situation(state), state.voice)

    messages = Orchestrator.messages(snapshot, state.voice)

    state =
      request(state, "orchestrator", "asked about #{length(items)} pending", messages, %{
        snapshot: snapshot,
        pending: length(items)
      })

    if :llm in state.stages and state.llm_provider do
      start_orchestrator(state, messages, snapshot)
    else
      orchestrator_fallback(state, now(), "failure", "this call runs no model")
    end
  end

  defp start_orchestrator(state, messages, snapshot) do
    owner = self()
    ref = make_ref()
    provider = state.llm_provider
    settings = state.llm_settings

    run = fn ->
      send(owner, {:orchestrator_answer, ref, Orchestrator.ask(provider, messages, settings)})
    end

    {:ok, pid} =
      DynamicSupervisor.start_child(state.sup, %{
        id: ref,
        start: {Task, :start_link, [run]},
        restart: :temporary
      })

    timeout = Orchestrator.timeout_ms(state.voice)

    %{
      state
      | orchestrator: %{
          ref: ref,
          pid: pid,
          monitor: Process.monitor(pid),
          timer: Process.send_after(self(), {:orchestrator_timeout, ref}, timeout),
          at: now(),
          snapshot: snapshot
        }
    }
  end

  # ORC-7: a request outstanding when the call stops being free is cancelled —
  # its process is killed, not waited for, so the user's turn that made the call
  # busy is never held by it — and what it would have answered is discarded.
  defp settle_orchestrator(%{orchestrator: nil} = state), do: state

  defp settle_orchestrator(state) do
    if free?(state) do
      state
    else
      %{at: at} = state.orchestrator

      state
      |> end_orchestrator(kill: true)
      |> log("orchestrator", "cancelled", "request cancelled: the call is busy", %{
        ms: now() - at
      })
    end
  end

  # The outstanding request is over: its deadline and its monitor go with it,
  # and its process too when it has not ended on its own.
  defp end_orchestrator(state, opts \\ []) do
    %{pid: pid, timer: timer, monitor: monitor} = state.orchestrator
    Process.cancel_timer(timer)
    Process.demonitor(monitor, [:flush])
    if opts[:kill], do: Process.exit(pid, :kill)
    %{state | orchestrator: nil}
  end

  # ORC-5, ORC-6, ORC-7, ORC-8, ORC-9: the answer is read against the snapshot it
  # was asked with. A call no longer free executes nothing (ORC-7); an answer
  # that is not a decision, or a request that failed, is the fixed policy
  # (ORC-9).
  defp orchestrator_answered(state, result) do
    %{at: at, snapshot: snapshot} = state.orchestrator
    state = end_orchestrator(state)

    cond do
      not free?(state) ->
        log(state, "orchestrator", "cancelled", "decision discarded: the call is busy", %{
          ms: now() - at
        })

      true ->
        case result do
          {:ok, text} ->
            case Orchestrator.decision(text, snapshot) do
              {:ok, decision} -> execute(state, decision, at)
              {:error, why} -> orchestrator_fallback(state, at, "malformed", why)
            end

          {:error, reason} ->
            orchestrator_fallback(state, at, "failure", inspect(reason))
        end
    end
  end

  # ORC-9: a request that timed out or went down without answering.
  defp orchestrator_failed(state, cause, detail) do
    %{at: at} = state.orchestrator
    state = end_orchestrator(state, kill: true)

    if free?(state),
      do: orchestrator_fallback(state, at, cause, detail),
      else: state
  end

  # ORC-5, ORC-6, ORC-8, ORC-12: the things the decision names that are still
  # pending are presented, in one turn, in the order they became pending; a
  # decision of none — or of only things no longer pending — starts no turn.
  defp execute(state, decision, at) do
    items = pending_items(state)
    chosen = Orchestrator.choose(decision.present, items)
    skipped = decision.present -- Enum.map(chosen, & &1.id)
    ids = Enum.join(decision.present, ", ")
    text = if ids == "", do: "present nothing yet", else: "present #{ids}"

    state =
      log(state, "orchestrator", "decision", text, %{
        present: decision.present,
        skipped: if(skipped == [], do: nil, else: skipped),
        reason: decision.reason,
        ms: now() - at
      })

    present_items(state, chosen)
  end

  # ORC-9, ORC-12: the fixed policy — the oldest watch event, else the oldest
  # pending result, in a turn of its own — and the cause that brought it on.
  defp orchestrator_fallback(state, at, cause, detail) do
    item = state |> pending_items() |> Orchestrator.fallback()

    state =
      log(state, "orchestrator", "decision", "fallback (#{cause}): #{detail}", %{
        present: if(item, do: [item.id], else: []),
        fallback: cause,
        reason: detail,
        ms: now() - at
      })

    present_items(state, List.wrap(item))
  end

  # The pending things as the orchestrator sees them (ORC-3): results and
  # events together, in the order they became pending.
  defp pending_items(state) do
    results =
      Enum.map(state.results, fn result ->
        %{
          id: "result-#{result.seq}",
          kind: "result",
          from: result.name,
          at: result.at,
          text: result.text,
          seq: result.seq
        }
      end)

    events =
      Enum.map(state.events, fn event ->
        %{
          id: "event-#{event.seq}",
          kind: "event",
          from: event[:source],
          at: event.at,
          text: event.text,
          seq: event.seq
        }
      end)

    Enum.sort_by(results ++ events, & &1.seq)
  end

  # ORC-3: the call's situation — when the user last spoke, what they said, and
  # what the assistant last replied.
  defp situation(state) do
    last_reply =
      (state.history ++ Pipeline.history(state.turn_lines))
      |> Enum.reverse()
      |> Enum.find_value(fn
        %{role: "assistant", content: text} when is_binary(text) and text != "" -> text
        _ -> nil
      end)

    %{now: now(), user_at: state.user_at, last_user: state.last_user, last_reply: last_reply}
  end

  # MON-10: an event that arrived while the call is up joins the pending ones,
  # named and stamped as it became pending (ORC-3).
  defp add_event(state, event) do
    {[event], seq} = number_pending([event], state.pending_seq)
    %{state | events: state.events ++ [event], pending_seq: seq}
  end

  defp number_pending(events, seq) do
    at = now()

    Enum.map_reduce(events, seq, fn event, seq ->
      {Map.merge(event, %{seq: seq + 1, at: at}), seq + 1}
    end)
  end

  # ORC-5: one turn presents what was chosen — its transcript the text each is
  # presented with, in the order they became pending — and each leaves the
  # pending results or events as a presented one does (ASYNC-7, MON-12): its
  # line joins the turn's, and an event leaves the session's kept ones.
  defp present_items(state, []), do: state

  defp present_items(state, items) do
    seqs = MapSet.new(items, & &1.seq)
    {results, rest_results} = Enum.split_with(state.results, &MapSet.member?(seqs, &1.seq))
    {events, rest_events} = Enum.split_with(state.events, &MapSet.member?(seqs, &1.seq))

    presented = Enum.sort_by(results ++ events, & &1.seq)

    state =
      %{state | results: rest_results, events: rest_events}
      |> enter_turn()
      |> Map.update!(
        :turn_lines,
        &(&1 ++ Enum.flat_map(presented, fn p -> List.wrap(p[:line]) end))
      )

    state =
      Enum.reduce(presented, state, fn
        %{outcome: outcome, name: name}, state ->
          log(state, "task", "task", "presented #{name}", %{
            event: "presented",
            name: name,
            outcome: to_string(outcome)
          })

        event, state ->
          state
          |> drop_event(event)
          |> log("watch", "event", "presented: #{event.source}", %{
            event: event.source,
            id: event.id,
            chat: event.chat
          })
      end)

    transcript = presented |> Enum.map(& &1.text) |> Pipeline.presented()
    {:ok, pid, ref} = start_utterance(state, transcript: transcript)
    %{state | utterance: ref, utterance_pid: pid}
  end

  defp drop_event(%{session: nil} = state, _event), do: state

  defp drop_event(state, event) do
    if event.id, do: Session.drop_events(state.session, [event.id])

    state
  end

  # MON-11: what the session's watch kept while no call was up, oldest first.
  # Their lines are already in the transcript this call was asked with, so they
  # join no turn's lines: the model has them, and is told once.
  defp kept_events(session) do
    session
    |> Session.kept_events()
    |> Enum.map(&%{id: &1["id"], source: &1["source"], chat: &1["chat"], text: &1["text"]})
  end

  # MON-13: the events this call did not present go back among the session's
  # kept ones, in the shape the file holds them in.
  defp keep_events(%{session: nil} = _state), do: :ok

  defp keep_events(state) do
    state.events
    |> Enum.map(&Map.take(&1, [:id, :at, :source, :chat, :text]))
    |> then(&Session.keep_events(state.session, &1))
  end

  ## silence mode (ASYNC-9 to ASYNC-13)

  # ASYNC-11, ASYNC-12: what the user said turns silence mode on when it holds a
  # quiet phrase, and off when it does not.
  defp silence_by(state, text, by) do
    silence(state, quiet_phrase?(text, state.quiet_phrases), by)
  end

  defp silence(%{silent?: on} = state, on, _by), do: state

  defp silence(state, on, by) do
    state = %{state | silent?: on}
    text = if on, do: "silence on (#{by})", else: "silence off (#{by})"

    state =
      state
      |> log("call", "silence", text, %{silence: if(on, do: "on", else: "off"), by: by})
      |> write("silence", %{on: on, by: by})

    if on, do: hush(state), else: state
  end

  # ASYNC-10: a reply in flight stops at once — the utterance drops what it
  # holds and synthesizes nothing more, the page is told to drop what it has
  # queued (XPORT-10), and the gate in the write path drops whatever is still on
  # its way.
  defp hush(state) do
    if state.utterance_pid, do: Utterance.quiet(state.utterance_pid)
    if state.state == :speaking, do: notify(state, {:interrupted, %{reason: :quiet}})
    state
  end

  # A phrase is matched on whole words, case-insensitively: the text and the
  # phrase are both read as their words, and the phrase has to be a run of the
  # text's.
  defp quiet_phrase?(text, phrases) do
    words = " " <> normalize(text) <> " "
    Enum.any?(phrases, &String.contains?(words, " " <> &1 <> " "))
  end

  defp quiet_phrases(phrases) when is_list(phrases) do
    phrases
    |> Enum.filter(&is_binary/1)
    |> Enum.map(&normalize/1)
    |> Enum.reject(&(&1 == ""))
  end

  defp quiet_phrases(_phrases), do: []

  defp normalize(text) when is_binary(text) do
    text
    |> String.downcase()
    |> String.replace(~r/[^\p{L}\p{N}]+/u, " ")
    |> String.trim()
  end

  defp normalize(_text), do: ""

  ## the speech-to-text stage

  # One stage per utterance: opened when the speech starts, fed its audio as it
  # arrives, and closed when the utterance ends (PROV-3, PIPE-6). A stage that
  # cannot be opened at all — no key, say — is reported and the call carries on
  # without one (PROV-7, PIPE-7).
  defp open_stage(state) do
    # LAB-1: a stage the call does not run is never opened and never asked
    # anything — the audio of a call with no speech to text is detected and
    # dropped.
    if :stt in state.stages do
      state |> new_capture() |> open_stt()
    else
      state
    end
  end

  # An utterance's capture is its own: a stage is opened for one utterance and
  # closed with it, so what an earlier utterance was fed is not this one's input
  # (LAB-13, PROV-3). Its number is kept with the frames rather than read off the
  # call when they are sent: a barge-in's next utterance can begin before the
  # last one's capture has gone, and the two must not be confused (LAB-30).
  defp new_capture(state) do
    utterance = state.utterance_number + 1

    capture =
      if state.capture?,
        do: %{frames: [], bytes: 0, peak: 0.0, truncated: false, utterance: utterance},
        else: nil

    %{state | utterance_number: utterance, capture: capture}
  end

  defp open_stt(state) do
    tag = make_ref()

    case STT.open(state.stt_provider, self(), tag, state.stt_settings) do
      {:ok, stt} ->
        state
        |> log(
          "stt",
          "stt",
          "open #{inspect(state.stt_provider)}, #{state.stt_settings[:model]}",
          stage_figures(:stt, state)
        )
        |> Map.merge(%{stt: stt, stt_tag: tag, stt_open: state.stt_settings})

      {:error, message} ->
        figures = stage_figures(:stt, state) |> Map.merge(%{failed: message})
        state = log(state, "stt", "stt", "open failed: #{message}", figures)
        notify(state, {:error, {:stt, message}})
        %{state | stt: nil, stt_tag: nil, stt_open: nil}
    end
  end

  defp push(%{stt: nil} = state, _frame), do: state

  defp push(%{stt: stt} = state, frame) do
    STT.push(stt, frame)
    keep(state, frame)
  end

  # What the stage is being fed, kept for the page that asked for it: the frames
  # in the order they go, up to `:capture_max_ms` of audio, and the section says
  # when the rest of an utterance was left out (LAB-13, LAB-17).
  defp keep(%{capture: nil} = state, _frame), do: state

  defp keep(%{capture: capture, capture_max_bytes: max} = state, frame) do
    size = byte_size(frame)

    cond do
      capture.truncated ->
        state

      capture.bytes + size > max ->
        %{state | capture: %{capture | truncated: true}}

      true ->
        # The frame's own peak is read as it is kept, rather than the whole
        # utterance's in one go when it ends: it is a few microseconds a frame
        # here and a pass over everything at once there, and the utterance ends
        # on the path from the final hypothesis to the answer's first audio
        # (LAT-1).
        capture = %{
          capture
          | frames: [frame | capture.frames],
            bytes: capture.bytes + size,
            peak: max(capture.peak, Audio.peak(frame))
        }

        %{state | capture: capture}
    end
  end

  # A call keeps a capture only because the page it was started for asked for one
  # (LAB-14), and `:capture_max_ms` is how much of an utterance it may hold
  # (LAB-17).
  defp capture_bytes(settings) do
    rate = Keyword.get(settings, :sample_rate, 16_000)
    div(rate * 2 * Keyword.get(settings, :capture_max_ms, 15_000), 1000)
  end

  # An utterance's audio as the stage was fed it, sent to the page that asked for
  # it with the hypothesis it produced — and with none when the utterance was
  # abandoned before a final, which is itself what the page is looking at
  # (LAB-13). The capture is the page's, not the stage's: it is sent here and
  # never read again.
  defp send_capture(state, transcript \\ nil)

  defp send_capture(%{capture: nil} = state, _transcript), do: state

  defp send_capture(%{capture: %{bytes: 0}} = state, _transcript),
    do: %{state | capture: nil}

  defp send_capture(state, transcript) do
    %{frames: frames, bytes: bytes, peak: peak, truncated: truncated, utterance: utterance} =
      state.capture

    rate = state.sample_rate

    notify(
      state,
      {:capture,
       %{
         utterance: utterance,
         audio: frames |> Enum.reverse() |> IO.iodata_to_binary(),
         ms: div(bytes * 1000, 2 * rate),
         peak: peak,
         sample_rate: rate,
         truncated: truncated,
         transcript: transcript
       }}
    )

    %{state | capture: nil}
  end

  # Closing asks the stage for the final hypothesis of the utterance (PROV-3).
  defp close_stage(%{stt: nil} = state), do: state

  defp close_stage(%{stt: stt} = state) do
    STT.close(stt)
    log(state, "stt", "stt", "close", stage_figures(:stt, state))
  end

  # A cancelled utterance abandons its stage rather than asking it for anything
  # more (PIPE-6) — and its capture goes to the page before its stage does: the
  # audio was fed to speech to text, so it is what the page is to hear again even
  # though no hypothesis came back (LAB-13).
  defp stop_stage(state), do: state |> send_capture() |> stop_stream()

  defp stop_stream(%{stt: nil} = state), do: state

  defp stop_stream(%{stt: stt} = state) do
    STT.stop(stt)
    %{state | stt: nil, stt_tag: nil, stt_open: nil}
  end

  ## the reply's events

  # One request to the model (VIEW-13, VIEW-16): the messages it was asked with
  # and the provider, the model and the tools it offered them, written to the
  # record with the request they belong to (REC-9, REC-17) and sent to the page,
  # which shows them folded away under the turn they were made in. The page is
  # told the whole request rather than a line of it, because a line is one line
  # (LOG-2) and a request is a context.
  defp request(state, source, text, messages, figures) do
    figures = stage_figures(:llm, state) |> Map.merge(figures) |> Map.put(:messages, messages)
    at = now() - state.started_at

    notify(
      state,
      {:request, %{at: at, source: source, text: text, messages: messages, figures: figures}}
    )

    record(state, %{source: source, kind: "request", text: text, figures: figures})
  end

  # REC-9, REC-17, VIEW-13, VIEW-16: the messages the model was asked with,
  # written with the request they belong to and with the provider, the model and
  # the tools that answered it — and handed to the page, which shows them behind
  # a button of their own: a request is its messages, and a log line is one line
  # (LOG-2), so it is a control message of its own and not a line.
  defp reply(state, {:messages, messages}) do
    request(state, "llm", "request, #{length(messages)} messages", messages, %{
      tools: Tools.offered(state.tool_settings)
    })
  end

  # VIEW-2, PROV-16: what the model thought is the page's reasoning block for
  # this turn, piece by piece, and it is gathered for the one line the session
  # keeps (CONV-13). It is never the reply, so nothing of it is spoken (PIPE-11).
  defp reply(state, {:reasoning, text}) do
    notify(state, {:reasoning, %{text: text}})
    %{state | reasoning: state.reasoning <> text}
  end

  defp reply(state, {:delta, text}) do
    state = flush_reasoning(state)
    notify(state, {:reply, %{text: text}})
    figures = stage_figures(:llm, state) |> Map.merge(characters(text))
    log(state, "llm", "reply", inspect(text), figures)
  end

  defp reply(state, {:clause, text}) do
    figures = stage_figures(:llm, state) |> Map.merge(characters(text))

    state
    |> log("llm", "clause", inspect(text), figures)
    |> write("reply", %{text: text, characters: String.length(text)})
  end

  # What a clause's audio is in milliseconds: its bytes at the call's own rate,
  # 32 of them to the millisecond at 16 kHz PCM16 (LOG-9).
  defp reply(state, {:spoken, text, bytes}) do
    per_ms = div(2 * state.sample_rate, 1000)

    figures =
      stage_figures(:tts, state)
      |> Map.merge(characters(text))
      |> Map.merge(%{bytes: bytes, audio_ms: div(bytes, per_ms)})

    state
    |> log("tts", "tts", "spoken #{inspect(text)}, #{bytes} bytes", figures)
    |> record_clause(text, bytes)
  end

  defp reply(state, {:tool_call, call}) do
    state = flush_reasoning(state)
    notify(state, {:tool, %{name: call.name, arguments: call.arguments}})
    figures = stage_figures(:llm, state) |> Map.merge(%{name: call.name})

    state
    |> log("llm", "tool", "call #{call.name}", figures)
    |> write("tool_call", %{id: call.id, name: call.name, arguments: call.arguments})
  end

  # LOG-1: what the tool answered and how long it took — a line of its own, so
  # the page shows what a turn did rather than only what it asked for.
  defp reply(state, {:tool_result, %{id: id, name: name, ms: ms, result: result}}) do
    figures = stage_figures(:llm, state) |> Map.merge(%{name: name, ms: ms})

    state
    |> log("llm", "tool", "result #{name}, #{ms} ms: #{inspect(result)}", figures)
    |> write("tool_result", %{id: id, name: name, ms: ms, result: result})
  end

  # LAT-4: a stage that took longer than its own budget is measured and logged,
  # and nothing else happens — a stage over its budget is what the call wanted
  # to know, not a failure.
  defp reply(state, {:stage, stage, ms}) do
    state = write(state, "timing", %{stage: to_string(stage), ms: ms})

    state =
      record(state, %{
        source: to_string(stage),
        kind: "timing",
        text: "#{stage} took #{ms} ms",
        figures: stage_figures(stage, state) |> Map.merge(%{stage: to_string(stage), ms: ms})
      })

    case Pipeline.violation(stage, state.turn, ms, state.voice) do
      {:over, text} ->
        Logger.warning(text)
        log(state, "call", "violation", text)

      :ok ->
        state
    end
  end

  defp reply(state, {:error, reason}) do
    state = flush_reasoning(state)
    notify(state, {:error, reason})

    state
    |> log("call", "error", inspect(reason), %{reason: inspect(reason)})
    |> write("error", %{reason: inspect(reason)})
  end

  # ASYNC-2, ASYNC-3: the turn answered the model that a task has started; the
  # call starts it, under itself.
  defp reply(state, {:task_start, call, tool}), do: start_task(state, call, tool)

  defp reply(state, {:done, _reason}), do: flush_reasoning(state)
  defp reply(state, _event), do: state

  # What the speech-to-text stage's final request took: from asking to the
  # final hypothesis it produced (LAT-4).
  defp measure_stt(state) do
    case state.stamps[:stt_request_at] do
      nil -> state
      at -> reply(state, {:stage, :stt, now() - at})
    end
  end

  ## the level of the inbound audio (LAB-24)

  # One sample per `:trace_sample_ms` of inbound audio, for the page that asked
  # for them: the loudest level of the frames the window covers, how many frames
  # that is, and when the window's first frame arrived. The level is the one the
  # detector has just measured (LOG-3), and the window is counted from each
  # frame's own length rather than from a configured frame size, because the
  # transport allows frames up to 100 ms (XPORT-2). A sample is a message to the
  # socket like any other control event (LOG-4): the audio is neither delayed nor
  # read again, and nothing waits on it (LAB-29, LAT-1, LAT-2).
  defp measure_level(%{levels?: false} = state, _frame), do: state

  defp measure_level(state, frame) do
    window = state.level_window

    window = %{
      frames: window.frames + 1,
      ms: window.ms + div(byte_size(frame) * 1000, 2 * state.sample_rate),
      peak: max(window.peak, VAD.level(state.vad)),
      at: window.at || now()
    }

    if window.ms >= state.trace_sample_ms do
      notify(state, {:levels, %{samples: [sample(window, state)]}})
      %{state | level_window: empty_window()}
    else
      %{state | level_window: window}
    end
  end

  # The tail of a call: the window still open when the call closes is short, and
  # a trace that stopped one `:trace_sample_ms` before the end would not show it.
  # A window with no frames in it is never sent.
  defp flush_levels(%{level_window: %{frames: 0}} = state), do: state

  defp flush_levels(state) do
    notify(state, {:levels, %{samples: [sample(state.level_window, state)]}})
    %{state | level_window: empty_window()}
  end

  defp sample(window, state) do
    %{at: max(window.at - state.started_at, 0), level: window.peak, frames: window.frames}
  end

  defp empty_window, do: %{frames: 0, ms: 0, peak: 0.0, at: nil}

  ## bookkeeping

  # SESS-8, SESS-10, SESS-11: what a call belongs to. An id continues that
  # session, `:none` is a call that belongs to none (a lab page's, REC-1), and a
  # call started for neither begins a session of its own. A call asked to
  # continue a session that is not there is refused, rather than quietly
  # beginning a different conversation under an id the page is holding.
  defp resolve_session(nil), do: {:ok, Session.begin()}
  defp resolve_session(:none), do: {:ok, nil}

  defp resolve_session(id) when is_binary(id) do
    if Session.exists?(id), do: {:ok, id}, else: {:stop, {:no_session, id}}
  end

  defp resolve_session(other), do: {:stop, {:no_session, other}}

  defp notify_state(state) do
    notify(state, {:state, state.state})

    state
    |> log("call", "state", to_string(state.state), %{to: to_string(state.state)})
    |> write("state", %{to: to_string(state.state)})
  end

  defp notify(%{socket: socket}, event) when is_pid(socket), do: send(socket, {:voice, event})
  defp notify(_state, _event), do: :ok

  # One line of the session's transcript (CONV-2, CONV-3, CONV-8, CONV-9): the
  # event, written as it happens, and kept with this turn's lines, which is what
  # the turns after it are asked with (CONV-4, CONV-7). A call that belongs to no
  # session writes none (REC-1), and a line is a file append on the call's own
  # process rather than a message to another one, so nothing of the call's waits
  # on it (LAT-1).
  defp write(%{session: nil} = state, _kind, _fields), do: state

  defp write(state, kind, fields) do
    line = transcript_line(state, kind, fields)
    %{state | turn_lines: state.turn_lines ++ [line]}
  end

  # A line written to the transcript but not kept with this turn's: a
  # background result, which joins the lines of the turn that takes it
  # (ASYNC-5, ASYNC-7). A call that belongs to no session writes none.
  defp transcript_line(%{session: nil}, _kind, _fields), do: nil

  defp transcript_line(state, kind, fields) do
    line = Session.line(state.id, now() - state.started_at, kind, fields)
    Session.append(state.session, line)
    line
  end

  # A turn is over when the next one starts, whatever ended it — its own end, a
  # barge-in, the call (SESS-3) — and its lines are then the context the turns
  # after it are asked with (CONV-4, CONV-7).
  defp close_turn(state) do
    state = flush_reasoning(state)
    %{state | history: state.history ++ Pipeline.history(state.turn_lines), turn_lines: []}
  end

  # CONV-13, REC-15: the reasoning of a turn, written once: the transcript's one
  # line with its text, and the record's own line. It is written when the
  # reasoning is over — the reply's first text, a tool asked for, the end of the
  # stream, or the end of the turn — and a turn in which the model reasoned
  # nothing writes no line at all.
  defp flush_reasoning(%{reasoning: ""} = state), do: state

  defp flush_reasoning(state) do
    text = state.reasoning
    characters = String.length(text)

    state
    |> Map.put(:reasoning, "")
    |> write("reasoning", %{text: text, characters: characters})
    |> record(%{
      source: "llm",
      kind: "reasoning",
      text: text,
      figures: stage_figures(:llm, state) |> Map.merge(%{characters: characters})
    })
  end

  # The stages a call runs, with the provider, the model and — for synthesis —
  # the voice of each (PROV-6): what the transcript's first line says the call
  # was (CONV-2).
  defp stages_figure(state) do
    Map.new(state.stages, fn stage -> {stage, stage_figures(stage, state)} end)
  end

  defp reason_text(reason) when is_atom(reason), do: to_string(reason)
  defp reason_text(reason), do: inspect(reason)

  # One line per event for the page's log (LOG-1, LOG-2), carrying the source of
  # its event (LOG-8) and the figures that event is about (LOG-9). Every figure
  # comes from the event itself or from the settings the stage was started with
  # (PROV-6): this is a stash of numbers, never a second reading of the audio,
  # and nothing waits on it — it is a message to the socket like any other
  # control event (LOG-4).
  defp log(state, source, kind, text, figures \\ %{}) do
    notify(state, {:log, CallLog.line(state.started_at, source, kind, text, figures)})
    record(state, %{source: source, kind: kind, text: text, figures: figures})
  end

  # TURN-18: what the gate made of a reply, once, when the reply ends — the
  # estimate it ran with and how much of what came in it counted as the
  # assistant's own voice, which is the figure a room is read from when a page's
  # echo cancellation turns out not to be running.
  defp log_echo(state) do
    %{estimate: estimate, own_frames: frames, loudest: loudest} = Echo.summary(state.echo)

    state =
      log(state, "detector", "echo", "echo gate: #{frames} frames of own audio", %{
        estimate: estimate,
        own_frames: frames,
        loudest: loudest
      })

    %{state | echo: Echo.reset(state.echo)}
  end

  # One event of the record (REC-6): the source, kind, text and figures of the
  # line the page shows, with the audio the event is about when it has one
  # (REC-7). The record's lines are the log's, and an event the page has no line
  # for — the prompt the model was asked with, a stage's measured time — is
  # written here and nowhere else.
  defp record(%{rec: nil} = state, _event), do: state

  defp record(state, event) do
    event = Map.put(event, :ms, now() - state.started_at)
    Recording.event(state.rec, Map.put(event, :audio, event[:audio] || event[:figures][:audio]))
    state
  end

  # The call's record (REC-1, REC-3): what it was given and produced, its
  # events, and the stages it ran. A call that belongs to no session has none
  # (REC-1), and a record that cannot be opened is a line rather than a call
  # that fails (REC-12).
  defp open_record(%{session: nil} = state), do: state

  defp open_record(state) do
    opts = [
      session: state.session,
      call: state.id,
      started_at: state.started_at,
      sample_rate: state.sample_rate,
      stages:
        [
          stt: state.stt_settings,
          llm: state.llm_settings,
          tts: state.tts_settings
        ]
        |> Enum.filter(fn {stage, _settings} -> stage in state.stages end)
    ]

    case Recording.start(self(), opts) do
      {:ok, rec} ->
        %{state | rec: rec}

      {:error, :off} ->
        state

      {:error, reason} ->
        Logger.warning("call #{state.id}: no record, #{inspect(reason)}")

        state
        |> log("call", "error", "record failed: #{inspect(reason)}", %{reason: inspect(reason)})
        |> write("error", %{stage: "record", reason: inspect(reason)})
    end
  end

  # REC-4, REC-5: the frames as they go past, and how much of the call's audio
  # each direction has written — which is what puts an event about audio at its
  # place in the stored audio (REC-7).
  defp record_audio(%{rec: nil} = state, _direction, _frame), do: state

  defp record_audio(state, :in, frame) do
    Recording.audio(state.rec, :in, frame)
    %{state | in_bytes: state.in_bytes + byte_size(frame)}
  end

  defp record_audio(state, :out, frame) do
    Recording.audio(state.rec, :out, frame)

    %{
      state
      | out_bytes: state.out_bytes + byte_size(frame),
        turn_audio_from: state.turn_audio_from || state.out_bytes
    }
  end

  # REC-7: the range of the input a speech-to-text request was given — from
  # where its utterance's audio begins to the audio written when the request was
  # made. A call with no record has no audio to point into, so its line carries
  # no range.
  defp input_range(figures, %{rec: nil}), do: figures

  defp input_range(figures, state) do
    Map.merge(figures, %{audio: %{input: %{from: state.utterance_from, to: state.in_bytes}}})
  end

  defp buffer_bytes(buffer), do: Enum.reduce(buffer, 0, &(byte_size(&1) + &2))

  # A turn's audio is the utterance's, so what the record is told about it is
  # reset where the utterance ends — whether it finished or was cancelled
  # (REC-7).
  defp reset_audio(state), do: %{state | turn_audio_from: nil, clause_to: nil}

  # REC-7: the range of the output a clause produced — where the clause before
  # it ended, and its own bytes from there. The frames of a clause are written
  # behind its synthesis, so a turn cut short leaves the file shorter than its
  # last clause's range says (REC-13).
  defp record_clause(%{rec: nil} = state, _text, _bytes), do: state

  defp record_clause(state, text, bytes) do
    from = state.clause_to || state.turn_audio_from || state.out_bytes

    state
    |> record(%{
      source: "tts",
      kind: "audio",
      text: text,
      figures: %{text: text, bytes: bytes},
      audio: %{output: %{from: from, to: from + bytes}}
    })
    |> Map.put(:clause_to, from + bytes)
  end

  # HEAR-5, HEAR-14: the switch is settled before it is taken — the choice
  # configuration offers for speech to text (LAB-7), and the provider asked
  # whether it could transcribe now (HEAR-6) — so that a recogniser this call
  # cannot hear with is refused here rather than at the utterance after it. It
  # runs in a process of its own: the question reaches a service on this machine,
  # and nothing of the call's audio path waits for that (LAT-1).
  defp check_hearing(state, from, choice) do
    call = self()
    given = state.stt_given

    {:ok, _pid} =
      Task.start(fn -> send(call, {:hearing_settled, from, settle_hearing(choice, given)}) end)

    state
  end

  defp settle_hearing(choice, given) do
    case Lab.stage_choice(:stt, choice) do
      {:ok, settings} when settings != nil ->
        available_hearing(settings, vendor_name(choice), given)

      {:ok, nil} ->
        {:error, "no recogniser was named: name a vendor and its model"}

      {:error, message} ->
        {:error, message}
    end
  end

  # HEAR-6: the answer is the check — a provider that could not transcribe now is
  # refused with its own message, and nothing is opened and no audio transcribed
  # to find that out (PROV-17).
  defp available_hearing(choice, vendor, given) do
    settings = switched_stt_settings(choice, given)

    case STT.available(settings[:provider], settings) do
      :ok -> {:ok, vendor, settings}
      {:error, message} -> {:error, message}
    end
  end

  # The settings a switch gives the stage: the choice's provider and model, under
  # that provider's own defaults and over what the caller gave the call that is no
  # vendor's own — a test's in-process plug (PROV-14, HARNESS-5). The vendor the
  # call started with is not among them: its address, its key and its model reach
  # no other, and the provider the switch names brings its own, or is the
  # configured one and is given its configuration as it stands.
  defp switched_stt_settings(choice, given) do
    given = Keyword.drop(given, [:provider, :model, :api_key, :url])

    :stt
    |> Providers.settings(choice[:provider])
    |> Keyword.merge(given)
    |> Keyword.merge(choice)
  end

  # HEAR-1, HEAR-2, HEAR-11: the switch is taken — what the next utterance is
  # opened with, and the line that names it. The utterance in flight is left
  # alone: its own stage goes on with the provider it was opened with, and its
  # lines go on naming that one (HEAR-3).
  defp hearing_settled(state, {:ok, vendor, settings}) do
    # LAT-9: the share the call is held to moves with the recogniser, since what a
    # final costs is the new provider's own answer.
    state = %{
      state
      | stt_settings: settings,
        stt_provider: settings[:provider],
        voice:
          voice_settings(
            %{stt: settings, llm: state.llm_settings, tts: state.tts_settings},
            state.voice_given
          )
    }

    text = hearing_text(vendor, settings)
    state = log(state, "stt", "stt", text, stage_figures(settings))

    {{:ok, "Now " <> text <> "."}, state}
  end

  # HEAR-6, HEAR-12: nothing changed, and the call says why — the provider it had
  # is the one it goes on hearing with, and the line is an error's because the
  # switch did not happen.
  defp hearing_settled(state, {:error, message}) do
    state =
      log(
        state,
        "stt",
        "error",
        "hearing not changed: #{message}",
        stage_figures(state.stt_settings)
      )

    {{:error, message}, state}
  end

  defp hearing_text(vendor, settings),
    do: "hearing with #{vendor}: #{settings[:model]}"

  # HEAR-15, HEAR-16: what the call hears with now, then one line per vendor
  # configuration offers for speech to text. Short on purpose — a result is what
  # the model reads and what a voice may have to say out loud (TOOL-8) — and it
  # names only what a switch would accept, since both read the same configuration.
  defp hearings_text(state) do
    current =
      "Now hearing with #{tools_vendor(:stt, state.stt_settings[:provider])}: " <>
        to_string(state.stt_settings[:model])

    now =
      Enum.map_join(Lab.pickable(:stt), "\n", fn vendor ->
        "#{vendor.name}: #{Enum.join(vendor.models, ", ")}"
      end)

    current <> "\n" <> now
  end

  # VOICE-3, VOICE-12: the switch is settled before it is taken — the choice
  # configuration offers for synthesis (LAB-7), and the provider opened once, so
  # that a voice this call cannot speak with is refused here rather than at the
  # clause after it. It runs in a process of its own: opening a stage asks a
  # vendor for its key or a service on this machine whether it is there, and
  # nothing of the call's audio path waits for that (LAT-1).
  defp check_voice(state, from, choice) do
    call = self()
    given = state.tts_given

    {:ok, _pid} =
      Task.start(fn -> send(call, {:voice_settled, from, settle_voice(choice, given)}) end)

    state
  end

  defp settle_voice(choice, given) do
    case Lab.stage_choice(:tts, choice) do
      {:ok, settings} when settings != nil -> open_voice(settings, vendor_name(choice), given)
      {:ok, nil} -> {:error, "no voice was named: name a vendor and its model"}
      {:error, message} -> {:error, message}
    end
  end

  # VOICE-4: the opening is the check — a stage that opened is one this call can
  # speak with, and one that did not is refused with its provider's own message.
  # The probe is no clause's stage, so it is closed at once and nothing is asked
  # of it.
  defp open_voice(choice, vendor, given) do
    settings = switched_settings(choice, given)

    case TTS.open(settings[:provider], self(), make_ref(), settings) do
      {:ok, stream} ->
        TTS.close(stream)
        {:ok, vendor, settings}

      {:error, message} ->
        {:error, message}
    end
  end

  # The settings a switch gives the stage: the choice's provider, model and
  # voice, under that provider's own defaults and over what the caller gave the
  # call that is no vendor's own — a test's in-process plug (PROV-14, HARNESS-5).
  # The vendor the call started with is not among them: its address, its key, its
  # model and its voice reach no other, and the provider the switch names brings
  # its own, or is the configured one and is given its configuration as it stands.
  defp switched_settings(choice, given) do
    given = Keyword.drop(given, [:provider, :model, :voice, :api_key, :url])

    :tts
    |> Providers.settings(choice[:provider])
    |> Keyword.merge(given)
    |> Keyword.merge(choice)
  end

  # The vendor as the choice named it, which `Lab.stage_choice/2` has just found
  # in what configuration offers — so it is a name and not a module to read out
  # (VOICE-9).
  defp vendor_name(choice) when is_map(choice),
    do: Map.get(choice, "vendor") || Map.get(choice, :vendor)

  defp vendor_name(choice) when is_list(choice), do: choice |> Map.new() |> vendor_name()
  defp vendor_name(_choice), do: nil

  # VOICE-1, VOICE-2, VOICE-9: the switch is taken — the call's stage from here
  # on, the reply in flight handing its own stage the same one, and the line that
  # names it.
  defp voice_settled(state, {:ok, vendor, settings}) do
    # LAT-9: the share the call is held to moves with the voice, since what a
    # clause costs is the new provider's own answer.
    state = %{
      state
      | tts_settings: settings,
        tts_provider: settings[:provider],
        voice:
          voice_settings(
            %{stt: state.stt_settings, llm: state.llm_settings, tts: settings},
            state.voice_given
          )
    }

    # A reply already speaking is told, so that its next clause is the new
    # voice's; the clause in flight finishes with the one before it (VOICE-2).
    if state.utterance_pid, do: Utterance.voice(state.utterance_pid, settings)

    text = voice_text(vendor, settings)
    state = log(state, "tts", "voice", text, stage_figures(:tts, state))

    {{:ok, "Now " <> text <> "."}, state}
  end

  # VOICE-4, VOICE-10: nothing changed, and the call says why — the provider it
  # had is the one it goes on speaking with, and the line is an error's because
  # the switch did not happen.
  defp voice_settled(state, {:error, message}) do
    state =
      log(state, "tts", "error", "voice not changed: #{message}", stage_figures(:tts, state))

    {{:error, message}, state}
  end

  # VOICE-13, VOICE-14: the voice the call speaks with now, then one line per
  # vendor configuration offers for synthesis. Short on purpose — a result is what
  # the model reads and what a voice may have to say out loud (TOOL-8) — and it
  # names only what a switch would accept, since both read the same configuration.
  defp voices_text(state) do
    current =
      "Now speaking with #{tools_vendor(state.tts_settings[:provider])}: " <>
        voice_name(state.tts_settings)

    now =
      Enum.map_join(Lab.pickable(:tts), "\n", fn vendor ->
        "#{vendor.name}: #{Enum.join(vendor.models, ", ")}" <>
          case vendor.voices do
            [] -> ""
            voices -> " — voices #{Enum.join(voices, ", ")}"
          end
      end)

    current <> "\n" <> now
  end

  # A vendor as configuration names it, for a stage the call was started with
  # rather than switched to: the module it was given, read back as its name.
  defp tools_vendor(provider), do: tools_vendor(:tts, provider)

  defp tools_vendor(stage, provider) do
    case Enum.find(Lab.pickable(stage), &(&1.provider == provider)) do
      # A provider configuration does not list is named by its own module, which
      # is all there is to call it by — a test's fake, or a lab page's.
      nil -> provider |> inspect() |> String.split(".") |> List.last()
      vendor -> vendor.name
    end
  end

  defp voice_name(settings) do
    if settings[:voice] in [nil, settings[:model]],
      do: to_string(settings[:model]),
      else: "#{settings[:model]}, voice #{settings[:voice]}"
  end

  defp voice_text(vendor, settings), do: "speaking with #{vendor}: #{voice_name(settings)}"

  # The provider, the model and — for synthesis — the voice a stage is running
  # with (LOG-9, PROV-6): the settings the call started that stage with, kept on
  # the state, so a line about the stage costs no lookup, and a stage the call
  # never started contributes nothing to the line.
  # HEAR-3: while a stream is open its figures are the settings it was opened
  # with, so a switch that lands mid-utterance does not rename what was heard
  # before it (LOG-9).
  defp stage_figures(:stt, %{stt_open: settings}) when settings != nil,
    do: stage_figures(settings)

  defp stage_figures(:stt, state), do: stage_figures(state.stt_settings)
  defp stage_figures(:llm, state), do: stage_figures(state.llm_settings)
  defp stage_figures(:tts, state), do: stage_figures(state.tts_settings)

  # A stage that is not a provider of the call's — the tool round, which has a
  # budget of its own (TOOL-6) — has no provider to name.
  defp stage_figures(_stage, _state), do: %{}

  defp stage_figures(settings) do
    %{
      provider: provider_figure(settings[:provider]),
      model: settings[:model],
      voice: settings[:voice]
    }
    |> Enum.reject(fn {_key, value} -> is_nil(value) end)
    |> Map.new()
  end

  # A module's name is a string in a message, and a stage that was never started
  # has no provider to name.
  defp provider_figure(nil), do: nil
  defp provider_figure(provider), do: inspect(provider)

  defp characters(text), do: %{characters: String.length(text)}

  # A hypothesis's figures (LOG-9): which one it was, what it heard, and how
  # long that is.
  defp hypothesis(kind, text),
    do: Map.merge(%{hypothesis: kind, transcript: text}, characters(text))

  defp stamp(state, key), do: %{state | stamps: Map.put(state.stamps, key, now())}

  defp now, do: System.monotonic_time(:millisecond)

  defp first_audio_ms(state) do
    with end_at when end_at != nil <- state.stamps[:speech_end_at],
         first_at when first_at != nil <- state.stamps[:first_audio_at] do
      first_at - end_at
    else
      _ -> nil
    end
  end

  defp arm_idle(state) do
    if state.idle_timer, do: Process.cancel_timer(state.idle_timer)

    timer =
      if state.idle_timeout_ms,
        do: Process.send_after(self(), :idle_timeout, state.idle_timeout_ms)

    %{state | idle_timer: timer}
  end
end
