defmodule VoiceAssistantWeb.CallComponents do
  @moduledoc """
  The call panel the main page and a session's page both show (SESS-12,
  SESS-16): the microphone that starts a call, the text box a message is typed
  in (SESS-17), the session's conversation, and the engine room behind it.

  One panel rather than two, because the two pages differ in which session they
  show and not in what a call is — the main page shows the session last used,
  and a session's page the one it is named by (SESS-12, SESS-16).

  The conversation is a block per turn with the detail folded away under the
  turn it belongs to (`specs/conversation-view.md`): the model's reasoning when
  it gave any (VIEW-2) and the events of the call while that turn was the turn
  (VIEW-3). What a call did before its first turn and after its last is the
  call's own block, above and below the turns (VIEW-4), and one switch opens
  every folded block at once (VIEW-6).
  """

  use VoiceAssistantWeb, :html

  alias VoiceAssistant.Session

  attr :session, :map, default: nil
  attr :conversation, :list, default: []
  attr :call_log_lines, :integer, required: true

  def call_panel(assigns) do
    ~H"""
    <div id="call" class="mt-8 rounded-box bg-base-200 p-6" data-session={@session && @session.id}>
      <div class="flex flex-wrap items-center gap-4">
        <button id="call-mic" type="button" class="btn btn-primary">Enable microphone</button>
        <span id="call-state" class="badge badge-ghost">idle</span>
        <span id="call-timing" class="text-sm text-base-content/60"></span>
      </div>

      <div class="mt-6 h-2 w-full overflow-hidden rounded-box bg-base-300">
        <div id="call-level" class="h-full w-0 bg-primary transition-[width] duration-75"></div>
      </div>

      <form id="call-form" class="mt-6 flex flex-wrap items-center gap-2">
        <label class="sr-only" for="call-text">Type a message</label>
        <input
          id="call-text"
          type="text"
          class="input input-bordered flex-1"
          placeholder="Type a message instead of speaking"
          autocomplete="off"
        />
        <button id="call-send" type="submit" class="btn btn-primary">Send</button>
      </form>

      <p class="mt-6 text-xs leading-5 text-base-content/50">
        <%= if @session do %>
          Continuing this session. What it has already said is below; what is said
          now is kept with it ({Session.data_dir()}).
        <% else %>
          No session yet. Say something — or type it — and one begins, kept under {Session.data_dir()}.
        <% end %>
      </p>

      <div class="mt-6 flex flex-wrap items-center justify-between gap-2">
        <p class="text-xs font-semibold tracking-tight text-base-content/60">Conversation</p>
        <button
          id="call-fold-all"
          type="button"
          class="btn btn-xs btn-ghost"
          aria-expanded="false"
        >
          Open all details
        </button>
      </div>

      <div
        id="call-transcript"
        class="mt-2 space-y-3 text-sm leading-6 text-base-content/80"
        data-lines={@call_log_lines}
      >
        <%= for call <- @conversation do %>
          <.call_events :if={call.before != []} events={call.before} label="call start" />
          <%= for turn <- call.turns do %>
            <.turn turn={turn} />
          <% end %>
          <.call_events :if={call.after != []} events={call.after} label="call end" />
        <% end %>
        <div id="call-live" data-call={@session && @session.id} class="space-y-3"></div>
      </div>
    </div>
    """
  end

  # VIEW-1: what the user said and the reply it was answered with, as they were
  # said (VIEW-8): no line of a block is mixed into a turn's text.
  attr :turn, :map, required: true

  def turn(assigns) do
    ~H"""
    <section class="rounded-box bg-base-300 px-3 py-2" data-turn="1">
      <p class="whitespace-pre-wrap">
        <span class="text-base-content/40">{who(@turn)}:</span>
        {@turn.text}
      </p>
      <p :if={@turn.reply != ""} class="mt-1 whitespace-pre-wrap">
        <span class="text-base-content/40">assistant:</span>
        {@turn.reply}
      </p>
      <details
        :if={@turn.reasoning != ""}
        class="mt-2 rounded-box bg-base-200 px-2 py-1"
        data-block="reasoning"
      >
        <summary class="cursor-pointer text-xs font-semibold tracking-tight text-base-content/50">
          reasoning · {String.length(@turn.reasoning)} characters
        </summary>
        <p class="mt-2 whitespace-pre-wrap text-xs leading-5 text-base-content/60">
          {@turn.reasoning}
        </p>
      </details>
      <details
        :if={@turn.events != []}
        class="mt-2 rounded-box bg-base-200 px-2 py-1"
        data-block="events"
      >
        <summary class="cursor-pointer text-xs font-semibold tracking-tight text-base-content/50">
          events · {length(@turn.events)} of this turn
        </summary>
        <ol class="mt-2 space-y-1">
          <.event :for={event <- @turn.events} event={event} />
        </ol>
      </details>
    </section>
    """
  end

  # VIEW-4: the events a call emitted before its first turn, and from its end
  # onwards, are the call's own block rather than any turn's.
  attr :events, :list, required: true
  attr :label, :string, required: true

  def call_events(assigns) do
    ~H"""
    <section class="rounded-box bg-base-300 px-3 py-2" data-call-block={@label}>
      <details class="rounded-box bg-base-200 px-2 py-1" data-block="events">
        <summary class="cursor-pointer text-xs font-semibold tracking-tight text-base-content/50">
          {@label} · {length(@events)} events
        </summary>
        <ol class="mt-2 space-y-1">
          <.event :for={event <- @events} event={event} />
        </ol>
      </details>
    </section>
    """
  end

  # One event of the call's log (VIEW-3): when it happened, its source, its kind
  # and its text, as the record kept them (REC-6).
  attr :event, :map, required: true

  def event(assigns) do
    ~H"""
    <li class="font-mono text-[11px] leading-5 text-base-content/60">
      <span class="text-base-content/40">{elapsed(@event)}</span>
      <span class="badge badge-ghost badge-xs">{@event["source"]}</span>
      <span class="text-base-content/50">{@event["kind"]}</span>
      {@event["text"]}
    </li>
    """
  end

  defp who(%{input: "task"}), do: "background"
  defp who(_turn), do: "you"

  # How long into the call the event happened: the record and the transcript
  # both keep it (REC-6, CONV-8), and a line without one says nothing.
  defp elapsed(%{"ms" => ms}) when is_integer(ms), do: "+" <> seconds(ms)
  defp elapsed(_event), do: ""

  defp seconds(ms) when ms < 1000, do: "#{ms} ms"
  defp seconds(ms), do: "#{:erlang.float_to_binary(ms / 1000, decimals: 1)} s"
end
