defmodule VoiceAssistant.SessionTest do
  use ExUnit.Case, async: true

  alias VoiceAssistant.Session

  defp said(id, at, transcript, call \\ "call-1") do
    Session.append(id, Session.line(call, 0, "final", %{"at" => at, "transcript" => transcript}))
  end

  # SESS-7, SESS-9, CONV-1: a session is a directory of its own under the data
  # directory, holding its transcript, and it is there because it was written
  # rather than because a process is holding it.
  test "a session is a directory under the data directory, with a transcript (SESS-7, SESS-9, CONV-1)" do
    id = Session.begin()

    assert Session.exists?(id)
    assert Session.dir(id) == Path.join(Session.data_dir(), id)
    assert Session.transcript_path(id) == Path.join([Session.data_dir(), id, "transcript.ndjson"])
    assert File.read!(Session.transcript_path(id)) == ""
    assert Session.read(id) == []
  end

  test "a session id is URL-safe, because a session's page is named by it (SESS-16)" do
    id = Session.begin()

    assert id == URI.encode_www_form(id)
    assert id =~ ~r/\A[A-Za-z0-9_-]+\z/
  end

  # SESS-16: what a page names a session with reaches the filesystem here, so an
  # id that is not one is not a session — and is never joined into a path.
  test "an id that is not one is not a session (SESS-16)" do
    refute Session.exists?("../etc/passwd")
    refute Session.exists?("a/b")
    refute Session.exists?("")
    refute Session.exists?(nil)
    refute Session.exists?(:none)
    refute Session.exists?("does-not-exist-#{System.unique_integer([:positive])}")
  end

  # CONV-2, CONV-3: a line is appended when its event happens, and nothing
  # rewrites what is already there.
  test "lines are appended, in order, and nothing rewrites the file (CONV-2, CONV-3)" do
    id = Session.begin()

    Session.append(id, Session.line("call-1", 0, "call_start", %{stages: [:llm]}))
    Session.append(id, Session.line("call-1", 12, "final", %{transcript: "hello"}))

    body = File.read!(Session.transcript_path(id))
    [first, second] = String.split(body, "\n", trim: true)

    assert Jason.decode!(first)["kind"] == "call_start"
    assert Jason.decode!(second)["kind"] == "final"

    assert [
             %{"kind" => "call_start", "call" => "call-1"},
             %{"kind" => "final", "transcript" => "hello"}
           ] = Session.read(id)
  end

  # CONV-8, CONV-9: a line says when its event happened — the wall clock and the
  # milliseconds since the call started — and which call it belongs to.
  test "a line carries both times, its call and its kind (CONV-8, CONV-9)" do
    line = Session.line("call-7", 1234, "partial", %{transcript: "half a sen"})

    assert %{
             "at" => at,
             "ms" => 1234,
             "call" => "call-7",
             "kind" => "partial",
             "transcript" => "half a sen"
           } = line

    assert {:ok, _at, _offset} = DateTime.from_iso8601(at)
    assert line |> Map.keys() |> Enum.sort() == ["at", "call", "kind", "ms", "transcript"]
  end

  test "every kind the transcript carries is one the specs name (CONV-2)" do
    # CONV-2 names `watch` too, the line a session's watch writes (MON-9,
    # MON-18).
    assert Enum.sort(Session.kinds()) ==
             Enum.sort(
               ~w(call_start call_end state utterance_start utterance_end partial final reply tool_call tool_result error timing watch)
             )
  end

  # CONV-3: a call killed while writing a line costs that line and nothing else,
  # so a read stops at the last line that is whole rather than failing.
  test "a line that was not finished is skipped (CONV-3)" do
    id = Session.begin()
    said(id, "2026-01-01T00:00:00.000Z", "the first thing")
    File.write!(Session.transcript_path(id), ~s({"kind": "fin), [:append])

    assert [%{"transcript" => "the first thing"}] = Session.read(id)
  end

  # SESS-14: a session is named by the first thing the user said in it, as one
  # line; a session nothing has been said in yet has no name.
  test "a session is named by the first thing said in it (SESS-14)" do
    id = Session.begin()

    said(id, "2026-01-01T00:00:00.000Z", "what is the weather in\n  Paris today")
    said(id, "2026-01-01T00:01:00.000Z", "and tomorrow")

    assert Session.summary(id).title == "what is the weather in Paris today"
    assert Session.title([]) == nil
    assert Session.title([%{"kind" => "reply", "text" => "hello there"}]) == nil

    assert Session.title([
             Session.line("call-1", 0, "final", %{transcript: String.duplicate("a", 80)})
           ]) == String.duplicate("a", 60)
  end

  # SESS-12: what a session has said is its user's transcripts and its
  # assistant's replies, in order — and one reply cut into clauses is one turn.
  test "a session's turns are what it said, in order (SESS-12)" do
    lines = [
      Session.line("call-1", 0, "call_start", %{}),
      Session.line("call-1", 1, "final", %{transcript: "how are you"}),
      Session.line("call-1", 2, "reply", %{text: "I am well,"}),
      Session.line("call-1", 3, "reply", %{text: "thank you."}),
      Session.line("call-1", 4, "partial", %{transcript: "and how"}),
      Session.line("call-1", 5, "final", %{transcript: "and you"}),
      Session.line("call-1", 6, "tool_call", %{id: "t1", name: "get_time"}),
      Session.line("call-1", 7, "reply", %{text: "It is noon."})
    ]

    assert Session.turns(lines) == [
             {:user, "how are you"},
             {:assistant, "I am well, thank you."},
             {:user, "and you"},
             {:assistant, "It is noon."}
           ]
  end

  # SESS-13, CONV-10: the sessions are listed from the directory, newest use
  # first, with nothing indexed beside them.
  test "the sessions are listed, newest use first (SESS-13, CONV-10)" do
    older = Session.begin()
    newer = Session.begin()

    # Deliberately a day later in the month rather than a month later: sorting
    # `DateTime` structs compares their fields in key order, so the day decides
    # before the year does (SESS-13).
    said(older, "2026-12-31T00:00:00.000Z", "an older conversation")
    said(newer, "2027-01-01T00:00:00.000Z", "a newer conversation")

    ids = Session.list() |> Enum.map(& &1.id)
    assert Enum.find_index(ids, &(&1 == newer)) < Enum.find_index(ids, &(&1 == older))

    assert %{
             id: ^newer,
             title: "a newer conversation",
             last_used_at: %DateTime{},
             created_at: %DateTime{}
           } = Session.summary(newer)
  end
end
