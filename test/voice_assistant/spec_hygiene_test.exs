defmodule VoiceAssistant.SpecHygieneTest do
  # The lint against the corpus (SPEC-16, SPEC-17): a fixture per failure mode,
  # and one test that runs it against the real `specs/`.
  use ExUnit.Case, async: true

  alias VoiceAssistant.SpecLint

  @root Path.expand("../..", __DIR__)

  test "the real corpus has no hygiene violations" do
    assert SpecLint.hygiene(@root) == []
  end

  test "a corpus that follows the rules has no violations" do
    assert SpecLint.hygiene(corpus(%{})) == []
  end

  test "a Status: that is not one of the four words is a violation (SPEC-6)" do
    root = corpus(%{"specs/widget.md" => spec(status: "Mostly done")})
    assert [message] = SpecLint.hygiene(root)
    assert message =~ "SPEC-6"
  end

  test "a file with no title is a violation (SPEC-10)" do
    root = corpus(%{"specs/widget.md" => spec(title: nil)})
    assert [message] = SpecLint.hygiene(root)
    assert message =~ "has no title"
  end

  test "a section a spec does not use is a violation (SPEC-10)" do
    root = corpus(%{"specs/widget.md" => spec(extra: "## Notes\n\nSomething.\n")})
    assert [message] = SpecLint.hygiene(root)
    assert message =~ "## Notes is not a section"
  end

  test "an ID defined twice is a violation (SPEC-2)" do
    root =
      corpus(
        %{"specs/gadget.md" => spec(title: "Gadget")},
        [{"widget.md", "WIDGET"}, {"gadget.md", "WIDGET"}]
      )

    assert [message] = SpecLint.hygiene(root)
    assert message =~ "defined twice"
  end

  test "a retired requirement without a reason is a violation (SPEC-5)" do
    root =
      corpus(%{
        "specs/widget.md" => spec(entry: "- ~~**WIDGET-1** A widget.~~", tests: "")
      })

    assert [message] = SpecLint.hygiene(root)
    assert message =~ "retired without a reason"
  end

  test "a requirement defined under Out of scope is a violation (SPEC-14)" do
    root =
      corpus(%{
        "specs/widget.md" => spec(extra: "## Out of scope\n\n- **WIDGET-2** Not required.\n")
      })

    assert [message] = SpecLint.hygiene(root)
    assert message =~ "SPEC-14"
  end

  test "a spec with no row in the index is a violation (SPEC-8)" do
    root =
      corpus(%{"specs/gadget.md" => spec(id: "GADGET-1", title: "Gadget")}, [
        {"widget.md", "WIDGET"}
      ])

    assert [message] = SpecLint.hygiene(root)
    assert message =~ "has no row in the index"
  end

  test "an index link that resolves to nothing is a violation (SPEC-9)" do
    root = corpus(%{}, [{"widget.md", "WIDGET"}, {"ghost.md", "GHOST"}])
    assert [message] = SpecLint.hygiene(root)
    assert message =~ "which is not there"
  end

  test "an index row whose prefix differs from the file's is a violation (SPEC-9)" do
    root = corpus(%{}, [{"widget.md", "GADGET"}])
    assert [message] = SpecLint.hygiene(root)
    assert message =~ "numbers its requirements WIDGET"
  end

  test "a citation of an ID its prefix does not define is a violation (SPEC-15)" do
    root = corpus(%{"specs/widget.md" => spec(requirement: "A widget, as WIDGET-9 says.")})
    assert [message] = SpecLint.hygiene(root)
    assert message =~ "cites WIDGET-9"
  end

  test "an ID that reuses a retired requirement's number is a violation (SPEC-3, SPEC-4)" do
    root =
      corpus(
        %{
          "specs/gadget.md" => spec(id: "WIDGET-1", title: "Gadget"),
          "specs/widget.md" =>
            spec(entry: "- ~~**WIDGET-1** A widget.~~ Removed: it stopped being one.")
        },
        [{"widget.md", "WIDGET"}, {"gadget.md", "WIDGET"}]
      )

    assert Enum.any?(
             SpecLint.hygiene(root),
             &(&1 =~ "reuses the number of a retired requirement")
           )
  end

  test "a Retired spec whose index row does not say so is a violation (SPEC-7)" do
    root =
      corpus(%{
        "specs/widget.md" =>
          spec(
            status: "Retired",
            entry: "- ~~**WIDGET-1** A widget.~~ Removed: it stopped being one.",
            tests: "## Tests\n"
          )
      })

    assert Enum.any?(SpecLint.hygiene(root), &(&1 =~ "SPEC-7"))
  end

  ## fixtures

  defp corpus(files, index \\ [{"widget.md", "WIDGET"}]) do
    root = Path.join(System.tmp_dir!(), "spec_lint_#{System.unique_integer([:positive])}")

    base = %{"specs/README.md" => readme(index), "specs/widget.md" => spec()}

    for {path, text} <- Map.merge(base, files) do
      full = Path.join(root, path)
      File.mkdir_p!(Path.dirname(full))
      File.write!(full, text)
    end

    on_exit(fn -> File.rm_rf!(root) end)
    root
  end

  defp readme(index) do
    rows =
      Enum.map_join(index, "\n", fn {file, prefix} ->
        "| [#{file}](#{file}) | `#{prefix}` | A thing |"
      end)

    "# Specs\n\n## Index\n\n| Spec | Prefix | Summary |\n| --- | --- | --- |\n" <> rows <> "\n"
  end

  defp spec(opts \\ []) do
    o = Enum.into(opts, %{})
    id = Map.get(o, :id, "WIDGET-1")
    tests = Map.get(o, :tests, "## Tests\n\n- No test: #{id} — nothing is built yet.\n")

    """
    # #{Map.get(o, :title, "Widget")}

    Status: #{Map.get(o, :status, "Draft")}

    A widget, so the corpus has one.

    ## Requirements

    #{Map.get(o, :entry, "- **#{id}** #{Map.get(o, :requirement, "A widget does one thing.")}")}

    #{Map.get(o, :extra, "")}
    #{tests}
    """
  end
end
