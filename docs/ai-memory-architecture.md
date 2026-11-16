# AI Memory Architecture — Workshop Kiosk

**Status:** design direction (not yet built)
**Scope:** how the AI-led kiosk remembers _per user_, _per team/territory_, and _per org_ — what worked, what didn't, and what to expect — reusing the existing `Kiosk_App_Config__c` object rather than introducing a new one.

---

## 1. Goal

Today the kiosk stores a little UI state per worker (`Worker:<ServiceResourceId>` → theme, pinned list, work-type chips, last work order/tab). We want to grow that from _UI preferences_ into _behavioural memory_ that the AI co-worker reads before it briefs, guides, flags, and forecasts — and writes back to after every interaction.

Three questions the memory must answer:

| Scope                | Question it answers                           | Keyed to           |
| -------------------- | --------------------------------------------- | ------------------ |
| **Personal**         | "How does _this worker_ work?"                | `ServiceResource`  |
| **Team / territory** | "How does _this workshop_ behave?"            | `ServiceTerritory` |
| **Org / fleet**      | "What's true across _all of Rio Tinto Rail_?" | singleton          |

And one cross-cutting signal, **outcome memory** — _what worked / what didn't / what to expect_ — captured from every AI suggestion as **accept / correct / ignore**.

---

## 2. Why reuse `Kiosk_App_Config__c` (no new object)

The object already has exactly the right shape and access discipline:

- One record per scope, keyed by `Name` — the convention is already live: `Default` (org settings) and `Worker:<ServiceResourceId>` (per-worker prefs).
- Payload is a single `Settings_JSON__c` Long Text Area (131,072 chars) — schema-flexible, versionable, no field sprawl.
- Token-scoped Apex accessors already enforce that a worker can only read/write **their own** record (the worker id comes from the validated HMAC token, never the client).
- `mergeConfig` / `saveKioskConfig` / `getWorkerPrefs` / `saveWorkerPrefs` already implement the merge-with-defaults + upsert-by-Name pattern.

So the memory layer is **new record-name scopes + new JSON sections + a few new fields for things we need to query or cap**, not a new data model.

### New record-naming scopes

| `Name` value                     | Holds                                              | Who writes                           |
| -------------------------------- | -------------------------------------------------- | ------------------------------------ |
| `Default`                        | org settings (existing) + org/fleet memory section | Admin + batch rollup                 |
| `Worker:<ServiceResourceId>`     | per-worker prefs (existing) + personal memory      | the worker's session (token-scoped)  |
| `Territory:<ServiceTerritoryId>` | **new** — team/territory memory                    | supervisor session + batch rollup    |
| `Fleet`                          | **new** — org/fleet learned stats & model pointers | batch / Einstein / Data Cloud writer |

> `Default` already exists and is read widely; keep org _settings_ there. Put heavier learned **fleet** stats under a dedicated `Fleet` record so a large learned payload never bloats the hot-path settings read.

---

## 3. New fields on `Kiosk_App_Config__c`

`Settings_JSON__c` stays the home for the JSON payload. We add a small number of **typed, indexed fields** only for the things we must filter/report on without parsing JSON, and to keep the config blob and the memory blob separable.

| Field (API name)    | Type                                             | Purpose                                                                                                                                                                                    |
| ------------------- | ------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `Memory_JSON__c`    | Long Text Area (131072)                          | The structured memory payload (schema in §4). Kept **separate from** `Settings_JSON__c` so UI settings and learned memory version independently and a memory reset never touches settings. |
| `Scope_Type__c`     | Picklist (`Org`, `Territory`, `Worker`, `Fleet`) | Lets batch jobs and reports query a scope without string-parsing `Name`. Set on write.                                                                                                     |
| `Scope_Ref_Id__c`   | Text(18) (ExternalId, indexed)                   | The `ServiceResourceId` / `ServiceTerritoryId` this record is about (blank for `Org`/`Fleet`). Enables fast joins in rollup jobs.                                                          |
| `Memory_Version__c` | Number(4,0)                                      | Schema version of `Memory_JSON__c`, so migrations are safe.                                                                                                                                |
| `Memory_Updated__c` | DateTime                                         | Last memory write — used for staleness/decay and "as of" in briefs.                                                                                                                        |
| `Memory_Locked__c`  | Checkbox                                         | Supervisor/worker can freeze a record's memory (e.g. a corrected fact that must not be re-learned over).                                                                                   |

Everything else lives inside `Memory_JSON__c`. Rationale for not exploding into many fields: the memory shape will evolve fast; JSON keeps that cheap, and the six fields above are the only ones we need to **query by** rather than **read whole**.

---

## 4. `Memory_JSON__c` schema

One schema, used at every scope; each scope fills the sections that make sense for it. All sections optional; readers merge-with-defaults exactly like `mergeConfig` does today.

