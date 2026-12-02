# Ontwerp Asynchrone Gesprekken

Gedeelde ChatGPT-conversatie: <https://chatgpt.com/share/6b1045c8-4954-83eb-ab36-547d27247ea8>

Opgehaald uit `backend-api/share` op 2 december 2026. De streamdelen per antwoord zijn
samengevoegd en de UI-componenten van ChatGPT (`<box>`, `<grid>`, `<text>`, ...) zijn
gestript; de tekst zelf is ongewijzigd.

## 1. Gebruiker

Ik ben bezig met een voice assistent. De assistent kan soms een vraag uitbesteden aan een andere agent. Het antwoord op de vraag komt dan na een tijd x binnen, maar misschien ben ik of de agent dan iets (anders) aan het zeggen. Hoe ontwerp ik het systeem zodat het gesprek blijft lopen? En er misschien meerdere zaken door elkaar lopen

## 2. Assistent

Wat je beschrijft is een interessant architectuurprobleem: je wilt een **voice-assistent die asynchroon kan denken en delegeren, zonder dat de conversatie daardoor blokkeert.**

Mijn advies is om je systeem niet als één lineaire conversatie-loop te ontwerpen, maar als een **event-driven conversation runtime met meerdere gelijktijdige interacties**.

Het belangrijkste ontwerpprincipe:

> Een agent die een taak uitbesteedt, mag nooit eigenaar worden van de conversatie. De conversation runtime blijft eigenaar van de interactie en bepaalt wanneer en hoe resultaten worden uitgesproken.

Daarmee kun je bijvoorbeeld dit soort situaties ondersteunen:

1. Gebruiker stelt een vraag.
2. De hoofdagent besteedt de vraag uit aan een onderzoeksagent.
3. De gebruiker stelt ondertussen een tweede vraag.
4. De hoofdagent reageert op die tweede vraag.
5. De onderzoeksagent komt met zijn resultaat.
6. De hoofdagent besluit of dat resultaat nu relevant is om te vertellen, of dat hij even moet wachten.

Dit betekent dat je eigenlijk twee processen uit elkaar moet halen:
- **Conversation flow:** wat wordt er op dit moment gezegd en wat verwacht de gebruiker?
- **Task flow:** welke taken lopen er, welke agents werken eraan en welke resultaten komen binnen?

## 1. Architectuur: scheid de conversation loop van de agent loop

Ik zou ongeveer deze architectuur bouwen:

    **Voice interface**

    Audio input · VAD · STT · TTS · Audio output

    **Conversation Runtime**

    Centrale regie · Conversatiecontext · Interrupties · Prioriteiten

        **Dialogue Manager**

        Wat zeg ik nu?
---
        - Beurten beheren
        - Context bepalen
        - Antwoorden formuleren

        **Task Manager**

        Wat gebeurt er op de achtergrond?
---
        - Agents aanroepen
        - Taken volgen
        - Resultaten ontvangen

    **Event Bus / Message Broker**

    TaskStarted · TaskCompleted · UserInterrupted · SpeechFinished · ResultAvailable

        **Research Agent**

        Asynchroon

        **Other Agents**

        Asynchroon

Het belangrijke verschil: de Dialogue Manager hoeft niet te wachten totdat een agent klaar is.

Een agent levert een event op. De Conversation Runtime bepaalt wat daarmee gebeurt.

## 2. Maak onderscheid tussen drie soorten state

Ik zou drie afzonderlijke state-objecten gebruiken.

**A. Conversation state**

Bevat de actuele interactie met de gebruiker.

Bijvoorbeeld:

```json
{
  "conversation_id": "c123",
  "current_topic": "weather",
  "user_is_speaking": false,
  "assistant_is_speaking": true,
  "active_speech_id": "s456"
}
```

**B. Task state**

Bevat alle uitbestede taken.

```json
{
  "task_id": "t789",
  "conversation_id": "c123",
  "topic_id": "topic_1",
  "status": "running",
  "agent": "research_agent",
  "created_at": "...",
  "result": null
}
```

**C. Topic state**

Dit vind ik een belangrijke toevoeging.

Eén gesprek kan meerdere onderwerpen bevatten. Geef ieder onderwerp een eigen identiteit.

Bijvoorbeeld:

```text
Conversation C123
│
├── Topic 1: Vakantie
│   ├── Task 1: Vluchten zoeken
│   └── Task 2: Hotels vergelijken
│
├── Topic 2: Het weer
│   └── Task 3: Weersverwachting ophalen
│
└── Topic 3: Restaurant
    └── Task 4: Restaurants zoeken
```

Hierdoor kun je resultaten aan het juiste onderwerp koppelen, ook wanneer de gebruiker ondertussen van onderwerp wisselt.

## 3. Bouw een centrale Output Scheduler

Dit is misschien wel het belangrijkste onderdeel van je architectuur.

Je kunt meerdere agents tegelijkertijd laten werken, maar je wilt niet dat meerdere agents tegelijkertijd tegen de gebruiker praten.

Daarom zou ik alle uitgaande communicatie via één centrale Output Scheduler laten lopen.

Deze scheduler beslist op basis van:

- Is de gebruiker aan het praten?
- Is de assistent momenteel aan het praten?
- Is er een antwoord dat direct gegeven moet worden?
- Is een achtergrondtaak klaar?
- Is het resultaat nog relevant?
- Is er een lopend onderwerp waarop dit resultaat betrekking heeft?

Bijvoorbeeld:

| Situatie | Actie |
|---|---|
| Gebruiker spreekt | Niet onderbreken |
| Assistent spreekt | Huidige speech laten afmaken of onderbreken op basis van prioriteit |
| Agent is klaar | Resultaat in wachtrij plaatsen |
| Gebruiker stelt nieuwe vraag | Nieuwe vraag behandelen |
| Agentresultaat is niet meer relevant | Niet spontaan uitspreken |
| Agentresultaat is belangrijk | Passend moment kiezen |

Ik zou minimaal deze outputprioriteiten hanteren:

    **1. Directe interactie**
    Hoog

  Gebruikersvragen, correcties en interrupties.
---

    **2. Lopende conversatie**
    Normaal

  Antwoorden en vervolgstappen binnen het huidige gesprek.
---

    **3. Achtergrondresultaten**
    Laag

  Resultaten van agents die niet direct noodzakelijk zijn.

Een achtergrondresultaat kan dus nooit zomaar de microfoon overnemen.

## 4. Gebruik een event-driven model

In plaats van functies die op elkaar wachten, zou ik events gebruiken.

Bijvoorbeeld:

```text
UserSpeechStarted
UserSpeechEnded
UserUtteranceReceived

TaskRequested
TaskStarted
TaskProgressUpdated
TaskCompleted
TaskFailed

ResponseGenerated
SpeechStarted
SpeechInterrupted
SpeechFinished

TopicChanged
TopicResumed
```

De Conversation Runtime reageert op deze events.

Een voorbeeld van een asynchrone taak:

```python
async def delegate_task(question, topic_id):
    task = await task_manager.create(
        question=question,
        topic_id=topic_id
    )

    result = await agent.execute(question)

    await event_bus.publish({
        "type": "TaskCompleted",
        "task_id": task.id,
        "topic_id": topic_id,
        "result": result
    })
```

Let op: `delegate_task` draait onafhankelijk van de conversation loop.

De conversation loop blijft dus gewoon beschikbaar voor nieuwe input.

## 5. Hoe ziet dat eruit in een echte conversatie?

Neem dit voorbeeld:

      **Gebruiker — 10:00:00**

      "Zoek eens een leuk hotel in Barcelona."

      **Assistent — 10:00:01**

      "Zeker, ik ga een paar opties voor je zoeken."
      Task 1 gestart

      **Gebruiker — 10:00:05**

      "Trouwens, hoe warm is het daar momenteel?"

      **Assistent — 10:00:06**

      "Het is momenteel ongeveer 18 graden."
      Task 2 afgerond

      **Agent — 10:00:09**

      Hotelresultaten komen binnen.
      Task 1 afgerond

      **Gebruiker — 10:00:10**

      "En zoek ook even een restaurant."

      **Assistent — 10:00:11**

      "Goed idee, ik zoek ook een restaurant."
      Task 3 gestart

      **Assistent — 10:00:14**

      "Ik heb inmiddels drie leuke hotels gevonden. Zal ik ze laten zien?"

