defmodule VoiceAssistantWeb.AssetStampTest do
  use ExUnit.Case, async: true

  alias VoiceAssistantWeb.AssetStamp

  # A build directory of its own, so the test does not depend on whether the
  # assets happen to have been built in this checkout.
  setup do
    root = Path.join(System.tmp_dir!(), "asset_stamp_#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(root, "js"))
    on_exit(fn -> File.rm_rf(root) end)
    %{root: root}
  end

  test "an asset that is there carries a stamp of its build", %{root: root} do
    File.write!(Path.join(root, "js/app.js"), "built")

    assert AssetStamp.path("/js/app.js", root) =~ ~r{^/js/app\.js\?v=\d+$}
  end

  test "the stamp changes when the asset is rebuilt", %{root: root} do
    path = Path.join(root, "js/app.js")

    File.write!(path, "first build")
    File.touch!(path, {{2026, 1, 1}, {0, 0, 0}})
    first = AssetStamp.path("/js/app.js", root)

    File.touch!(path, {{2026, 1, 2}, {0, 0, 0}})
    assert AssetStamp.path("/js/app.js", root) != first
  end

  test "an asset that is not there is the path alone", %{root: root} do
    assert AssetStamp.path("/js/nowhere.js", root) == "/js/nowhere.js"
  end
end
