import { LightningElement, api } from "lwc";
import saveTaskChanges from "@salesforce/apex/KioskController.saveTaskChanges";
import getTaskRow from "@salesforce/apex/KioskController.getTaskRow";
import {
  CAUSE_OPTIONS,
  DELAY_OPTIONS,
  PRIORITY_OPTIONS,
  TASK_STATUS_OPTIONS
} from "c/kioskTaskOptions";
import { rowToDraft, buildChanges, validateDraft } from "./taskDiff";

function withCurrent(options, current) {
  // keep an org value that isn't in the kiosk list visible (and unchanged on save)
  if (current && !options.some((o) => o.value === current))
    return [...options, { value: current, label: current }];
  return options;
}

/**
 * Edit drawer for one task work order (raised task / PM02 task).
 *
 *   <template lwc:if={editTask}>
 *     <c-kiosk-task-editor session-token={sessionToken} task={editTask}
 *       onsaved={handleTaskSaved} onclose={handleTaskEditorClose}></c-kiosk-task-editor>
 *   </template>
 *
 * `task` = a TaskWoDTO / taskRow object (needs id, woNumber, lastModifiedMs, startMs + edit fields).
 * Save sends ONLY the changed fields in one saveTaskChanges call (≤1 DML server-side).
 * Events: `saved` {detail: {row}} (fresh taskRow), `close`, and `opendetail`
 * {detail: {workOrderId}} (bubbles, composed) from the "Open …" links.
 * The parent renders it only while open and owns the open flag.
 */
export default class KioskTaskEditor extends LightningElement {
  @api sessionToken;
  @api task;
  /** optional override; default = asset · work type · workpack · recorded by */
  @api subheading;
  /** show "Open workpack" / "Open this work order" links */
  @api showLinks = false;

  row;
  original;
  draft;
  saving = false;
  formError = "";
  confirmDiscard = false;
  _syncText = true;

  connectedCallback() {
    this._reset(this.task);
  }

  renderedCallback() {
    if (this._syncText && this.draft) {
      this._syncText = false;
      ["description", "comments"].forEach((k) => {
        const ta = this.template.querySelector(`textarea[data-field="${k}"]`);
        if (ta) ta.value = this.draft[k];
      });
    }
  }

  _reset(row) {
    this.row = row || {};
    this.original = rowToDraft(this.row);
    this.draft = { ...this.original };
    this._syncText = true;
  }

  // ── view ───────────────────────────────────────────────────────────────

  get heading() {
    return this.row?.woNumber ? `Edit task ${this.row.woNumber}` : "Edit task";
  }
  get sub() {
    if (this.subheading) return this.subheading;
    const r = this.row || {};
    return [
      r.assetName,
      r.workTypeName,
      r.workpackNumber ? `Workpack ${r.workpackNumber}` : "",
      r.recordedByName ? `Recorded by ${r.recordedByName}` : ""
    ]
      .filter(Boolean)
      .join(" · ");
  }
  get hasWorkpackLink() {
    return this.showLinks && !!this.row?.workpackId;
  }
  get changes() {
    return this.draft && this.original
      ? buildChanges(this.original, this.draft)
      : {};
  }
  get changeCount() {
    return Object.keys(this.changes).length;
  }
  get isDirty() {
    return this.changeCount > 0;
  }
  get saveDisabled() {
    return this.saving || !this.isDirty;
  }
  get saveLabel() {
    if (this.saving) return "Saving…";
    const n = this.changeCount;
    return n ? `Save ${n} ${n === 1 ? "change" : "changes"}` : "No changes";
  }

  _opts(list, current) {
    return withCurrent(list, current).map((o) => ({
      ...o,
      selected: o.value === current
    }));
  }
  get statusOptions() {
    return this._opts(
      TASK_STATUS_OPTIONS.map((v) => ({ value: v, label: v })),
      this.draft?.status
    );
  }
  get priorityOptions() {
    return this._opts(
      PRIORITY_OPTIONS.map((v) => ({ value: v, label: v })),
      this.draft?.priority
    );
  }
  get causeOptions() {
    return this._opts(CAUSE_OPTIONS, this.draft?.causeCodes);
  }
  get delayOptions() {
    return this._opts(DELAY_OPTIONS, this.draft?.workDelayCodes);
  }

  // ── handlers ───────────────────────────────────────────────────────────

  handleInputKeydown(evt) {
    evt.stopPropagation();
  }

  handleField(evt) {
    const k = evt.target.dataset.field;
    if (!k || !this.draft) return;
    this.draft = { ...this.draft, [k]: evt.target.value };
    this.formError = "";
    this.confirmDiscard = false;
  }

  handleClose() {
    if (this.saving) return;
    if (this.isDirty && !this.confirmDiscard) {
      this.confirmDiscard = true;
      return;
    }
    this.dispatchEvent(new CustomEvent("close"));
  }
  handleKeepEditing() {
    this.confirmDiscard = false;
  }
  handleDiscard() {
    this.dispatchEvent(new CustomEvent("close"));
  }

  async handleSave() {
    if (this.saveDisabled) return;
    const err = validateDraft(this.draft);
    if (err) {
      this.formError = err;
      return;
    }
    this.saving = true;
    this.formError = "";
    try {
      const fresh = JSON.parse(
        await saveTaskChanges({
          token: this.sessionToken,
          workOrderId: this.row.id,
          changesJson: JSON.stringify(this.changes),
          lastModifiedMs: this.row.lastModifiedMs ?? null
        })
      );
      this.dispatchEvent(new CustomEvent("saved", { detail: { row: fresh } }));
      this.dispatchEvent(new CustomEvent("close"));
    } catch (e) {
      const msg = e.body?.message || "";
      if (msg.includes("CONFLICT")) {
        await this._rebaseAfterConflict();
      } else if (msg.includes("SESSION_EXPIRED")) {
        this.formError = "Your session has expired. Please sign in again.";
      } else if (msg.includes("SUBJECT_REQUIRED")) {
        this.formError = "Subject is required.";
      } else if (msg.includes("BAD_VALUE")) {
        this.formError = `Invalid value for ${msg.split("BAD_VALUE:")[1] || "a field"}.`;
      } else if (msg.includes("NOT_ALLOWED")) {
        this.formError = "This task belongs to another territory.";
      } else {
        this.formError = "Save failed. Check your connection and try again.";
      }
    } finally {
      this.saving = false;
    }
  }

  /** Someone else saved first: load their version, keep my edited fields on top. */
  async _rebaseAfterConflict() {
    try {
      const latest = JSON.parse(
        await getTaskRow({
          token: this.sessionToken,
          workOrderId: this.row.id
        })
      );
      const mine = {};
      Object.keys(this.original).forEach((k) => {
        if (this.draft[k] !== this.original[k]) mine[k] = this.draft[k];
      });
      this._reset(latest);
      this.draft = { ...this.draft, ...mine };
      // let the parent list show the other kiosk's values even if I cancel
      this.dispatchEvent(new CustomEvent("saved", { detail: { row: latest } }));
      this.formError =
        "Someone else updated this task. Their changes are loaded and your edits kept — review and Save again.";
    } catch {
      this.formError =
        "This task changed on another kiosk. Close and reopen it.";
    }
  }

  _open(id) {
    if (!id) return;
    this.dispatchEvent(new CustomEvent("close"));
    this.dispatchEvent(
      new CustomEvent("opendetail", {
        detail: { workOrderId: id },
        bubbles: true,
        composed: true
      })
    );
  }
  handleOpenWorkpack() {
    this._open(this.row?.workpackId);
  }
  handleOpenTask() {
    this._open(this.row?.id);
  }
}