Het resultaat van Task 1 is dus niet direct uitgesproken toen het binnenkwam. Het werd eerst opgeslagen en vervolgens op een geschikt moment aangeboden.

Dat onderscheid is essentieel.

## 6. Belangrijke ontwerpkeuzes

Er zijn nog een aantal problemen die je vroeg of laat tegenkomt.

**A. Resultaten kunnen verouderd raken**

Stel dat iemand vraagt om een hotel in Barcelona, maar vervolgens zegt: "Laat maar, we gaan naar Madrid."

De hotelagent in Barcelona kan nog steeds een resultaat teruggeven.

Gebruik daarom een combinatie van:

- `task_id`
- `topic_id`
- `conversation_id`
- `status`
- `cancelled_at`
- eventueel een `context_version`

Bij een topicwijziging kun je taken annuleren of hun resultaten als verouderd markeren.

**B. De gebruiker kan de assistent onderbreken**

Stel dat de assistent een resultaat aan het vertellen is en de gebruiker zegt: "Wacht even."

Dan moet je:
1. De huidige TTS-output stoppen.
2. Vastleggen tot waar de assistent gekomen was.
3. De nieuwe input verwerken.
4. Beslissen of het oude antwoord nog relevant is.
5. Eventueel later verdergaan.

Dit wordt vaak *barge-in handling* genoemd.

**C. Meerdere resultaten kunnen tegelijk binnenkomen**

Gebruik hiervoor een queue, maar behandel die niet als een simpele FIFO-queue.

Een resultaat van een agent dat een directe vraag beantwoordt, kan belangrijker zijn dan een eerder binnengekomen achtergrondresultaat.

**D. Voorkom dubbele antwoorden**

Geef ieder resultaat een unieke ID en houd bij of het al aan de gebruiker is aangeboden.

Anders kan een resultaat opnieuw uitgesproken worden wanneer een topic wordt hervat.

---

## 7. Mijn aanbevolen technische ontwerp

Ik zou uiteindelijk kiezen voor deze combinatie:

| Onderdeel | Verantwoordelijkheid |
|---|---|
| Voice pipeline | Audio, VAD, STT en TTS |
| Conversation Runtime | Centrale regie |
| Dialogue Manager | Conversatie en antwoordgeneratie |
| Topic Manager | Meerdere onderwerpen |
| Task Manager | Asynchrone agenttaken |
| Event Bus | Events en communicatie |
| Output Scheduler | Bepalen wat wanneer uitgesproken wordt |
| Context Store | Conversatie-, topic- en task-state |

Een belangrijke ontwerpregel: **agents mogen resultaten produceren, maar alleen de Conversation Runtime mag bepalen wat de gebruiker hoort.**

## 8. Nog een interessante uitbreiding: een interruptible conversation

Ik zou het systeem uiteindelijk niet alleen asynchroon maken, maar ook *interruptible*.

Dat betekent dat niet alleen agents onderling parallel werken, maar dat ook de interactie zelf op ieder moment kan veranderen.

Denk aan:

- De gebruiker begint te praten terwijl TTS nog bezig is.
- Een agent geeft een belangrijk resultaat terwijl een ander topic actief is.
- De gebruiker stelt een vervolgvraag over een eerder onderwerp.
- De gebruiker wil een eerder antwoord hervatten.
- De gebruiker annuleert een lopende opdracht.
- Twee agentresultaten komen vrijwel tegelijkertijd binnen.

Daarvoor zou ik een expliciete conversation state machine toevoegen.

stateDiagram-v2
    [*] --> Listening
    Listening --> Processing: User input
    Processing --> Listening: Background task delegated
    Processing --> Speaking: Response ready
    Speaking --> Listening: Speech finished
    Speaking --> Interrupted: User barge-in
    Interrupted --> Processing: New input
    Listening --> Speaking: Important result selected
    Listening --> Listening: Background result stored
    Speaking --> Waiting: Speech paused
    Waiting --> Speaking: Resume
    Waiting --> Processing: New user input

---

## 9. De belangrijkste vraag voor jouw ontwerp

Er is één architectuurkeuze die ik nog nader zou willen onderzoeken, omdat die veel invloed heeft op de rest.

**Wil je dat de assistent proactief terugkomt op resultaten van agents, of wil je dat resultaten alleen gebruikt worden wanneer de gebruiker er opnieuw naar vraagt?**

Bijvoorbeeld:

- **Model A — Reactive:** De agentresultaten worden opgeslagen. De assistent gebruikt ze bij een volgende relevante vraag.
- **Model B — Proactive:** De assistent kan zelf zeggen: "Overigens, ik heb inmiddels de hotels gevonden."
- **Model C — Hybrid:** De assistent bepaalt op basis van relevantie, urgentie en het verloop van het gesprek wanneer hij een resultaat spontaan aanbiedt.

Mijn voorkeur zou duidelijk naar **Model C (Hybrid)** gaan. Dat geeft je de flexibiliteit van een echte gesprekspartner, zonder dat het gesprek verandert in een verzameling agents die om beurten door elkaar heen praten.

## 3. Gebruiker

Ja C. En hoe zorgen we bijvoorbeeld sat als de gebruiker zegt: stil ff dat de agent even stil is?

## 4. Assistent

Dan zou ik een expliciet **conversation-level mute / silence-mechanisme** toevoegen. En belangrijk: dit moet niet alleen de TTS stoppen, maar ook voorkomen dat agents op de achtergrond alsnog besluiten om iets tegen de gebruiker te zeggen.

Bij Model C (Hybrid) past dit heel goed.

Ik zou het ontwerpen als een aparte **Interaction Policy Layer** tussen de agents en de Output Scheduler.

## 1. Introduceer een Silence Mode

Wanneer de gebruiker zegt "Stil ff", verandert de interactiestatus:

    **Normale modus**
    Actief

  - Assistent praat wanneer dat relevant is.
  - Agentresultaten mogen proactief worden aangeboden.
  - Belangrijke resultaten kunnen de outputplanning beïnvloeden.
---

    **Silence Mode**
    Muted

  - Geen spontane gesproken output.
  - Agenten mogen blijven werken.
  - Resultaten worden opgeslagen.
  - Nieuwe taken mogen eventueel gestart worden.
  - De gebruiker kan op ieder moment weer iets zeggen.

Het cruciale onderscheid:

**Mute betekent niet Pause.**

Je wilt meestal niet dat alle agents stoppen met werken. Je wilt dat ze stoppen met communiceren met de gebruiker.

## 2. Maak silence een expliciete state

Ik zou hiervoor een apart object in de Conversation Runtime gebruiken:

```json
{
  "conversation_id": "c123",
  "interaction_policy": {
    "mode": "silent",
    "allow_proactive_speech": false,
    "allow_background_tasks": true,
    "allow_notifications": false
  }
}
```

De Output Scheduler controleert deze state voordat hij iets laat uitspreken.

Bijvoorbeeld:

```python
async def handle_agent_result(event):
    await result_store.save(event)

    if interaction_policy.mode == "silent":
        return

    if should_proactively_present(event):
        await output_scheduler.enqueue(event)
```

Let op: controleer de silence-status ook opnieuw op het moment dat je daadwerkelijk gaat spreken. Een resultaat kan immers al in de wachtrij staan voordat de gebruiker "stil ff" zegt.

## 3. Maak onderscheid tussen verschillende soorten stilte

Ik zou niet alleen een boolean `is_muted` gebruiken. Er zijn verschillende betekenissen van stilte.

| Modus | Betekenis |
|---|---|
| `normal` | Normaal gesprek |
| `silent` | Geen spontane output |
| `listening_only` | Alleen reageren op expliciete vragen |
| `paused` | Conversatie tijdelijk gepauzeerd |
| `do_not_disturb` | Geen proactieve communicatie gedurende langere tijd |