```jsonc
{
  "v": 1, // mirrors Memory_Version__c
  "scope": "Worker", // Org | Territory | Worker | Fleet
  "refId": "0Hn...", // ServiceResource / ServiceTerritory Id
  "updated": 1731800000000,

  // ---- A. Profile: stable facts about this scope ----
  "profile": {
    "skillTags": ["brake-lead", "wheelset"], // worker: certifications/competence
    "experienceLevel": "senior", // senior | mid | new  → drives how much the assistant checks
    "typicalPaceMin": { "wheelset": 11, "coupler": 18 }, // worker: median minutes per task type
    "guidanceLevel": "light" // light | normal | high → how much narration/checking to show
  },

  // ---- B. Outcome stats: "what worked / what didn't" (rolled up, not raw) ----
  // Per suggestion kind, running accept/correct/ignore counts → confidence.
  "suggestions": {
    "codeMatch": {
      "accepted": 142,
      "corrected": 9,
      "ignored": 3,
      "confidence": 0.9
    },
    "anomalyFlag": {
      "accepted": 31,
      "corrected": 2,
      "ignored": 14,
      "confidence": 0.66
    },
    "nextStepNudge": {
      "accepted": 88,
      "corrected": 0,
      "ignored": 21,
      "confidence": 0.81
    },
    "missedItemCatch": {
      "accepted": 40,
      "corrected": 1,
      "ignored": 2,
      "confidence": 0.93
    }
  },

  // ---- C. Corrections: specific "stop suggesting X, it's really Y" overrides ----
  // These are authoritative and respected over model output (see §6 correctability).
  "corrections": [
    {
      "pattern": "flange wear",
      "suggested": "WHL-FLG-WEAR",
      "prefer": "WHL-FLG-THIN",
      "by": "0Hn...",
      "at": 1731700000000
    }
  ],

  // ---- D. Expectations: "what to expect" — the bands/norms briefs quote ----
  // Worker scope: this person's habits. Territory: this shop's norms. Fleet: fleet-wide.
  "expectations": {
    "measureBands": {
      // component → normal range + scrap limit
      "wheelset.flange": {
        "low": 24,
        "high": 29,
        "scrapLimit": 36,
        "unit": "mm",
        "n": 212
      }
    },
    "recurringDelays": [
      // territory: the brake-parts-in-Crew-B pattern
      {
        "code": "WAIT-PARTS",
        "context": "brake / Crew B bay",
        "freqPerShift": 1.4
      }
    ],
    "habits": {
      // worker: personalises the missed-item check
      "skipsBrakeMeasure": true,
      "notesRate": 0.38, // fraction of Attention measures that get a note
      "photoRate": 0.71
    }
  },

  // ---- E. Pointers: where heavy/learned things live (not the data itself) ----
  "models": {
    "wearModel": "einstein://model/wheelset-wear-v3", // Data Cloud / Einstein Studio model id
    "visionModel": "einstein://model/defect-vision-v1"
  },

  // ---- F. Existing UI prefs stay in Settings_JSON__c, NOT here ----
  // theme, pinned list, work-type chips, lastWorkOrder — unchanged.

  "_meta": { "writtenBy": "rollupBatch", "sampleWindowDays": 90 }
}
```

Key separation of concerns:

- **Section B (suggestions)** is _rolled-up_ accept/correct/ignore — small, fast to read, drives whether the assistant even _offers_ a suggestion (low confidence → it asks instead of asserting, or stays quiet).
- **Section C (corrections)** is _authoritative_ — explicit human overrides that beat the model. This is how "what didn't work" becomes a hard rule, not just a nudged weight.
- **Section D (expectations)** is _the content briefs quote_ — the bands, norms and habits. Worker-scope personalises; territory-scope localises; fleet-scope generalises.

---

## 5. Where the raw interaction log lives

Sections B/C/D above are **rolled-up summaries**. The raw stream of "assistant suggested X, worker did Y" is high-volume and shouldn't sit in a config blob. Two options, both avoiding a bespoke object if you want:

- **Preferred for auditability:** write each interaction as a `Task`/`Platform Event` or reuse an existing activity object, then a nightly Batchable rolls raw events up into the `suggestions` / `expectations` sections of the relevant `Worker:` / `Territory:` / `Fleet` records. Config holds the _summary_; the event stream holds the _evidence_.
- **Lightweight (no raw log):** update the rolled-up counters **incrementally in memory** at the moment of accept/correct/ignore (increment `accepted`/`corrected`/`ignored`, recompute `confidence`). Cheaper, but you lose the per-event audit trail and can't re-derive bands if the schema changes.

Recommendation: incremental counters now (fast to ship on the existing object), add the event log + batch rollup when you want the ML tier and audit trail. The schema in §4 supports both — counters are the same shape whether updated live or by batch.

---

## 6. Correctability (non-negotiable)

