// Pure helpers for the task edit drawer (c-kiosk-task-editor): row -> form draft, and the
// changed-fields diff that saveTaskChanges receives (only changed keys are sent).

export const FORM_KEYS = [
  "subject",
  "description",
  "status",
  "priority",
  "causeCodes",
  "workDelayCodes",
  "startLocal",
  "component",
  "durationHours",
  "comments"
];

const pad = (n) => String(n).padStart(2, "0");

/** epoch ms -> "yyyy-MM-ddThh:mm" in local time (datetime-local input value). */
export function msToLocalInput(ms) {
  if (ms === null || ms === undefined || ms === "") return "";
  const d = new Date(Number(ms));
  if (Number.isNaN(d.getTime())) return "";
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}T${pad(d.getHours())}:${pad(d.getMinutes())}`;
}

/** Form draft (all strings) from a task row. */
export function rowToDraft(row) {
  const r = row || {};
  return {
    subject: r.subject || "",
    description: r.description || "",
    status: r.status || "New",
    priority: r.priority || "Medium",
    causeCodes: r.causeCodes || "",
    workDelayCodes: r.workDelayCodes || "",
    startLocal: msToLocalInput(r.startMs),
    component: r.component || "",
    durationHours:
      r.durationHours === null || r.durationHours === undefined
        ? ""
        : String(r.durationHours),
    comments: r.comments || ""
  };
}

function normText(v) {
  return String(v === null || v === undefined ? "" : v).trim();
}

function normNum(v) {
  const s = normText(v);
  if (s === "") return "";
  const n = Number(s);
  return Number.isFinite(n) ? String(n) : s;
}

/**
 * Changed fields only, keyed by the server names. Cleared values are sent as null.
 * Returns {} when nothing changed.
 */
export function buildChanges(original, draft) {
  const out = {};
  FORM_KEYS.forEach((k) => {
    const isNum = k === "durationHours";
    const a = isNum ? normNum(original[k]) : normText(original[k]);
    const b = isNum ? normNum(draft[k]) : normText(draft[k]);
    if (a === b) return;
    if (k === "startLocal") {
      const d = b ? new Date(b) : null;
      out.startDate = d && !Number.isNaN(d.getTime()) ? d.toISOString() : null;
    } else if (isNum) {
      out.durationHours = b === "" ? null : Number(b);
    } else {
      out[k] = b === "" ? null : b;
    }
  });
  return out;
}

/** Client-side validation; returns an error message or "". */
export function validateDraft(draft) {
  if (!normText(draft.subject)) return "Subject is required.";
  const h = normText(draft.durationHours);
  if (h !== "" && (!Number.isFinite(Number(h)) || Number(h) < 0))
    return "Duration must be a number of hours (0 or more).";
  return "";
}