Je kunt beginnen met alleen `normal` en `silent`. De overige modi kun je later toevoegen.

## 4. Wat gebeurt er met binnenkomende agentresultaten?

Stel dat de gebruiker dit zegt:

    **Gebruiker**
    10:00:00

  "Zoek even drie hotels in Barcelona."
---

    **Assistent**
    Task gestart

  "Komt voor elkaar."
---
  **Gebruiker**

  "Stil ff."
  Silence Mode actief
---
  **Hotelagent**

  Drie hotels gevonden.
  Resultaat opgeslagen
  Geen gesproken output.
---
  **Gebruiker**

  "Zo, wat heb je gevonden?"
  Silence Mode opgeheven
---
  **Assistent**

  "Ik heb drie hotels gevonden. De eerste is..."

Hier gebeurt iets belangrijks: het hervatten van het gesprek activeert niet automatisch alle oude berichten. De Dialogue Manager kijkt eerst welke resultaten nog relevant zijn.

## 5. Maak een verschil tussen mute en interrupt

Er is nog een belangrijk technisch detail.

Stel dat de assistent op dat moment aan het praten is en de gebruiker zegt "Stil ff".

Dan moet je onmiddellijk:

1. De lopende TTS-stream stoppen.
2. De huidige speech als interrupted markeren.
3. Eventuele nog niet uitgesproken audiofragmenten verwijderen.
4. De silence-state activeren.
5. Agentresultaten blijven verwerken, maar niet uitspreken.

Dit moet op de audiolaag gebeuren, niet pas nadat de LLM de opdracht heeft verwerkt.

Ik zou hiervoor een snelle intent detector gebruiken op de herkende spraak, met ondersteuning voor VAD en eventueel een lokale command classifier.

## 6. Eén belangrijke nuance: hoe wordt stilte opgeheven?

Hier zou ik een expliciete regel voor hanteren:

**Alleen de gebruiker kan Silence Mode opheffen, tenzij er een expliciet ingestelde uitzondering bestaat.**

Bijvoorbeeld:

- "Oké, vertel maar."
- "Je mag weer praten."
- "Wat heb je gevonden?"
- "Ga verder."

Een nieuwe vraag is in principe ook een aanwijzing dat de gebruiker weer interactie wil. Maar maak het onderscheid tussen een nieuwe vraag en een opdracht om stil te blijven expliciet in je intentafhandeling.

---

## 7. Mijn voorstel voor de uiteindelijke architectuur

    **Conversation Runtime**
    Beheert de volledige interactie

    **Interaction Policy Layer**
    Silence / Mute / Interrupt
    Mag er gesproken worden?

        **Task Manager**
        Agents blijven werken

        **Output Scheduler**
        Beheert spreekmomenten

    **Voice Output**
    TTS · Audio streaming

**Mijn belangrijkste advies:** maak `silence` een harde policy die door de volledige outputketen wordt afgedwongen. Laat nooit individuele agents zelf bepalen of ze mogen praten.

Dan kun je later ook heel eenvoudig functionaliteit toevoegen als:

- "Wacht even, ik ben aan het bellen."
- "Geef me vijf minuten."
- "Praat alleen als je iets belangrijks vindt."
- "Onderbreek me alleen als er iets urgents is."

Zo evolueert je voice-assistent van een eenvoudige vraag-en-antwoordmachine naar een echte, contextbewuste gesprekspartner.

## 5. Gebruiker

Is het mogelijk om eea op te lossen met LLMs ipv met hele exacte deterministische state?

## 6. Assistent

Ja. Sterker nog: ik denk dat een **LLM-driven conversation orchestrator met een kleine deterministische runtime-laag** een heel interessante architectuur is voor jouw toepassing.

Je hoeft niet vooraf alle mogelijke gesprekssituaties in een state machine te modelleren. Je kunt een LLM laten interpreteren wat er gebeurt, wat de bedoeling van de gebruiker is en wat de beste volgende actie is.

Maar ik zou één belangrijk onderscheid maken:

> Gebruik LLM's voor het bepalen van gedrag en intentie. Gebruik deterministische code voor het afdwingen van grenzen en het uitvoeren van acties.

Je kunt dus veel minder deterministisch modelleren dan in mijn vorige voorstel.

## 1. Laat een LLM de conversatie regisseren

Stel je een centrale LLM voor: de Conversation Orchestrator.

Deze krijgt continu relevante events binnen:

- Nieuwe gebruikersinput.
- Resultaten van agents.
- Status van de audio-output.
- Eerdere conversatiecontext.
- Lopende taken.
- Eventuele interrupties.

De LLM beslist vervolgens wat er moet gebeuren.

Bijvoorbeeld:

  **Inkomende events**

    USER
    "Zoek drie hotels in Barcelona."

    USER
    "Stil ff."

    AGENT
    "Drie hotels gevonden."

    LLM
    **Conversation Orchestrator**

    Begrijpt:
    - De gebruiker wilde stilte.
    - De hotelagent is klaar.
    - Het resultaat is relevant.
    - Er is nog geen toestemming om spontaan te spreken.

    **Besluit**

    Resultaat bewaren. Niet uitspreken. Wachten op een volgende interactie.

Het voordeel is dat je niet vooraf een specifieke overgang hoeft te programmeren van `agent_completed + silence_mode` naar `store_result`.

De LLM kan die combinatie zelf interpreteren.

## 2. Gebruik een LLM als policy engine

Ik zou de LLM niet simpelweg vragen om een antwoord te genereren, maar om een beslissing te nemen.

Bijvoorbeeld met een gestructureerde output:

```json
{
  "interpretation": {
    "user_intent": "request_silence",
    "conversation_context": "hotel_search"
  },
  "decision": {
    "speech": "stop",
    "background_tasks": "continue",
    "agent_results": "store",
    "proactive_updates": "disabled"
  },
  "next_action": "wait_for_user"
}
```

Een ander voorbeeld:

De gebruiker zegt:

"Zo, wat heb je inmiddels gevonden?"

De LLM ziet dat de hotelagent ondertussen klaar is.

```json
{
  "interpretation": {
    "user_intent": "resume_conversation",
    "topic": "hotel_search"
  },
  "decision": {
    "speech": "respond",
    "background_tasks": "continue",
    "agent_results": "use_relevant_results"
  },
  "next_action": "present_hotel_results"
}
```

Dit is veel flexibeler dan een uitgebreide state machine.

## 3. Nog interessanter: behandel de conversatie als een verzameling events

Ik zou niet proberen om één exacte actuele state te onderhouden die iedere mogelijke situatie beschrijft.

In plaats daarvan zou ik een event history gebruiken.

Bijvoorbeeld:

```text
10:00 UserAskedHotelSearch
10:01 HotelAgentStarted
10:03 UserRequestedSilence
10:04 HotelAgentCompleted
10:05 UserAskedWeather
10:06 WeatherAgentCompleted
10:07 UserResumedConversation
```

De LLM krijgt een relevante samenvatting van die events en bepaalt wat nu logisch is.

Dit lijkt meer op een menselijke gesprekspartner: iemand die zich herinnert wat er eerder is gebeurd en op basis daarvan beslist wat relevant is.

Je kunt dit combineren met een context store waarin de actuele onderwerpen en agentresultaten staan.

## 4. Waar zou ik wél deterministische code houden?

Er zijn een paar zaken die ik niet volledig aan een LLM zou overlaten.

| Onderdeel | Mijn voorkeur |
|---|---|
| Intentie interpreteren | LLM |
| Bepalen of resultaat relevant is | LLM |
| Bepalen wanneer proactief te spreken | LLM |
| Meerdere topics begrijpen | LLM |
| Agentresultaten prioriteren | LLM |
| TTS onmiddellijk stoppen | Deterministisch |
| Audioqueue beheren | Deterministisch |
| Voorkomen dat twee agents tegelijk spreken | Deterministisch |
| Controleren of spreken momenteel toegestaan is | Deterministisch |
| Task lifecycle en timeouts | Deterministisch |

