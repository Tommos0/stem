defmodule VoiceAssistantWeb.EmbeddingTest do
  @moduledoc """
  The framing policy of the pages (specs/embedding.md, EMBED-1 to EMBED-3).

  Elia's page frames a call panel of Stem's, which Phoenix' default policy —
  `frame-ancestors 'self'` — refuses, so who may frame a page is this app's own
  answer. It is tested here against the real browser pipeline, and the list of
  origins against the configuration the boot reads.
  """
  use VoiceAssistantWeb.ConnCase

  alias VoiceAssistant.Lab
  alias VoiceAssistant.Session

  @runtime Path.expand("../../config/runtime.exs", __DIR__)

  setup do
    original = Application.get_env(:voice_assistant, :frame_ancestors)
    framed = System.get_env("FRAME_ANCESTORS")

    on_exit(fn ->
      if original do
        Application.put_env(:voice_assistant, :frame_ancestors, original)
      else
        Application.delete_env(:voice_assistant, :frame_ancestors)
      end

      if framed,
        do: System.put_env("FRAME_ANCESTORS", framed),
        else: System.delete_env("FRAME_ANCESTORS")
    end)

    :ok
  end

  # EMBED-1: the origins the app is configured with are the ones a page lets
  # frame it, beside 'self', and one that is not configured does not appear.
  test "a page names 'self' and the configured origins as its frame ancestors (EMBED-1)", %{
    conn: conn
  } do
    put_origins(["https://elia.wolk.run", "https://elsewhere.example"])

    policy =
      conn
      |> get(~p"/")
      |> get_resp_header("content-security-policy")
      |> List.first()

    assert policy =~ "frame-ancestors 'self' https://elia.wolk.run https://elsewhere.example;"
    refute policy =~ "https://not-configured.example"
  end

  # EMBED-1: the policy is on every page the browser pipeline serves, not only
  # the main one.
  test "every page the browser pipeline serves carries it (EMBED-1)", %{conn: conn} do
    put_origins(["https://elia.wolk.run"])
    lab = List.first(Lab.pages()).id

    for path <- [~p"/", ~p"/sessions/#{Session.begin()}", ~p"/lab/#{lab}"] do
      policy =
        conn
        |> get(path)
        |> get_resp_header("content-security-policy")
        |> List.first()

      assert policy =~ "frame-ancestors 'self' https://elia.wolk.run;", "#{path} carried none"
    end
  end

  # EMBED-2: a page the configuration frames by nobody but Stem itself says only
  # 'self'.
  test "nothing configured frames a page by Stem itself alone (EMBED-2)", %{conn: conn} do
    put_origins([])

    assert conn
           |> get(~p"/")
           |> get_resp_header("content-security-policy")
           |> List.first() == "base-uri 'self'; frame-ancestors 'self';"
  end

  # EMBED-2: the boot reads the list from FRAME_ANCESTORS, Elia's page when it
  # is not named, and nothing when it is named empty.
  test "the environment's list is what a page is framed by (EMBED-2)" do
    assert origins_from(nil) == ["https://elia.wolk.run"]

    assert origins_from("https://elia.wolk.run, https://elsewhere.example") ==
             ["https://elia.wolk.run", "https://elsewhere.example"]

    assert origins_from("") == []
  end

  # EMBED-3: only frame-ancestors is widened — base-uri stays 'self' and the
  # other headers Phoenix sets are still sent.
  test "the rest of Phoenix' policy and headers are untouched (EMBED-3)", %{conn: conn} do
    put_origins(["https://elia.wolk.run"])
    conn = get(conn, ~p"/")

    assert get_resp_header(conn, "content-security-policy") |> List.first() =~
             "base-uri 'self';"

    assert get_resp_header(conn, "referrer-policy") == ["strict-origin-when-cross-origin"]
    assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
    assert get_resp_header(conn, "x-permitted-cross-domain-policies") == ["none"]
  end

  defp put_origins(origins), do: Application.put_env(:voice_assistant, :frame_ancestors, origins)

  # What config/runtime.exs makes of an environment naming `value` (or of one
  # that names nothing, for nil).
  defp origins_from(value) do
    if value,
      do: System.put_env("FRAME_ANCESTORS", value),
      else: System.delete_env("FRAME_ANCESTORS")

    @runtime |> Config.Reader.read!(env: :test) |> get_in([:voice_assistant, :frame_ancestors])
  end
end
