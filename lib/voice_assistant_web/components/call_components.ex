defmodule VoiceAssistantWeb.CallComponents do
  @moduledoc """
  The call panel the main page and a session's page both show (SESS-12,
  SESS-16): the microphone that starts a call, the text box a message is typed
  in (SESS-17), what the session has said so far, this call's own conversation,
  and the call's log.

  One panel rather than two, because the two pages differ in which session they
  show and not in what a call is — the main page shows the session last used,
  and a session's page the one it is named by (SESS-12, SESS-16).
  """

  use VoiceAssistantWeb, :html

  alias VoiceAssistant.Session

  attr :session, :map, default: nil
  attr :turns, :list, default: []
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

      <p class="mt-6 text-xs leading-5 text-base-content/50">
        <%= if @session do %>
          Continuing this session. What it has already said is below; what is said
          now is kept with it ({Session.data_dir()}).
        <% else %>
          No session yet. Say something — or type it — and one begins, kept under {Session.data_dir()}.
        <% end %>
      </p>

      <div :if={@turns != []} class="mt-6" id="call-history">
        <p class="text-xs font-semibold tracking-tight text-base-content/60">
          Earlier in this session
        </p>
        <div class="mt-2 space-y-1 text-sm leading-6 text-base-content/70">
          <%= for {who, text} <- @turns do %>
            <p>
              <span class="text-base-content/40">{if who == :user, do: "you", else: "assistant"}:</span>
              {text}
            </p>
          <% end %>
        </div>
      </div>

      <p
        id="call-transcript"
        class="mt-6 min-h-16 whitespace-pre-wrap text-sm leading-6 text-base-content/80"
      >
      </p>

      <form id="call-form" class="mt-4 flex flex-wrap items-center gap-2">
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

      <pre
        id="call-log"
        data-lines={@call_log_lines}
        class="mt-4 h-64 overflow-auto rounded-box bg-base-300 p-3 font-mono text-xs leading-5 whitespace-pre-wrap text-base-content/70"
      >
      </pre>
    </div>
    """
  end
end
