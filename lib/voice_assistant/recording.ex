defmodule VoiceAssistant.Recording do
  @moduledoc """
  What a call that belongs to a session leaves on disk for later analysis
  (`specs/recording.md`, REC-1 to REC-14).

  A record is a directory of its own under its session's, holding the audio the
  call was given (`input.pcm`), the audio it produced (`output.pcm`) and every
  event it emitted as one NDJSON line (`events.ndjson`) — the call log's own
  lines (`specs/call-log.md`, LOG-1, LOG-2), with the audio a request or a
  clause is about added to the lines whose event has one (REC-6, REC-7).

  It is written by a process of the call's own, and nothing of the call waits on
  it (REC-12): a frame and an event are casts, so the audio path pays a message
  and not a write. This process is started unlinked and monitors the call
  instead, so a record that cannot be written costs the call nothing (a disk
  that is full is not a call that dies) while a call that ends — or is killed —
  takes its record with it (REC-13).
  """

  use GenServer

  require Logger

  alias VoiceAssistant.Session

  # A call id names a directory, and a call id reaches here from a page
  # (XPORT-4). One that is not a name is encoded rather than joined into a path,
  # so what a page says cannot reach a file outside the record (REC-2).
  @id ~r/\A[A-Za-z0-9_-]{1,64}\z/

  @doc """
  Whether calls are recorded at all (REC-14): configuration, on by default.
  """
  @spec enabled?() :: boolean()
  def enabled?, do: Application.get_env(:voice_assistant, :recording, true) != false

  @doc "A call's record directory, under its session's (REC-2)."
  @spec dir(String.t(), String.t()) :: String.t()
  def dir(session, call) do
    Path.join([Session.dir(session), "calls", dir_name(call)])
  end

  defp dir_name(call) when is_binary(call) do
    if Regex.match?(@id, call), do: call, else: Base.url_encode64(call, padding: false)
  end

  defp dir_name(call), do: call |> to_string() |> dir_name()

  @doc """
  Starts a call's record, answering with the pid to hand frames and events to
  (REC-1, REC-3).

  The process is not linked to `call`: it monitors it, so that the call's death
  closes the record and a record that cannot be written cannot take the call
  down with it (REC-12, REC-13).
  """
  @spec start(pid(), keyword()) :: {:ok, pid()} | {:error, term()}
  def start(call, opts) do
    if enabled?(), do: GenServer.start(__MODULE__, {call, opts}), else: {:error, :off}
  end

  @doc "Writes one frame of the call's audio, in the direction it went (REC-4)."
  @spec audio(pid(), :in | :out, binary()) :: :ok
  def audio(rec, direction, frame), do: GenServer.cast(rec, {:audio, direction, frame})

  @doc """
  Writes one event of the call (REC-6): its time since the call started, its
  source, its kind, its text and the figures it carries — and, for an event that
  is about audio, the range of the stored audio it is about (REC-7).
  """
  @spec event(pid(), map()) :: :ok
  def event(rec, event), do: GenServer.cast(rec, {:event, event})

  @doc """
  Closes a record, so that what the call wrote is on disk and the files are shut
  (REC-13). Closing one that has already stopped is nothing.
  """
  @spec close(pid() | nil) :: :ok
  def close(nil), do: :ok

  def close(rec) do
    GenServer.call(rec, :close, 5_000)
  catch
    :exit, _reason -> :ok
  end

  ## the writer

  @impl true
  def init({call, opts}) do
    session = Keyword.fetch!(opts, :session)
    id = Keyword.fetch!(opts, :call)
    dir = dir(session, id)

    case open(dir) do
      {:ok, files} ->
        state =
          Map.merge(files, %{
            call: id,
            session: session,
            dir: dir,
            monitor: Process.monitor(call)
          })

        {:ok, write(state, first_line(id, session, opts))}

      {:error, reason} ->
        {:stop, reason}
    end
  end

  @impl true
  def handle_cast({:audio, :in, frame}, state), do: {:noreply, put(state, :input, frame)}
  def handle_cast({:audio, :out, frame}, state), do: {:noreply, put(state, :output, frame)}

  def handle_cast({:event, event}, state), do: {:noreply, write(state, line(state, event))}

  @impl true
  def handle_call(:close, _from, state), do: {:stop, :normal, :ok, close_files(state)}

  @impl true
  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{monitor: ref} = state) do
    # The call is gone: what it wrote is on disk and the record is closed with
    # it (REC-13).
    {:stop, :normal, close_files(state)}
  end

  def handle_info(_other, state), do: {:noreply, state}

  ## the files

  defp open(dir) do
    with :ok <- File.mkdir_p(dir) do
      open_all(dir, [:events, :input, :output], %{})
    end
  end

  defp open_all(_dir, [], files), do: {:ok, files}

  defp open_all(dir, [name | rest], files) do
    case :file.open(Path.join(dir, file_name(name)), [:append, :raw, :binary]) do
      {:ok, fd} ->
        open_all(dir, rest, Map.put(files, name, fd))

      {:error, reason} ->
        close_files(files)
        {:error, reason}
    end
  end

  defp file_name(:events), do: "events.ndjson"
  defp file_name(:input), do: "input.pcm"
  defp file_name(:output), do: "output.pcm"

  defp put(state, file, bytes) do
    case Map.get(state, file) do
      fd when is_tuple(fd) ->
        case :file.write(fd, bytes) do
          :ok ->
            state

          {:error, reason} ->
            # A record that cannot be written is a record that stops, and not a
            # call that fails with it (REC-12).
            Logger.warning("recording #{state.dir}: #{inspect(reason)}")
            close_files(state)
        end

      # The record was closed — the call is over, or a write failed — and a
      # frame or an event that arrives behind that is dropped rather than
      # written to a file that is shut (REC-13).
      _closed ->
        state
    end
  end

  defp write(state, line) do
    put(state, :events, [encode(line), "\n"])
  end

  # What the first line of a record says (REC-3): the call, the session it
  # belongs to, when it began, and the stages it runs with the provider, the
  # model and — for synthesis — the voice of each (PROV-6).
  defp first_line(id, session, opts) do
    Session.line(id, 0, "record", %{
      session: session,
      started_at: Keyword.get(opts, :started_at),
      sample_rate: Keyword.get(opts, :sample_rate),
      stages: stages_figure(Keyword.get(opts, :stages, []))
    })
  end

  defp stages_figure(stages) do
    Map.new(stages, fn {stage, settings} ->
      {to_string(stage),
       %{
         "provider" => settings[:provider] && to_string(settings[:provider]),
         "model" => settings[:model],
         "voice" => settings[:voice]
       }
       |> Enum.reject(fn {_key, value} -> is_nil(value) end)
       |> Map.new()}
    end)
  end

  # One line of the record (REC-6): when the event happened — the wall clock and
  # the time since the call started — the call it belongs to, its source, its
  # kind, its text, the figures it carries, and, for an event about audio, the
  # range of the stored audio it is about (REC-7).
  defp line(state, event) do
    Session.line(
      state.call,
      Map.get(event, :ms, 0),
      event.kind,
      %{
        session: state.session,
        source: event[:source],
        text: event[:text],
        figures: event[:figures],
        audio: event[:audio]
      }
    )
  end

  # A figure the record cannot encode as it stands — a pid, a tuple, a function
  # — is written as the text it inspects to, and only that figure: the line is
  # kept rather than dropped, and the rest of its figures are what they were
  # (REC-6, REC-13).
  defp encode(line) do
    Jason.encode!(line)
  rescue
    _error -> Jason.encode!(Map.update(line, "figures", %{}, &plain_figures/1))
  end

  defp plain_figures(figures) when is_map(figures) do
    Map.new(figures, fn {key, value} -> {key, plain(value)} end)
  end

  defp plain_figures(figures), do: inspect(figures)

  defp plain(value) do
    Jason.encode!(value)
    value
  rescue
    _error -> inspect(value)
  end

  defp close_files(state) do
    Enum.each([:events, :input, :output], fn file ->
      case Map.get(state, file) do
        fd when is_tuple(fd) -> :file.close(fd)
        _closed -> :ok
      end
    end)

    Map.drop(state, [:events, :input, :output])
  end
end
