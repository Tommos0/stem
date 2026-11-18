defmodule VoiceAssistant.SpecTestsTest do
  # The traceability lint against the corpus (TRACE-7, TRACE-8): a fixture per
  # failure mode, and one test that runs it against the real `specs/`.
  use ExUnit.Case, async: true

  alias VoiceAssistant.SpecLint

  @root Path.expand("../..", __DIR__)

  test "the real corpus accounts for every requirement" do
    assert SpecLint.traceability(@root) == []
  end

  test "a requirement nothing accounts for is a violation (TRACE-2)" do
    root =
      corpus(%{
        "specs/widget.md" =>
          spec(
            entry:
              "- **WIDGET-1** A widget does one thing.\n- **WIDGET-2** A widget does another."
          )
      })

    assert [message] = SpecLint.traceability(root)
    assert message =~ "WIDGET-2 is not accounted for"
  end

  test "a No test: line without a reason is a violation (TRACE-3)" do
    root = corpus(%{"specs/widget.md" => spec(tests: "## Tests\n\n- No test: WIDGET-1\n")})
    assert [message] = SpecLint.traceability(root)
    assert message =~ "does not say why"
  end

  test "a No test: line for another spec's requirement is a violation (TRACE-4)" do
    root =
      corpus(%{
        "specs/widget.md" =>
          spec(
            tests:
              "## Tests\n\n- No test: WIDGET-1 — nothing yet.\n- No test: GADGET-1 — not ours.\n"
          )
      })

    assert [message] = SpecLint.traceability(root)
    assert message =~ "which specs/widget.md does not define"
  end

  test "a named test file that is not in the tree is a violation (TRACE-6)" do
    root =
      corpus(%{
        "specs/widget.md" =>
          spec(tests: "## Tests\n\n- `test/voice_assistant/nowhere_test.exs` (WIDGET-1)\n")
      })

    assert [message] = SpecLint.traceability(root)
    assert message =~ "which is not in the tree"
  end

  test "a range on a No test: line accounts for every ID in it (TRACE-2)" do
    root =
      corpus(%{
        "specs/widget.md" =>
          spec(
            entry:
              "- **WIDGET-1** A widget does one thing.\n- **WIDGET-2** A widget does another.",
            tests: "## Tests\n\n- No test: WIDGET-1 to WIDGET-2 — none of it is built yet.\n"
          )
      })

    assert SpecLint.traceability(root) == []
  end

  test "a retired requirement needs no accounting (TRACE-5)" do
    root =
      corpus(%{
        "specs/widget.md" =>
          spec(
            entry: "- ~~**WIDGET-1** A widget does one thing.~~ Removed: it did not.",
            tests: "## Tests\n"
          )
      })

    assert SpecLint.traceability(root) == []
  end

  ## fixtures

  defp corpus(files) do
    root = Path.join(System.tmp_dir!(), "spec_trace_#{System.unique_integer([:positive])}")
    base = %{"specs/README.md" => spec(), "specs/widget.md" => spec()}

    for {path, text} <- Map.merge(base, files) do
      full = Path.join(root, path)
      File.mkdir_p!(Path.dirname(full))
      File.write!(full, text)
    end

    on_exit(fn -> File.rm_rf!(root) end)
    root
  end

  defp spec(opts \\ []) do
    o = Enum.into(opts, %{})
    tests = Map.get(o, :tests, "## Tests\n\n- No test: WIDGET-1 — nothing is built yet.\n")

    """
    # Widget

    Status: Draft

    A widget, so the corpus has one.

    ## Requirements

    #{Map.get(o, :entry, "- **WIDGET-1** A widget does one thing.")}

    #{tests}
    """
  end
end
