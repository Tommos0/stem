defmodule VoiceAssistantWeb.AssetStamp do
  @moduledoc """
  An asset URL that changes when the built asset does.

  A digested asset URL needs no stamp — the digest *is* one (`mix phx.digest`).
  But a dev server keeps one URL for a file it rebuilds in place, and anything
  between the browser and the server that caches by URL — a tunnel, a CDN —
  keeps serving the bundle that URL stood for, so a rebuild cannot reach a
  browser until the URL changes. The stamp is the file's modification time, so a
  rebuilt asset is a URL nothing has cached, while the page itself stays
  uncached and always points at the current build.
  """

  @doc """
  The asset's path, with a stamp of its last build.

  `from` is the directory the asset is looked for in — this app's `priv/static`
  unless a caller (a test) says otherwise.
  """
  @spec path(String.t(), Path.t() | nil) :: String.t()
  def path(url, from \\ nil) do
    root = from || Application.app_dir(:voice_assistant, "priv/static")

    case File.stat(Path.join(root, url)) do
      {:ok, %File.Stat{mtime: mtime}} -> url <> "?v=" <> stamp(mtime)
      {:error, _reason} -> url
    end
  end

  # Seconds since the epoch: short, enough to differ between builds. `File.Stat`
  # reports the time as an Erlang datetime, and as a `NaiveDateTime` on other
  # versions of Elixir, so both are accepted.
  defp stamp({{_, _, _}, {_, _, _}} = mtime),
    do: mtime |> :calendar.datetime_to_gregorian_seconds() |> Integer.to_string()

  defp stamp(%NaiveDateTime{} = mtime), do: stamp(NaiveDateTime.to_erl(mtime))
end