Waarom?

Een LLM kan bijvoorbeeld besluiten dat het verstandig is om even stil te zijn. Maar je wilt niet dat een probabilistisch model verantwoordelijk is voor de garantie dat er geen audio meer wordt afgespeeld.

De uitvoering moet betrouwbaar zijn.

## 5. Ik zou zelfs een stap verder gaan: gebruik meerdere LLM-rollen

Je kunt de verschillende verantwoordelijkheden verdelen:

    **Conversation Orchestrator**

    Begrijpt de gehele conversatie en bepaalt de volgende stap

        **Intent Interpreter**

        Wat bedoelt de gebruiker?

        **Task Evaluator**

        Welke resultaten zijn relevant?

        **Dialogue Planner**

        Wat is een goede volgende reactie?

        **Output Policy**

        Is dit een goed moment om te spreken?

    **Deterministic Runtime**

    Voert beslissingen uit en bewaakt harde grenzen

Dit betekent overigens niet dat je vier aparte LLM-calls nodig hebt. Ik zou aanvankelijk één LLM-call gebruiken die deze rollen in één gestructureerde beslissing combineert.

Splits het pas op wanneer latency, betrouwbaarheid of complexiteit daarom vraagt.

## 6. Een belangrijk concept: conversational autonomy

Wat je eigenlijk aan het bouwen bent, is een systeem waarin de assistent zelf kan bepalen:

- Wanneer hij initiatief neemt.
- Wanneer hij wacht.
- Wanneer hij een onderwerp hervat.
- Wanneer hij informatie achterhoudt.
- Wanneer hij een gebruiker onderbreekt.
- Wanneer hij een achtergrondtaak laat doorlopen.

Dat is meer dan een traditionele voice assistant. Het is een agent die zijn eigen communicatiemomenten kan managen.

Ik zou daarom een concept introduceren dat ik `Conversational Autonomy Policy` zou noemen.

De LLM krijgt bijvoorbeeld deze opdracht:

*"Je bent verantwoordelijk voor een natuurlijke conversatie. Je mag achtergrondtaken uitvoeren en resultaten proactief aanbieden. Respecteer altijd expliciete verzoeken van de gebruiker om stilte. Zorg dat je nooit praat wanneer de gebruiker zelf spreekt. Beoordeel continu welke informatie op welk moment relevant is."*

De deterministische runtime handhaaft de harde regels.

---

## 7. Mijn concrete aanbeveling

Ik zou beginnen met een heel eenvoudige architectuur:

1. Eén centrale LLM als Conversation Orchestrator.
2. Alle gebruikersinput en agentresultaten komen als events binnen.
3. De orchestrator krijgt een context snapshot en beslist wat de volgende actie is.
4. De beslissing wordt als structured output teruggegeven.
5. Een kleine runtime voert die actie uit.
6. Bij een nieuw event wordt de orchestrator opnieuw aangeroepen.

**Eén nuance die ik belangrijk vind:** roep de orchestrator niet alleen aan wanneer de gebruiker iets zegt. Agentresultaten zijn óók aanleiding voor een nieuwe beslissing.

Zo ontstaat een event-driven, LLM-gestuurde conversatie.

Mijn gevoel is dat dit precies de architectuur is die je zoekt: niet een vooraf uitgeschreven state machine, maar een gesprek dat zich dynamisch organiseert.

**Een vraag die ik nog interessant vind:** wil je dat de orchestrator ook tijdens het spreken van de assistent continu nieuwe beslissingen kan nemen (bijvoorbeeld de huidige zin afbreken en een andere richting kiezen), of mag hij pas een nieuwe beslissing nemen zodra de huidige gesproken output klaar is? Dat heeft namelijk behoorlijk wat invloed op de architectuur.

## 7. Gebruiker

Met alle events, zoals user begint met praten, tekst is getranscribed, resultaat komt binnen etc, zijn een hoop LLM calls? Of hoe zie je dat voor je, gewoon max om de x aantal seconden een nieuwe LLM call?

## 8. Assistent

Goede vraag. Ik zou absoluut niet bij ieder event een LLM-call doen. Dat wordt duur, traag en bovendien krijg je onnodig veel concurrerende beslissingen.

Mijn voorkeur is een **event-driven systeem met intelligente batching en een LLM als decision maker op betekenisvolle momenten**.

Dus niet iedere 100 ms een LLM aanroepen, maar ook niet simpelweg iedere vijf seconden. De aanleiding voor een call is belangrijker dan de tijd.

## 1. Maak onderscheid tussen drie soorten events

Niet ieder event is even belangrijk.

| Event | LLM-call? | Waarom |
|---|---|---|
| Gebruiker begint te praten (VAD) | Nee | Alleen audio-event |
| Gebruiker stopt met praten | Nog niet | Wachten op transcriptie |
| Transcriptie beschikbaar | Ja, meestal | Betekenis interpreteren |
| Agent gestart | Nee | Technische status |
| Agent voortgang bijgewerkt | Nee | Meestal niet relevant |
| Agentresultaat binnen | Soms | Relevantie beoordelen |
| TTS gestart | Nee | Technische status |
| TTS afgelopen | Soms | Nieuwe actie kan nodig zijn |
| Gebruiker zegt "stil ff" | Ja, of snelle classifier | Directe intentie herkennen |

Het onderscheid tussen technische events en semantische events is belangrijk.

Een LLM hoeft niet te weten dat de microfoon iedere keer van status verandert. Het moet weten wat dat betekent voor de conversatie.

## 2. Gebruik een event buffer

Ik zou alle events eerst in een buffer stoppen.

    **Event stream**

    Binnenkomende events
    - UserSpeechStarted
    - TranscriptAvailable
    - AgentCompleted
    - SpeechFinished
    - TopicChanged

    **Event Buffer**

    Events verzamelen, combineren en dedupliceren
    - Nieuwe events toevoegen
    - Events groeperen
    - Onbelangrijke events overslaan

    **LLM Decision Trigger**

    Bepalen of een nieuwe beslissing nodig is

    **Conversation Orchestrator**

    Besluit over de volgende actie

Zo kun je bijvoorbeeld drie agentresultaten die binnen 200 ms binnenkomen in één LLM-call verwerken.

## 3. Gebruik event triggers in plaats van een vaste timer

Ik zou beginnen met ongeveer deze triggers:

  **Trigger A — Gebruiker heeft uitgesproken**

  LLM-call

  Transcriptie is compleet. De orchestrator bepaalt wat de gebruiker wil.

---
  **Trigger B — Agentresultaat beschikbaar**

  Conditionele LLM-call

  Alleen wanneer het resultaat potentieel relevant is. Resultaten kunnen kort worden gebufferd om meerdere resultaten samen te voegen.

---
  **Trigger C — Conversatie is vrij**

  Conditionele LLM-call

  Bijvoorbeeld wanneer TTS klaar is en er nog relevante resultaten wachten.

---
  **Trigger D — Expliciete interruptie**

  Directe actie

  "Stil ff" moet de TTS onmiddellijk stoppen. Daarvoor hoef je niet op een LLM te wachten. De LLM kan daarna de intentie en context verwerken.

## 4. En wat met iedere x seconden?

Een periodieke trigger kan nuttig zijn, maar ik zou hem niet als primaire architectuur gebruiken.

Je kunt wel een kleine scheduler gebruiken die bijvoorbeeld iedere 500 ms controleert of er gebeurtenissen zijn die nog verwerkt moeten worden.

Dat betekent niet dat je iedere 500 ms een LLM-call doet.

Bijvoorbeeld:

```python
async def conversation_runtime():
    while True:
        events = await event_buffer.collect()

        if not events:
            await asyncio.sleep(0.5)
            continue

        if should_invoke_orchestrator(events):
            decision = await orchestrator.decide(
                events=events,
                context=conversation_context
            )

            await execute(decision)
```

De functie `should_invoke_orchestrator()` is hierbij geen uitgebreide state machine. Het is een lichte trigger/filter die bepaalt of er voldoende aanleiding is voor een nieuwe beslissing.

