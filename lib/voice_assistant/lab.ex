defmodule VoiceAssistant.Lab do
  @moduledoc """
  The stage lab's pages (`specs/lab.md`, LAB-1, LAB-2, LAB-7, LAB-8).

  A page is a name, a route, the stages it runs and where its input comes from.
  The stages are the socket's and never the client's (LAB-1): `LabSocket` reads
  the page out of the path it was dialled at, and the call it starts is started
  with exactly the stages this module gives that page. What the client sends is
  a vendor and a model per stage, and `choice/2` turns those into the settings a
  call is started with — or refuses, with a message, a choice configuration does
  not offer (LAB-8).

  The vendors and models a page offers are the ones `:lab` configuration makes
  available for that stage (LAB-7). A stage with no entry offers no choice and
  the call uses the stage's configured provider (PROV-6).

  One page asks for more than a stage's product: the recording page keeps the
  audio speech to text was fed, and the call hands it back a section at a time
  (LAB-12, LAB-13). That is the page's own fact, so it travels in the settings
  the call is started with and a client cannot ask for it (LAB-14).

  The trace page reads the call rather than a product of it (LAB-18, LAB-19).
  It runs every stage at once and asks its call for both of the things the call
  can be asked for: the audio speech to text was fed, and the levels of the raw
  input — one sample per `:trace_sample_ms` of audio, the loudest level of the
  frames it covers (LAB-24). Both are the page's own ask, so a client cannot
  make either (LAB-14, LAB-18).
  """

  @stages [:stt, :llm, :tts]

  # The pages (LAB-2, LAB-12, LAB-18): one per stage and per adjacent pair, in
  # the pipeline's own order, the recording page beside them, and the trace
  # page, which runs every stage at once and reads the call.
  # `:input` is where the page's input comes from (LAB-3) — a microphone when
  # the first stage is detection, a text box when it is the model or the voice —
  # and what the page shows is derived from its stages (`shows/1`), so a page
  # cannot show a stage it does not run (LAB-5). `:capture` is the page's own
  # ask for the audio its speech to text was fed (LAB-14), and no page but the
  # recording page makes it.
  @pages [
    %{
      id: "detection",
      name: "Detection alone",
      description:
        "The detector alone: what it hears, where the speech starts, and when it decides the speech has ended.",
      stages: [],
      input: :microphone
    },
    %{
      id: "stt",
      name: "Detection + speech to text",
      description:
        "The detector and the transcription: the hypothesis rolling while you speak, and the final when you stop.",
      stages: [:stt],
      input: :microphone
    },
    %{
      id: "recording",
      name: "Recording",
      description:
        "The microphone and the transcription, with the audio speech to text was given: each utterance exactly as the recogniser received it, beside what it made of it.",
      stages: [:stt],
      input: :microphone,
      capture: true
    },
    %{
      id: "stt-llm",
      name: "Detection + speech to text + model",
      description:
        "The detector, the transcription and the model: what was said, and what the model answered.",
      stages: [:stt, :llm],
      input: :microphone
    },
    %{
      id: "llm",
      name: "The model alone",
      description:
        "The model alone, from the text box: what it writes, and how long it takes to start writing.",
      stages: [:llm],
      input: :text
    },
    %{
      id: "tts",
      name: "Synthesis alone",
      description: "The voice alone, from the text box: what the clause sounds like.",
      stages: [:tts],
      input: :text
    },
    %{
      id: "llm-tts",
      name: "The model + synthesis",
      description: "The model and the voice: the reply as text and as audio, clause by clause.",
      stages: [:llm, :tts],
      input: :text
    },
    %{
      id: "trace",
      name: "The trace",
      description:
        "Every stage at once, with the raw input: the frames, the triggers and each stage's own call to its vendor, event by event on one timeline.",
      stages: [:stt, :llm, :tts],
      input: :microphone,
      capture: true,
      trace: true
    }
  ]

  # What a stage's product is called in the page's pane (LAB-5).
  @shows %{stt: :transcript, llm: :reply, tts: :audio}

  @type stage :: :stt | :llm | :tts
  @type input :: :microphone | :text
  @type show :: :capture | :detection | :transcript | :reply | :audio

  @type page :: %{
          id: String.t(),
          name: String.t(),
          description: String.t(),
          route: String.t(),
          socket: String.t(),
          stages: [stage()],
          input: input(),
          capture: boolean(),
          trace: boolean(),
          shows: [show()]
        }

  @doc """
  Every lab page, in the order the pipeline's stages run (LAB-2, LAB-12,
  LAB-18).
  """
  @spec pages() :: [page()]
  def pages, do: Enum.map(@pages, &page_map/1)

  @doc """
  One page, by its id or by its route (LAB-2). `nil` for one that is not a page.
  """
  @spec page(String.t() | term()) :: page() | nil
  def page(id) when is_binary(id) do
    id = id |> String.trim("/") |> Path.basename()
    Enum.find(pages(), &(&1.id == id))
  end

  def page(_id), do: nil

  @doc """
  The vendors and models configuration offers for a stage (LAB-7).

  An entry is a name, the provider module and its models — and, for synthesis,
  the voices to choose from. `[]` for a stage with no entry: the page offers no
  choice for it and the call uses the stage's configured provider (PROV-6).
  """
  @spec pickable(atom()) :: [map()]
  def pickable(stage) when stage in @stages, do: stage |> offered() |> Enum.flat_map(&entry/1)
  def pickable(_stage), do: []

  @doc """
  The settings a call is started with, from a page and the choices made on it
  (LAB-7, LAB-8, LAB-9).

  The stages are the page's own and not the caller's (LAB-1), and the vendors
  and models are the ones configuration offers that page's stages. A choice
  configuration does not offer — a vendor, a model, a voice, or a stage the page
  does not run — is refused with a message and no settings at all, so no call is
  started (LAB-8). The refusal is a message and never a raise.
  """
  @spec choice(page() | String.t(), map() | keyword()) :: {:ok, keyword()} | {:error, String.t()}
  def choice(page, choices \\ %{}) do
    with {:ok, page} <- fetch(page),
         {:ok, choices} <- choices_map(choices),
         :ok <- allowed_stages(page, choices),
         {:ok, settings} <- stage_settings(page, choices) do
      # The page's stages, its ask for a capture and its ask for the raw
      # input's levels are the page's own and not the caller's (LAB-1, LAB-14,
      # LAB-18, LAB-24).
      {:ok,
       Keyword.merge(settings,
         stages: page.stages,
         capture: Map.get(page, :capture, false),
         levels: Map.get(page, :trace, false)
       )}
    end
  end

  @doc """
  The settings one stage's choice gives it, for a caller that names the stage
  itself (VOICE-3).

  A lab page names the stages it runs and the choices are the page's (LAB-7); a
  running call pointed at another voice has no page and names the stage it is
  switching, so the choice is validated as the `:tts` one it is: a vendor, a
  model and a voice that configuration offers, or the message saying which of
  them it does not (LAB-8).
  """
  @spec stage_choice(atom(), map() | keyword() | nil) ::
          {:ok, keyword() | nil} | {:error, String.t()}
  def stage_choice(stage, choice) when stage in @stages, do: choice_for(stage, choice)

  ## the pages

  defp page_map(%{id: id} = page) do
    page =
      page
      |> Map.put(:route, "/lab/" <> id)
      |> Map.put(:socket, "/lab/" <> id <> "/socket")
      |> Map.put(:capture, Map.get(page, :capture, false))
      |> Map.put(:trace, Map.get(page, :trace, false))

    Map.put(page, :shows, shows(page))
  end

  # What the page shows is its stages' products, and nothing else (LAB-5): the
  # detection of a page that runs no stage, the transcript of a page that
  # transcribes, the reply of a page with a model in it and the audio of a page
  # that speaks. A page that asked for its speech to text input shows that too,
  # in front of them: it is what the pipeline was given rather than a product of
  # a stage in it (LAB-13).
  defp shows(page) do
    products =
      case page.stages do
        [] -> [:detection]
        stages -> Enum.map(stages, &Map.fetch!(@shows, &1))
      end

    if Map.get(page, :capture, false), do: [:capture | products], else: products
  end

  ## what configuration offers (LAB-7)

  defp offered(stage) do
    with config when is_list(config) <- Application.get_env(:voice_assistant, :lab, []),
         vendors when is_map(vendors) <- Keyword.get(config, :vendors, %{}),
         entries when is_list(entries) <- Map.get(vendors, stage) do
      entries
    else
      _ -> []
    end
  end

  # An entry is read as a name, a provider and its models, with the voices
  # defaulted: a page needs all four to draw a picker, and an entry that names
  # no provider is not one a stage could be pointed at.
  defp entry(%{} = entry) do
    name = Map.get(entry, :name)
    provider = Map.get(entry, :provider)
    models = Map.get(entry, :models, [])

    if is_binary(name) and is_atom(provider) and provider != nil and is_list(models) do
      [Map.merge(%{voices: []}, Map.take(entry, [:name, :provider, :models, :voices]))]
    else
      []
    end
  end

  defp entry(_other), do: []

  ## the choices (LAB-1, LAB-8)

  defp fetch(%{stages: stages} = page) when is_list(stages), do: {:ok, page}

  defp fetch(id) when is_binary(id) do
    case page(id) do
      nil -> {:error, "no such lab page: #{inspect(id)}"}
      page -> {:ok, page}
    end
  end

  defp fetch(other), do: {:error, "not a lab page: #{inspect(other)}"}

  defp choices_map(nil), do: {:ok, %{}}

  defp choices_map(choices) when is_map(choices) or is_list(choices) do
    Enum.reduce_while(choices, {:ok, %{}}, fn {stage, choice}, {:ok, acc} ->
      case stage_name(stage) do
        nil -> {:halt, {:error, "a choice names a stage that is not one: #{inspect(stage)}"}}
        name -> {:cont, {:ok, Map.put(acc, name, choice)}}
      end
    end)
  end

  defp choices_map(other), do: {:error, "the choices are not a map: #{inspect(other)}"}

  defp stage_name(stage) when is_atom(stage) and not is_nil(stage), do: Atom.to_string(stage)
  defp stage_name(stage) when is_binary(stage), do: stage
  defp stage_name(_stage), do: nil

  # A choice for a stage the page does not run is refused rather than ignored:
  # the client does not get to add a stage to a page (LAB-1).
  defp allowed_stages(page, choices) do
    case Enum.find(
           Map.keys(choices),
           &(&1 not in Enum.map(page.stages, fn s -> Atom.to_string(s) end))
         ) do
      nil -> :ok
      stage -> {:error, "the page does not run the #{stage} stage"}
    end
  end

  defp stage_settings(page, choices) do
    page.stages
    |> Enum.reduce_while({:ok, []}, fn stage, {:ok, acc} ->
      case choice_for(stage, Map.get(choices, Atom.to_string(stage))) do
        {:ok, nil} -> {:cont, {:ok, acc}}
        {:ok, settings} -> {:cont, {:ok, [{stage, settings} | acc]}}
        {:error, message} -> {:halt, {:error, message}}
      end
    end)
    |> case do
      {:ok, settings} -> {:ok, Enum.reverse(settings)}
      {:error, message} -> {:error, message}
    end
  end

  defp choice_for(_stage, nil), do: {:ok, nil}

  defp choice_for(stage, choice) when is_map(choice) or is_list(choice) do
    choice = Enum.into(choice, %{})
    vendor_name = Map.get(choice, "vendor") || Map.get(choice, :vendor)
    model_name = Map.get(choice, "model") || Map.get(choice, :model)
    voice_name = Map.get(choice, "voice") || Map.get(choice, :voice)

    with {:ok, vendor} <- vendor(stage, vendor_name),
         {:ok, model} <- model(stage, vendor, model_name),
         {:ok, voice} <- voice(stage, vendor, voice_name) do
      {:ok, [provider: vendor.provider, model: model] ++ if(voice, do: [voice: voice], else: [])}
    end
  end

  defp choice_for(stage, choice),
    do: {:error, "the #{stage} choice is not a vendor and a model: #{inspect(choice)}"}

  defp vendor(stage, name) do
    vendors = pickable(stage)

    cond do
      vendors == [] ->
        {:error, "configuration offers no #{stage} vendor, so the stage offers no choice"}

      not is_binary(name) ->
        {:error, "the #{stage} choice names no vendor"}

      vendor = Enum.find(vendors, &(&1.name == name)) ->
        {:ok, vendor}

      true ->
        {:error,
         "#{inspect(name)} is not a #{stage} vendor; configuration offers #{names(vendors)}"}
    end
  end

  defp model(stage, vendor, name) do
    cond do
      not is_binary(name) ->
        {:error, "the #{stage} choice names no model"}

      name in vendor.models ->
        {:ok, name}

      true ->
        {:error,
         "#{inspect(name)} is not a #{vendor.name} #{stage} model; it offers " <>
           Enum.join(vendor.models, ", ")}
    end
  end

  defp voice(:tts, vendor, name) do
    cond do
      is_nil(name) ->
        {:ok, nil}

      not is_binary(name) ->
        {:error, "the tts choice names a voice that is not one"}

      name in vendor.voices ->
        {:ok, name}

      vendor.voices == [] ->
        {:error, "#{vendor.name} offers no tts voice to choose"}

      true ->
        {:error,
         "#{inspect(name)} is not a #{vendor.name} voice; it offers " <>
           Enum.join(vendor.voices, ", ")}
    end
  end

  defp voice(_stage, _vendor, nil), do: {:ok, nil}
  defp voice(stage, _vendor, _name), do: {:error, "the #{stage} stage has no voice to choose"}

  defp names(vendors), do: Enum.map_join(vendors, ", ", & &1.name)
end
