defmodule VoiceAssistantWeb.SecureHeaders do
  @moduledoc """
  The pages' framing policy (specs/embedding.md, EMBED-1 to EMBED-3).

  Phoenix' `:put_secure_browser_headers` sets
  `base-uri 'self'; frame-ancestors 'self'`, which refuses Elia's frame — so the
  policy is written here, with only `frame-ancestors` widened by the origins
  configured in `:frame_ancestors` (EMBED-2). The pipeline calls this plug
  before Phoenix' own, which sets a header only when it is not there yet, so
  everything else Phoenix sets still reaches the response (EMBED-3).
  """

  @behaviour Plug

  import Plug.Conn

  # What Elia's page is when the environment names nothing (EMBED-2).
  @default_origins ["https://elia.wolk.run"]

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(conn, _opts) do
    put_resp_header(conn, "content-security-policy", policy(origins()))
  end

  @doc """
  The origins a page may be framed by (EMBED-2): `:frame_ancestors`, which
  `config/runtime.exs` reads from the environment.
  """
  @spec origins() :: [String.t()]
  def origins do
    :voice_assistant
    |> Application.get_env(:frame_ancestors, @default_origins)
    |> List.wrap()
  end

  @doc """
  The policy a page is served with (EMBED-1, EMBED-3): Phoenix' own, with the
  configured origins added to `frame-ancestors`.
  """
  @spec policy([String.t()]) :: String.t()
  def policy(origins) do
    "base-uri 'self'; frame-ancestors 'self'" <>
      Enum.map_join(origins, "", &" #{&1}") <> ";"
  end
end