In een productieomgeving zou ik dit event-driven maken met wake-ups in plaats van polling.

## 5. Een belangrijke optimalisatie: geef de LLM niet alle events

Stel dat de volgende gebeurtenissen binnenkomen:

```text
10:00:00 UserSpeechStarted
10:00:01 PartialTranscript: "Zoek eens..."
10:00:01 PartialTranscript: "Zoek eens een hotel..."
10:00:02 PartialTranscript: "Zoek eens een hotel in Barcelona."
10:00:02 UserSpeechEnded
10:00:02 TranscriptFinal
10:00:03 HotelAgentStarted
10:00:04 AgentProgress: 20%
10:00:05 AgentProgress: 40%
10:00:06 AgentProgress: 60%
```

De orchestrator hoeft alleen dit te zien:

```json
{
  "new_events": [
    {
      "type": "user_request",
      "text": "Zoek eens een hotel in Barcelona."
    }
  ]
}
```

De technische events zijn al verwerkt door de runtime.

Dit scheelt enorm in tokens en maakt de context begrijpelijker.

## 6. Mijn voorkeursmodel: event-driven + opportunistic orchestration

Ik zou uiteindelijk drie mechanismen combineren:

| Mechanisme | Frequentie | Doel |
|---|---|---|
| Realtime audio handlers | Continu | Audio en interrupties |
| Event-driven orchestration | Bij betekenisvolle events | Conversatiebeslissingen |
| Periodieke housekeeping | Bijvoorbeeld elke 5 seconden | Vergeten taken, timeouts, achterstallige resultaten |

Die laatste is vooral voor onderhoud, niet voor het voeren van het gesprek.

  **Voorbeeld van de timing**
  Illustratief scenario

      10:00:00

      Gebruiker begint te praten. Geen LLM-call.

      10:00:02

      Transcript compleet. LLM-call 1.

      10:00:03

      Agent gestart. Geen LLM-call.

      10:00:05

      Gebruiker zegt "stil ff". TTS onmiddellijk stoppen; LLM-call 2 voor interpretatie.

      10:00:08

      Twee agentresultaten binnen. Eventbuffer verzamelt ze.

      10:00:09

      Eén LLM-call 3 voor beide resultaten. Besluit: bewaren.

      10:00:20

      Gebruiker vraagt "wat heb je gevonden?". LLM-call 4.

## 7. Nog een architectuurkeuze die ik zou overwegen

Je kunt de orchestrator ook een soort *long-running agent* maken met een eigen event queue.

In plaats van:

`Event → nieuwe LLM-call → beslissing → klaar`

krijg je:

`Event → queue → orchestrator → beslissing → wachten op volgend relevant event`

De orchestrator bewaart daarbij zijn context en krijgt bij iedere nieuwe beslissing een compacte update. Je hoeft dus niet steeds de hele conversatie opnieuw aan te bieden.

**Mijn concrete advies:** begin met één centrale LLM-orchestrator, event batching, semantische triggers en een deterministische audio-interruptielaag. Geen periodieke LLM-calls. Daarmee krijg je een systeem dat snel reageert, relatief goedkoop is en toch flexibel genoeg is om meerdere gelijktijdige onderwerpen en agents te managen.

## 9. Gebruiker

Los van resultaten zijn er ook veel situaties waar een agent iets aan de gebruiker wil vragen om daarna wellicht verder te kunnen

## 10. Assistent

Ja! En dit maakt de architectuur eigenlijk nog interessanter. Want een agent hoeft niet alleen een resultaat terug te geven, maar kan ook tijdens de uitvoering aangeven dat hij input van de gebruiker nodig heeft.

Bijvoorbeeld:

- Een reisagent vraagt: "Wat is je budget voor het hotel?"
- Een boekingsagent vraagt: "Voor hoeveel personen?"
- Een programmeeragent vraagt: "Welke programmeertaal gebruik je?"
- Een onderzoeksagent vraagt: "Bedoel je de Nederlandse of Belgische markt?"

Dit is een ander type event dan `AgentCompleted`.

Ik zou hiervoor een expliciet concept introduceren: **Agent Interaction Requests**.

## 1. Agents mogen interactieverzoeken indienen

Een agent krijgt niet rechtstreeks controle over de voice-interface. Hij kan wel een verzoek indienen bij de Conversation Orchestrator.

Bijvoorbeeld:

```json
{
  "type": "AgentNeedsInput",
  "task_id": "hotel_search_123",
  "topic_id": "barcelona_trip",
  "question": "Wat is je maximale budget per nacht?",
  "reason": "Budget is required to filter hotels",
  "priority": "normal",
  "blocking": true
}
```

De agent zegt dus eigenlijk:

*"Ik kan niet goed verder zonder antwoord op deze vraag."*

De orchestrator beslist vervolgens wat ermee gebeurt.

Dat laatste is belangrijk: de agent bepaalt niet zelf wanneer hij de gebruiker onderbreekt.

## 2. De orchestrator wordt een soort gesprekssupervisor

Stel dat de volgende situatie ontstaat:

1. De gebruiker vraagt om hotels in Barcelona.
2. De hotelagent wil het budget weten.
3. Tegelijkertijd vraagt de gebruiker iets over het weer.
4. De hotelagent wacht ondertussen op input.

De orchestrator kan besluiten:

- Eerst de weervraag beantwoorden.
- Daarna de budgetvraag stellen.
- De hotelagent in de tussentijd laten wachten.

Of, wanneer de gebruiker expliciet stilte heeft gevraagd, de vraag voorlopig bewaren.

  **Meerdere actieve processen**

      **Hotelagent**
      Wacht op input

    "Wat is je budget per nacht?"

      **Weeragent**
      Klaar

    "Het is momenteel 18 graden."

      **Gebruiker**
      Actief

    "Hoe zit het met het weer?"

---

    **Orchestrator beslist**

    Eerst het weer beantwoorden. Daarna eventueel de budgetvraag stellen.

## 3. Maak onderscheid tussen drie soorten agentvragen

Dit vind ik een belangrijke ontwerpkeuze.

| Type | Betekenis | Gedrag |
|---|---|---|
| `blocking` | Agent kan niet verder | Vraag moet uiteindelijk gesteld worden |
| `optional` | Antwoord verbetert resultaat | Vraag alleen als het gesprek het toelaat |
| `confirmation` | Gebruiker moet iets goedkeuren | Expliciete bevestiging nodig |

Voorbeelden:

**Blocking**

"Wat is je budget?"

Zonder budget kan de agent niet goed verder.

**Optional**

"Heb je een voorkeur voor een hotel met zwembad?"

De agent kan ook zonder dit antwoord doorgaan.

**Confirmation**

"Ik heb een hotel gevonden voor € 250 per nacht. Zal ik het boeken?"

Dit is een expliciete gebruikersbeslissing.

## 4. De orchestrator moet vragen kunnen combineren

Hier zit volgens mij een van de grootste voordelen van een LLM-gestuurde aanpak.

Stel dat drie agents tegelijkertijd vragen indienen:

```text
Hotelagent:
Wat is je budget per nacht?

Vluchtagent:
Wil je rechtstreeks vliegen?

Restaurantagent:
Heb je dieetvoorkeuren?
```

Een deterministisch systeem zou mogelijk drie losse vragen afhandelen.

Een LLM kan begrijpen dat het beter is om te zeggen:

"Ik ben een paar dingen aan het uitzoeken. Wat is je hotelbudget, wil je rechtstreeks vliegen en heb je dieetvoorkeuren?"

Of misschien is het beter om alleen de eerste vraag te stellen en de rest later.

De orchestrator kan zelfs dubbele vragen herkennen. Als de gebruiker eerder al zijn budget heeft genoemd, hoeft de hotelagent dat niet opnieuw te vragen.

**Belangrijk:** combineer vragen alleen als dat natuurlijk is. Drie onderwerpen tegelijk uitvragen kan ook belastend zijn.

## 5. Voeg een Interaction Queue toe