Bad memory compounds silently, which is worse than no memory. So:

- **Everything is a structured record, not an opaque embedding.** A supervisor can open a worker's or territory's memory and read it in plain terms ("assistant believes flange band is 24–29mm, from 212 samples").
- **Section C corrections beat the model.** When a human overrides a suggestion, that override is stored as an authoritative correction and respected until explicitly removed.
- **`Memory_Locked__c`** freezes a record so rollup jobs can't re-learn over a corrected fact.
- **Reset is scoped.** Clearing `Memory_JSON__c` never touches `Settings_JSON__c` — a worker's learned memory can be reset without losing their theme/pins.
- **"As of" transparency.** Briefs cite `Memory_Updated__c` and sample size (`n`) so guidance is never presented as more certain than the data behind it.

---

## 7. Apex surface (mirrors existing conventions)

New methods sit next to `getWorkerPrefs`/`saveWorkerPrefs`, same token-scoping, same upsert-by-`Name`.

```apex
// Read — assembles the layered view the assistant needs for a brief.
// Returns { worker:{...}, territory:{...}, fleet:{...} } merged payloads.
@AuraEnabled(cacheable=true)
public static String getMemoryContext(String token);        // worker from token; territory from the kiosk's ServiceTerritory

// Write — record one AI interaction outcome; updates rolled-up counters in the
// correct scope record(s). actionKind ∈ {codeMatch, anomalyFlag, nextStepNudge, ...}
// outcome ∈ {accept, correct, ignore}; correctedValue optional.
@AuraEnabled(cacheable=false)
public static void recordAiOutcome(String token, String actionKind,
                                   String outcome, String contextJson,
                                   String correctedValue);

// Supervisor-only: read/edit/lock a Worker: or Territory: memory record.
@AuraEnabled(cacheable=false)
public static String getScopeMemory(String token, String scopeType, String refId);
@AuraEnabled(cacheable=false)
public static void   saveScopeMemory(String token, String scopeType, String refId,
                                     String memoryJson, Boolean locked);
```

Guards reuse what's there: `validateToken`, worker self-scoping, Supervisor/Admin role check (`ServiceResource.Role__c`) for territory/fleet writes, `MAX_PREFS_LENGTH`-style length cap on `Memory_JSON__c`, JSON-shape validation before upsert.

### How the Agentforce agent uses it

The agent's actions (`KioskBlocks` / `AgentAction*` pattern) gain a thin pre-step: call `getMemoryContext`, then compose the answer with it. No change to the rich-blocks channel — memory just makes the _content_ personal:

- **Pre-work brief** = fleet expectations (component fails) ∩ territory expectations (local recurrences) ∩ worker habits (what they tend to skip) ∩ this wagon's history.
- **Anomaly flag** reads the `measureBands` expectation for the component (worker band if enough samples, else territory, else fleet) and the `anomalyFlag` confidence — low confidence shows as "worth a look", high as a firm flag.
- **Missed-item catch** is personalised by `habits` (e.g. `skipsBrakeMeasure`).
- **Code match** respects Section C `corrections` first, then the model.

---

## 8. Brief-assembly flow (the layered read)

```
Worker opens a work order
        │
        ▼
getMemoryContext(token)
        │   merges, most-specific-wins:
        │     Fleet  (baseline bands, wear model)
        │   → Territory:<STid>  (local recurrences, shop norms)   overrides fleet
        │   → Worker:<SRid>     (this person's habits, pace)      overrides territory
        ▼
Agentforce action composes brief/guidance using the merged view
        │
        ▼
Worker acts; each accept/correct/ignore →
recordAiOutcome(...)  →  updates counters in Worker: (and, batched, Territory:/Fleet:)
        │
        ▼
Next brief is a little sharper.  (the flywheel)
```

Merge order is the same "most-specific-wins over defaults" principle as `mergeConfig` today — just three layers instead of one.

---

## 9. What ships first vs later

| Stage     | What                                                                                                                                                                | Effort                                                                 |
| --------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------- |
| **Now**   | Add the 6 fields + `Territory:`/`Fleet:` record scopes. Incremental counters via `recordAiOutcome`. Section C corrections respected. Briefs read the layered merge. | Fits the existing object + Apex pattern; no new object, no Data Cloud. |
| **Next**  | Raw interaction event log + nightly Batchable rollup into `expectations` bands and `suggestions` confidence. Supervisor memory-review UI (read/edit/lock).          | Adds audit trail + richer bands.                                       |
| **Later** | `models` pointers go live — wear prediction + vision scoring hosted in Einstein/Data Cloud, read back through the same `getMemoryContext`.                          | The ML tier; needs model hosting + labelled data.                      |

The design degrades gracefully: with zero memory, every scope returns `{}` and the assistant falls back to today's behaviour — memory only ever _adds_ sharpness.