Naast je bestaande task queue en output queue zou ik een queue voor interactieverzoeken maken.

    **Agent Workers**

    Resultaten en vragen produceren

        **Result Queue**

        Agent heeft iets gevonden

        **Interaction Queue**

        Agent heeft input nodig

    **Conversation Orchestrator**

    Interpreteert, prioriteert en combineert

    **Output Scheduler**

    Bepaalt wanneer de vraag gesteld wordt

De twee queues zijn allebei bronnen voor de orchestrator. Een agentvraag kan net zo belangrijk zijn als een agentresultaat.

## 6. Hoe ziet de event flow eruit?

Een voorbeeld:

```text
User: Zoek een hotel in Barcelona
  |
  v
Orchestrator
  |
  v
Hotel Agent gestart
  |
  v
AgentNeedsInput:
"Wat is je budget?"
  |
  v
Interaction Queue
  |
  v
Orchestrator
  |
  +-- Gebruiker is aan het praten?
  |      Ja -> wachten
  |
  +-- Gebruiker heeft stilte gevraagd?
  |      Ja -> vraag bewaren
  |
  +-- Vraag nog relevant?
  |      Nee -> intrekken
  |
  +-- Goed moment?
         Ja -> vraag stellen
                |
                v
          User antwoordt
                |
                v
          Antwoord naar Hotel Agent
                |
                v
          Hotel Agent gaat verder
```

## 7. Nog een belangrijk inzicht: agents hoeven niet altijd op hun vraag te wachten

Ik zou agents ook de mogelijkheid geven om verder te werken met aannames.

Bijvoorbeeld:

De hotelagent vraagt naar het budget, maar kan ondertussen alvast hotels in verschillende prijsklassen zoeken.

Dan wordt het interactieverzoek:

```json
{
  "type": "AgentNeedsInput",
  "blocking": false,
  "question": "Wat is je budget?",
  "fallback": "Search across multiple price ranges"
}
```

Dit voorkomt dat het hele systeem onnodig stilvalt.

---

## 8. Mijn voorstel voor het totale ontwerp

Ik zou uiteindelijk drie soorten boodschappen vanuit agents ondersteunen:

| Agent message | Betekenis |
|---|---|
| `ResultAvailable` | Ik heb iets gevonden |
| `InputRequired` | Ik heb informatie nodig |
| `ApprovalRequired` | Ik heb toestemming nodig |

De Conversation Orchestrator behandelt alle drie op dezelfde manier: als nieuwe informatie waarop hij een conversatiebeslissing moet nemen.

Dat levert een heel elegant principe op:

**Agents voeren taken uit. Agents mogen om hulp vragen. Maar de Conversation Orchestrator beheert altijd het gesprek met de gebruiker.**

En daarmee hoef je niet meer voor iedere agent een eigen dialoog te bouwen. Je kunt tientallen agents hebben die allemaal op dezelfde manier met de gebruiker kunnen interacteren.

Dat is volgens mij een heel krachtige basis voor jouw voice-assistent.

## 11. Gebruiker

Dat met task id en topic id weet ik niet zeker. Misschien werkt een soort gelaagde/stack structuur beter?

## 12. Assistent

Ja, ik denk dat een **gelaagde structuur met een stack** hier zelfs natuurlijker kan zijn dan overal expliciet `task_id` en `topic_id` aan hangen.

Het belangrijkste is dat je onderscheid maakt tussen drie dingen:

1. **Waar zijn we in het gesprek?**
2. **Welke werkzaamheden lopen er op de achtergrond?**
3. **Welke openstaande vragen of resultaten vragen aandacht?**

Die hoeven niet allemaal dezelfde structuur te hebben.

## 1. Denk in een conversation stack

Je kunt de conversatie zien als een stack van contexten. De bovenste context is waar de gebruiker op dit moment mee bezig is.

Bijvoorbeeld:

      **Actieve context**
      Top of stack

    **Hotel zoeken in Barcelona**

    De gebruiker bespreekt momenteel hotels.

    **Onderliggende context**

    Vakantieplanning Barcelona

    Vluchten, data, reisgezelschap en algemene voorkeuren.

    **Eerdere context**

    Weekendje Parijs

    Een eerder onderwerp dat eventueel hervat kan worden.

Als de gebruiker tussendoor vraagt: "En hoe zit het met het weer daar?", hoeft de orchestrator niet een compleet nieuwe topic-structuur te maken. De LLM kan begrijpen dat dit waarschijnlijk bij Barcelona hoort.

## 2. Tasks hoeven niet in die stack te zitten

Dit is volgens mij het belangrijke onderscheid.

Een agenttaak kan op de achtergrond blijven draaien, ook als de gebruiker ondertussen met iets anders bezig is.

Bijvoorbeeld:

  **Conversation stack**

    Actief: hotelkeuze Barcelona

    Onderliggend: vakantieplanning Barcelona

---
  **Background tasks**

    Vluchten vergelijken
    Running

    Hotels zoeken
    Waiting for input

    Weersverwachting ophalen
    Completed

De stack beschrijft dus de conversational focus. De takenlijst beschrijft wat het systeem aan het doen is.

## 3. Waar horen agentvragen dan?

Ik zou agentvragen niet rechtstreeks aan een topic koppelen, maar aan een **openstaande interaction**.

Bijvoorbeeld:

```json
{
  "request_id": "req_42",
  "question": "Wat is je maximale budget per nacht?",
  "status": "pending",
  "blocking": true,
  "source": "hotel_search_agent",
  "context_hint": "Barcelona hotel search"
}
```

De orchestrator hoeft niet per se een `task_id` of `topic_id` te kennen om te begrijpen wat er bedoeld wordt. Hij kan de vraag interpreteren aan de hand van de actuele stack en de beschikbare achtergrondinformatie.

Wel zou ik een unieke `request_id` behouden. Zodra de gebruiker antwoord geeft, moet je namelijk weten welke openstaande vraag beantwoord is.

## 4. De LLM beheert de contextuele relaties

Bijvoorbeeld:

- De gebruiker praat over Barcelona.
- De hotelagent vraagt om een budget.
- De gebruiker vraagt tussendoor iets over vluchten.
- De vluchtagent levert resultaten.
- De gebruiker zegt: "Doe maar maximaal 200 euro."
- De LLM begrijpt dat dit waarschijnlijk het hotelbudget betreft, niet het vluchtbudget.
- Het antwoord wordt aan de juiste openstaande interaction gekoppeld.

Als er meerdere mogelijke interpretaties zijn, kan de LLM verduidelijking vragen.

Je hoeft dus niet vooraf iedere mogelijke relatie als een harde structuur te modelleren.

## 5. Mijn voorstel: een hybride model

Ik zou uiteindelijk drie afzonderlijke structuren gebruiken:

| Structuur | Verantwoordelijkheid |
|---|---|
| Conversation stack | Actieve en onderliggende gespreksonderwerpen |
| Task registry | Lopende en afgeronde agenttaken |
| Interaction queue | Openstaande vragen, goedkeuringen en resultaten die aandacht vragen |

De LLM bepaalt hoe deze structuren inhoudelijk met elkaar samenhangen. De runtime bewaakt alleen de technische lifecycle en correlatie.

**Een belangrijke nuance:** een stack werkt goed voor tijdelijke focus en terugkeren naar eerdere onderwerpen, maar niet als enige opslagstructuur. Meerdere onderwerpen kunnen immers parallel actief zijn. Daarom zou ik de stack zien als een *focusmechanisme*, niet als de volledige representatie van het gesprek.

Mijn voorkeur zou dus zijn: **een conversation stack voor de dialoog, een losse task registry voor agents en een interaction queue voor alles wat de gebruiker moet beantwoorden of horen.** Dat geeft je flexibiliteit zonder dat je een uitgebreide deterministische state machine hoeft te bouwen.

## 13. Gebruiker

Ok dit is wel veel om in een keer te implementeren. Hoe doe ik dit stap voor stap en controleerbaar en beheersbaar?

## 14. Assistent

Ik zou dit vooral niet in één keer bouwen. Sterker nog: ik zou bewust beginnen met een heel eenvoudige architectuur en pas nieuwe concepten toevoegen zodra je in de praktijk tegen de beperkingen aanloopt.

Mijn advies: **bouw eerst een werkende centrale orchestrator met één agent. Maak die vervolgens geschikt voor meerdere agents, meerdere onderwerpen en uiteindelijk complexere interacties.**

Hieronder een gefaseerd stappenplan.

# Implementatie in 6 fases

    **Fase 1 — Eén centrale orchestrator**

    Begin hiermee

    Bouw alleen:
    - Voice input (STT).
    - Eén centrale LLM.
    - Eén agent die een taak uitvoert.
    - Voice output (TTS).

    De centrale LLM ontvangt de gebruikersvraag, beslist of de agent nodig is en verwerkt het resultaat.

    Nog geen conversation stack, interaction queue of complexe task manager.

    **Doel:** een volledige vraag-en-antwoordcyclus werkt betrouwbaar.

    **Fase 2 — Asynchrone agentresultaten**

    Laat de agent zelfstandig op de achtergrond werken.

    Introduceer één eenvoudig eventtype:

    ```json
    {
      "type": "AgentResult",
      "result": "Ik heb drie opties gevonden."
    }
    ```

    De orchestrator ontvangt dit resultaat en beslist of het relevant is om aan de gebruiker te vertellen.

    Begin met één regel: resultaten worden niet automatisch uitgesproken terwijl de gebruiker praat.

    **Doel:** agents kunnen onafhankelijk werken zonder de conversatie over te nemen.

    **Fase 3 — Agenten mogen vragen stellen**

    Introduceer één nieuw eventtype:

    ```json
    {
      "type": "AgentNeedsInput",
      "request_id": "req_123",
      "question": "Wat is je maximale budget?"
    }
    ```

    De centrale LLM bepaalt wanneer de vraag aan de gebruiker wordt gesteld.

    Bewaar de openstaande vraag. Als de gebruiker antwoord geeft, laat je de LLM bepalen bij welke vraag het antwoord hoort.

    **Doel:** een agent kan vastlopen op ontbrekende informatie en via de orchestrator verder geholpen worden.

    **Fase 4 — Output en interrupties beheersen**

    Introduceer een eenvoudige outputmanager.

    Die bewaakt:
    - Of de gebruiker aan het praten is.
    - Of de assistent aan het praten is.
    - Of er nog resultaten klaarstaan.
    - Of de gebruiker om stilte heeft gevraagd.

    Maak stilte een harde technische blokkade voor TTS.

    **Doel:** geen ongewenste onderbrekingen of spontane spraak.

    **Fase 5 — Meerdere agents en onderwerpen**

    Pas nu introduceer je:
    - Een eenvoudige task registry.
    - Een conversation stack voor de actieve gespreksonderwerpen.
    - Meerdere parallelle agenttaken.
    - Een interaction queue voor openstaande vragen en resultaten.

    Begin met twee agents en twee onderwerpen. Maak het pas complexer als die situatie goed werkt.

    **Doel:** meerdere activiteiten kunnen naast elkaar bestaan zonder dat antwoorden door elkaar lopen.

    **Fase 6 — LLM krijgt meer regie**

    Nu kun je de centrale LLM meer verantwoordelijkheid geven:
    - Onderwerpen herkennen en hervatten.
    - Bepalen welke agentvraag prioriteit heeft.
    - Vragen combineren.
    - Resultaten uitstellen.
    - Beslissen wanneer iets proactief verteld moet worden.

    Je hoeft dit niet vooraf allemaal te programmeren. Laat de praktijk bepalen welke beslissingen de LLM moet nemen.

    **Doel:** een flexibele, natuurlijke assistent.

# Hoe houd je dit beheersbaar?

Ik zou vanaf het begin drie dingen inbouwen.

## 1. Een eventlog

Sla alle belangrijke gebeurtenissen op, bijvoorbeeld:

```text
10:00 UserSpeechReceived
10:00 AgentStarted
10:01 AgentNeedsInput
10:01 InteractionPresented
10:02 UserAnswered
10:02 AgentResumed
10:03 AgentResultReceived
10:03 AssistantStartedSpeaking
10:04 AssistantFinishedSpeaking
```

Hiermee kun je achteraf precies reconstrueren wat er gebeurd is.

Dit is enorm waardevol bij debugging van een asynchrone voice-assistent.

## 2. Een testscenario per nieuwe functionaliteit

Maak vaste scenario's die je bij iedere uitbreiding opnieuw kunt uitvoeren.

Bijvoorbeeld:

| Scenario | Verwacht gedrag |
|---|---|
| Gebruiker stelt een vraag | Agent wordt gestart |
| Agent levert resultaat | Orchestrator verwerkt resultaat |
| Agent stelt een vraag | Gebruiker krijgt de vraag |
| Gebruiker onderbreekt assistent | TTS stopt direct |
| Gebruiker zegt "stil ff" | Geen spontane spraak |
| Agentresultaat komt tijdens stilte | Resultaat wordt bewaard |
| Twee agents leveren resultaat | Resultaten worden beheerst afgehandeld |

Zo voorkom je dat een nieuwe functionaliteit oude functionaliteit stukmaakt.

## 3. Houd de runtime bewust klein

Ik zou in het begin maar een paar harde technische regels implementeren:

- Er is maximaal één actieve TTS-output.
- De gebruiker kan TTS onmiddellijk onderbreken.
- Stilte blokkeert alle nieuwe gesproken output.
- Agenten mogen nooit rechtstreeks met de gebruiker communiceren.
- Elk agentresultaat en elke agentvraag wordt geregistreerd.
- Alleen de centrale orchestrator bepaalt wat de gebruiker te horen krijgt.

De rest mag in eerste instantie door de LLM worden geïnterpreteerd en geregeld.

---

# Mijn advies: werk met duidelijke oplevercriteria

Ik zou iedere fase pas afsluiten als de bijbehorende scenario's betrouwbaar werken.

  **Eerste concrete mijlpaal**

  MVP 1
  Een gebruiker stelt een vraag, de centrale LLM start één agent, de agent werkt asynchroon, levert een resultaat terug en de centrale LLM vertelt het resultaat aan de gebruiker.

  Nog geen:
  - Conversation stack.
  - Meerdere agents.
  - Meerdere onderwerpen.
  - Agentvragen.
  - Complexe prioriteiten.

  **Als dit stabiel werkt, heb je een goede basis om op voort te bouwen.**

## Eén belangrijke ontwerpkeuze voor nu

Ik zou vanaf dag één wel een eenvoudig eventformaat gebruiken, ook al heb je maar één agent. Daarmee voorkom je dat je later de hele communicatie tussen componenten moet ombouwen.

Maar ik zou de `task_id`, `topic_id`, stack en andere relaties nog niet allemaal implementeren. Voeg ze pas toe als er een concrete behoefte ontstaat.

**Mijn voorstel voor de volgende stap:** ontwerp eerst samen de minimale architectuur voor fase 1, inclusief de componenten, hun verantwoordelijkheden en de berichten die ze uitwisselen. Dan heb je een concreet eerste bouwplan in plaats van een groot architectuurproject.

## 15. Gebruiker

Kun je een voorbeeld geven van hoe in fase 6 een complexe beslissing wordt genomen door de centrale LLM? Wat is allemaal in de inputM

## 16. Assistent

Zeker. In fase 6 wordt de centrale LLM eigenlijk de **conversation manager**: hij krijgt niet alleen het laatste gebruikersbericht, maar ook een compacte momentopname van wat er in het systeem gebeurt.

Op basis daarvan beslist hij bijvoorbeeld:

- Welk onderwerp op dit moment relevant is.
- Welke agentresultaten hij nu moet melden.
- Welke agentvragen hij aan de gebruiker moet stellen.
- Of hij een onderwerp tijdelijk moet parkeren.
- Of hij meerdere vragen kan combineren.
- Of hij beter even niets zegt.

Het belangrijkste ontwerpprincipe: je geeft de LLM niet alle ruwe technische events en de volledige historie mee. Je geeft hem een **samengestelde context met de relevante actuele toestand**.

## 1. Een concreet complex scenario

Stel dat de gebruiker een vakantie naar Barcelona aan het plannen is.

Er gebeuren tegelijkertijd een aantal dingen:

1. De gebruiker is bezig met het kiezen van een hotel.
2. De vluchtagent heeft drie geschikte vluchten gevonden.
3. De hotelagent vraagt wat het maximale budget per nacht is.
4. De restaurantagent heeft een restaurant gevonden, maar wil weten of de gebruiker vegetarisch eet.
5. De gebruiker zegt: "Ik wil eigenlijk niet meer dan 200 euro per nacht uitgeven. En hoe laat vertrekt die eerste vlucht?"

De centrale LLM moet nu begrijpen:
- De eerste zin beantwoordt de vraag van de hotelagent.
- De tweede zin gaat over de vluchtresultaten.
- De restaurantvraag is op dit moment niet relevant.
- De gebruiker heeft twee gespreksonderwerpen in één beurt aangesneden.

Dat is precies het soort beslissing waarvoor je de LLM wilt inzetten.

## 2. Wat krijgt de centrale LLM als input?

Ik zou de input uit ongeveer zes onderdelen opbouwen.

  **A. Laatste gebruikersbericht**

  ```json
  {
    "transcript": "Ik wil eigenlijk niet meer dan 200 euro per nacht uitgeven. En hoe laat vertrekt die eerste vlucht?",
    "speaker": "user",
    "is_final": true
  }
  ```
---
  **B. Gesprekscontext**

  ```json
  {
    "active_focus": "Hotelkeuze Barcelona",
    "recent_context": [
      "Gebruiker plant een vakantie naar Barcelona",
      "Gebruiker vergelijkt hotels en vluchten"
    ],
    "recent_assistant_message": "Ik zoek ondertussen hotels en vluchten voor je."
  }
  ```
---
  **C. Lopende taken**

  ```json
  {
    "tasks": [
      {
        "name": "Hotel zoeken",
        "status": "waiting_for_input"
      },
      {
        "name": "Vluchten vergelijken",
        "status": "completed",
        "summary": "Drie geschikte vluchten gevonden"
      },
      {
        "name": "Restaurant zoeken",
        "status": "running"
      }
    ]
  }
  ```
---
  **D. Openstaande interacties**

  ```json
  {
    "pending_requests": [
      {
        "request_id": "req_hotel_1",
        "question": "Wat is je maximale budget per nacht?",
        "source": "Hotelagent",
        "status": "pending"
      },
      {
        "request_id": "req_food_1",
        "question": "Eet je vegetarisch?",
        "source": "Restaurantagent",
        "status": "pending"
      }
    ]
  }
  ```
---
  **E. Beschikbare resultaten**

  ```json
  {
    "results": [
      {
        "source": "Vluchtenagent",
        "summary": "Drie vluchten gevonden.",
        "details": [
          {
            "id": "flight_1",
            "departure": "08:30",
            "arrival": "10:45"
          },
          {
            "id": "flight_2",
            "departure": "11:15",
            "arrival": "13:30"
          }
        ],
        "status": "not_yet_presented"
      }
    ]
  }
  ```
---
  **F. Runtime- en outputstatus**

  ```json
  {
    "user_is_speaking": false,
    "assistant_is_speaking": false,
    "silence_mode": false,
    "pending_audio": false
  }
  ```

Daarnaast krijgt de LLM natuurlijk een vaste system prompt met zijn rol, verantwoordelijkheden, regels en de beschikbare acties.

## 3. Wat moet de LLM vervolgens beslissen?

De centrale LLM verwerkt alle informatie in samenhang.

In dit voorbeeld zou hij ongeveer tot deze beslissingen komen:

| Onderdeel | Beslissing |
|---|---|
| Hotelvraag | Budget van €200 registreren als antwoord |
| Hotelagent | Hervatten met budget van €200 |
| Vluchtresultaat | Nu bespreken |
| Restaurantvraag | Nog even uitstellen |
| Gespreksfocus | Vluchten tijdelijk bespreken, daarna hotels hervatten |

Het resultaat van de LLM moet niet alleen een antwoordtekst zijn. Het moet ook een set gestructureerde acties bevatten.

Bijvoorbeeld:

## 4. Voorbeeld van de LLM-output

```json
{
  "actions": [
    {
      "type": "answer_agent_request",
      "request_id": "req_hotel_1",
      "answer": {
        "max_budget_per_night": 200,
        "currency": "EUR"
      }
    },
    {
      "type": "resume_task",
      "task": "Hotel zoeken"
    },
    {
      "type": "present_result",
      "source": "Vluchtenagent",
      "result_id": "flight_results_1"
    },
    {
      "type": "defer_agent_request",
      "request_id": "req_food_1"
    }
  ],
  "response": {
    "speak": true,
    "text": "Prima, ik houd maximaal 200 euro per nacht aan voor de hotels. De eerste vlucht vertrekt om half negen 's ochtends."
  },
  "next_focus": "Vluchten Barcelona"
}
```

De runtime controleert vervolgens of de acties toegestaan en uitvoerbaar zijn. Hij stuurt het budget naar de hotelagent, markeert het vluchtresultaat als gepresenteerd en laat de TTS de reactie uitspreken.

De LLM mag dus een beslissing voorstellen, maar de runtime voert die gecontroleerd uit.

## 5. Moet je dit allemaal bij iedere LLM-call meesturen?

Nee. Dat zou onnodig duur en inefficiënt worden.

Ik zou werken met een **context builder** tussen de runtime en de centrale LLM.

    **Eventbronnen**

    Gebruiker · Agents · Voice pipeline · Timers

    **Context Builder**

    Filtert, combineert en actualiseert relevante informatie

    **Centrale LLM**

    Interpreteert de situatie en bepaalt de volgende acties

    **Action Executor**

    Valideert en voert acties uit

    **Agents / Voice output / Context update**

De Context Builder zorgt bijvoorbeeld dat:
- Een voortgangsmelding van een agent niet iedere keer een volledige LLM-call veroorzaakt.
- Een nieuw agentresultaat alleen de relevante informatie toevoegt.
- Een gebruikersantwoord samen met openstaande vragen wordt aangeboden.
- De meest recente conversatiecontext beschikbaar blijft.
- Oude, niet-relevante gesprekshistorie wordt weggelaten.

## 6. Wat zou ik bewust niet in de input stoppen?

Ik zou niet standaard meesturen:
- Alle ruwe events sinds het begin van de sessie.
- Alle interne logs van iedere agent.
- Volledige resultaten als alleen een samenvatting nodig is.
- Alle historische gespreksonderwerpen.
- Technische details zoals interne timers, retries en netwerkstatus.

Die informatie blijft beschikbaar in je runtime en opslag. De LLM krijgt alleen wat hij nodig heeft om de volgende beslissing te nemen.

## 7. Een belangrijk inzicht: de LLM hoeft niet alles zelf te onthouden

Ik zou de centrale LLM behandelen als een soort tijdelijke beslisser.

Hij krijgt een actuele momentopname, neemt een beslissing en geeft acties terug. Bij een volgende beslissing krijgt hij opnieuw een bijgewerkte momentopname.

Je hoeft dus niet te vertrouwen op het interne geheugen van het model om te weten welke agents actief zijn of welke vragen nog openstaan.

**Mijn belangrijkste advies:** bouw uiteindelijk één centrale LLM-interface met drie onderdelen:

1. `Context`: wat gebeurt er op dit moment?
2. `Decision`: wat moet er volgens de LLM gebeuren?
3. `Actions`: welke concrete acties mag de runtime uitvoeren?

Dat maakt het systeem goed te testen. Je kunt namelijk exact dezelfde context opnieuw aanbieden en controleren of de LLM een logische beslissing neemt, zonder dat je daarvoor je hele voice-systeem hoeft te draaien.

---

If you want, I can:

- Voorbeeld architectuur ontwerpen in fase 1
- Scenario's voor test en debugging maken
- Concreet voorbeeld van outputmanager uitwerken
