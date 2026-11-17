import { LightningElement, api, track, wire } from "lwc";
import {
  publish,
  subscribe,
  unsubscribe,
  MessageContext
} from "lightning/messageService";
import FLOW_LAUNCHER from "@salesforce/messageChannel/FlowLauncher__c";
import getWorkOrderDetail from "@salesforce/apex/KioskController.getWorkOrderDetail";
import saveWorkOrderNotes from "@salesforce/apex/KioskController.saveWorkOrderNotes";
import updateWorkStepStatus from "@salesforce/apex/KioskController.updateWorkStepStatus";

// Give up on a flow the Aura host never answers (10 min).
const FLOW_TIMEOUT_MS = 10 * 60 * 1000;

const CAUSE_OPTIONS = [
  { value: "", label: "— Select —" },
  { value: "0001, Accidental Damage", label: "0001 – Accidental Damage" },
  { value: "0003, Inadequate design", label: "0003 – Inadequate Design" },
  { value: "0004, Fire Damage", label: "0004 – Fire Damage" },
  { value: "0007, lubrication", label: "0007 – Lubrication" },
  { value: "0008, maint inadequate", label: "0008 – Maint Inadequate" },
  { value: "0009, Improper Operation", label: "0009 – Improper Operation" },
  { value: "0010, Wear and Tear", label: "0010 – Wear and Tear" },
  { value: "1002, Incorrect Adjustment", label: "1002 – Incorrect Adjustment" },
  { value: "1015, Blocked", label: "1015 – Blocked" },
  {
    value: "1049, Charge, End Of Battery Life",
    label: "1049 – End Of Battery Life"
  },
  {
    value: "1148, Environment, Conditions",
    label: "1148 – Environment/Conditions"
  },
  { value: "1350, vibration", label: "1350 – Vibration" },
  { value: "9997, No fault found", label: "9997 – No Fault Found" },
  { value: "9998, not known", label: "9998 – Not Known" },
  { value: "9999, not suitable code", label: "9999 – Not Suitable Code" }
];
const DELAY_OPTIONS = [
  { value: "", label: "— Select —" },
  {
    value: "1, Plant not in agreed condition",
    label: "1 – Plant Not In Agreed Condition"
  },
  { value: "2, Permit Not Available", label: "2 – Permit Not Available" },
  {
    value: "3, Insufficient Capacity Available",
    label: "3 – Insufficient Capacity Available"
  },
  { value: "4, Materials Not Available", label: "4 – Materials Not Available" },
  {
    value: "5, Correct Tooling Unavailable",
    label: "5 – Correct Tooling Unavailable"
  },
  {
    value: "6, External Labour Not Available",
    label: "6 – External Labour Not Available"
  },
  { value: "7, Cranage Unavailable", label: "7 – Cranage Unavailable" },
  {
    value: "8, Access Staging / Equipment Unavailable",
    label: "8 – Access/Staging Unavailable"
  },
  { value: "9, Task Conflicts", label: "9 – Task Conflicts" },
  {
    value: "10, Work Took Longer than Planned",
    label: "10 – Work Took Longer Than Planned"
  },
  { value: "11, Unscheduled Work", label: "11 – Unscheduled Work" },
  { value: "12, Inclement Weather", label: "12 – Inclement Weather" },
  {
    value: "13, Higher priority work took Preference",
    label: "13 – Higher Priority Preference"
  },
  { value: "14, Services not Available", label: "14 – Services Not Available" },
  { value: "16, Work Cancelled", label: "16 – Work Cancelled" }
];
const DAMAGE_OPTIONS = [
  { value: "", label: "— Select —" },
  { value: "0001, Blocked", label: "0001 – Blocked" },
  { value: "0004, Cracked", label: "0004 – Cracked" },
  { value: "0010, leaking", label: "0010 – Leaking" },
  { value: "0012, Overheated", label: "0012 – Overheated" },
  { value: "0016, Short Circuit", label: "0016 – Short Circuit" },
  { value: "1025, Burnt", label: "1025 – Burnt" },
  { value: "1135, Noisy", label: "1135 – Noisy" },
  { value: "9997, No fault found", label: "9997 – No Fault Found" },
  { value: "9998, not known", label: "9998 – Not Known" },
  { value: "9999, not suitable code", label: "9999 – Not Suitable Code" }
];

export default class WorkOrderDetail extends LightningElement {
  @api sessionToken;
  // Merged Kiosk Config (kioskConfigDefaults.mergeConfig); consumed by the workpack page and Asset Review.
  @api config;
  @api workerName;
  // Worker memory (workshopPortal.workerPrefs): { pinList, wtFilter:{[workpackId]:{wp,ar}}, last:{workOrderId,woNumber,tab} }
  @api prefs;
  @api
  get workOrderId() {
    return this._workOrderId;
  }
  set workOrderId(val) {
    if (val && val !== this._workOrderId) {
      this._workOrderId = val;
      this.loadDetail();
    }
  }
  _workOrderId;
  @api siteBaseUrl = "";

  // Called by the parent (workshopPortal) after an auto clock-in so the clock
  // panel / time history reflect the new Time_Report without a full page refresh.
  // Silent: keeps the current screen (e.g. Asset Review) in place instead of
  // flashing the loading spinner above it, which shifted the layout.
  @api reload() {
    if (this._workOrderId) this.loadDetail(true);
  }

  @wire(MessageContext) messageContext;
  _flowSubscription;
  _flowResolver = null; // resolve() of the in-flight flow promise
  _flowRequestId = null; // correlation id for the in-flight flow
  _flowSeq = 0; // monotonic counter for unique request ids

  @track detail = null;
  @track isLoading = true;
  @track hasError = false;
  @track errorMessage = "";
  @track isClockingIn = false;
  @track isClockingOut = false;
  @track isSaving = false;
  @track saveFeedback = "";
  @track expandedPlanIds = {};

  // editable notes/codes
  @track existingNotes = "";
  @track newNoteText = "";
  @track causeCodes = "";
  @track workDelayCodes = "";
  @track damageCodes = "";
  @track saveFeedbackIsError = false;
  @track showExecution = false;
  @track showAssetReview = false;
  @track wpTab = "notes"; // workpack page tab, kept across Asset Review round-trips
  assetReviewWoId = null; // WO to preselect in Asset Review (deep link)

  connectedCallback() {
    if (!this._flowSubscription) {
      this._flowSubscription = subscribe(
        this.messageContext,
        FLOW_LAUNCHER,
        (msg) => this._handleFlowMessage(msg)
      );
    }
  }

  disconnectedCallback() {
    if (this._flowSubscription) {
      unsubscribe(this._flowSubscription);
      this._flowSubscription = null;
    }
    this._settleFlow("cancel");
  }

  // Resolves the pending flow promise (if any) exactly once and clears its timer.
  _settleFlow(result) {
    clearTimeout(this._flowTimer);
    this._flowTimer = null;
    const resolve = this._flowResolver;
    this._flowResolver = null;
    this._flowRequestId = null;
    if (resolve) resolve(result);
  }

  // Result coming back from the Aura flow host.
  _handleFlowMessage(msg) {
    if (!msg || msg.messageType !== "result") return;
    if (!this._flowResolver || msg.requestId !== this._flowRequestId) return;
    this._settleFlow(msg.status === "success" ? "success" : "cancel");
  }

  // Publishes a launch request and resolves when the host reports a result.
  _launchFlow(flowApiName, recordId) {
    if (this._flowResolver) return Promise.resolve("cancel"); // one at a time
    const requestId = `${this._workOrderId || "wo"}-${this._flowSeq++}`;
    this._flowRequestId = requestId;
    return new Promise((resolve) => {
      this._flowResolver = resolve;
      // If the Aura host never answers, give up so the UI is not stuck.
      // eslint-disable-next-line @lwc/lwc/no-async-operation
      this._flowTimer = setTimeout(
        () => this._settleFlow("cancel"),
        FLOW_TIMEOUT_MS
      );
      publish(this.messageContext, FLOW_LAUNCHER, {
        messageType: "open",
        flowApiName,
        recordId,
        requestId
      });
    });
  }

  async loadDetail(silent) {
    // silent === true only from reload(); the Retry button passes an event.
    const quiet = silent === true && !!this.detail;
    const seq = (this._loadSeq = (this._loadSeq || 0) + 1);
    if (!quiet) this.isLoading = true;
    this.hasError = false;
    try {
      const d = await getWorkOrderDetail({
        token: this.sessionToken,
        workOrderId: this.workOrderId
      });
      if (seq !== this._loadSeq) return; // a newer load (other work order) won
      // Resume the workpack tab the worker left on (only for the same work order).
      const last = this.prefs && this.prefs.last;
      if (last && last.workOrderId === this.workOrderId && last.tab) {
        this.wpTab = last.tab;
      }
      this.detail = d;
      this._firePrefs({
        last: {
          workOrderId: this.workOrderId,
          woNumber: d.woNumber,
          tab: this.wpTab
        }
      });
      this.existingNotes = d.supervisorNotes || "";
      this.newNoteText = "";
      this.causeCodes = d.causeCodes || "";
      this.workDelayCodes = d.workDelayCodes || "";
      this.damageCodes = d.damageCodes || "";
      this._codesSnap = this._codes();
      // Expand all plans by default
      const expanded = {};
      (d.workPlans || []).forEach((p) => {
        expanded[p.id] = true;
      });
      this.expandedPlanIds = expanded;
      const wpc = this.template.querySelector("c-kiosk-workpack");
      if (wpc) wpc.refresh();
    } catch {
      if (seq !== this._loadSeq) return;
      // A failed background refresh keeps the screen the worker is on.
      if (!quiet) {
        this.hasError = true;
        this.errorMessage = "Failed to load work order details.";
      }
    } finally {
      if (seq === this._loadSeq) this.isLoading = false;
    }
  }

  handleBack() {
    if (this.detail?.parentWorkOrderId) {
      this.dispatchEvent(
        new CustomEvent("opendetail", {
          detail: { workOrderId: this.detail.parentWorkOrderId }
        })
      );
    } else {
      this.dispatchEvent(new CustomEvent("back"));
    }
  }

  handleOpenExecution() {
    this.showExecution = true;
  }
  handleExecutionBack() {
    this.showExecution = false;
  }

  handleOpenAssetReviewFromWorkpack(evt) {
    this.assetReviewWoId = (evt.detail && evt.detail.workOrderId) || null;
    this.showAssetReview = true;
  }
  handleWpTabChange(evt) {
    this.wpTab = evt.detail.tab;
    this._firePrefs({
      last: {
        workOrderId: this.workOrderId,
        woNumber: this.detail ? this.detail.woNumber : undefined,
        tab: this.wpTab
      }
    });
  }
  // ---- worker memory ----
  _firePrefs(patch) {
    this.dispatchEvent(new CustomEvent("prefschange", { detail: patch }));
  }
  _savedWt(kind) {
    const m = this.prefs && this.prefs.wtFilter;
    const e = m && m[this.workOrderId];
    return (e && Array.isArray(e[kind]) && e[kind]) || [];
  }
  get savedWpWt() {
    return this._savedWt("wp");
  }
  get savedArWt() {
    return this._savedWt("ar");
  }
  get savedPinList() {
    return !!(this.prefs && this.prefs.pinList);
  }
  handleWpWtChange(evt) {
    this._firePrefs({
      wtFilter: { [this.workOrderId]: { wp: evt.detail.wtSel } }
    });
  }
  handleArWtChange(evt) {
    this._firePrefs({
      wtFilter: { [this.workOrderId]: { ar: evt.detail.wtSel } }
    });
  }
  handleListPinChange(evt) {
    this._firePrefs({ pinList: !!evt.detail.pinned });
  }
  get notesCount() {
    return (this.existingNotes || "").split("\n").filter((l) => l.trim())
      .length;
  }
  handleAssetReviewBack() {
    this.showAssetReview = false;
    this.assetReviewWoId = null;
  }

  handleNewNoteChange(evt) {
    this.newNoteText = evt.target.value;
  }
  handleNewNoteKeydown(evt) {
    evt.stopPropagation();
  }
  handleCauseChange(evt) {
    this.causeCodes = evt.target.value;
  }
  handleDelayChange(evt) {
    this.workDelayCodes = evt.target.value;
  }
  handleDamageChange(evt) {
    this.damageCodes = evt.target.value;
  }

  _codes() {
    return {
      causeCodes: this.causeCodes || "",
      workDelayCodes: this.workDelayCodes || "",
      damageCodes: this.damageCodes || ""
    };
  }

  /**
   * Sends only the new note line + codes that changed. The server prepends the
   * note to the notes as they are in the DB now, so notes added on another kiosk
   * since this page loaded are kept (and shown after save).
   */
  async handleSaveNotes() {
    const req = { workOrderId: this.workOrderId };
    const text = (this.newNoteText || "").trim();
    if (text) {
      const today = new Date();
      const dd = String(today.getDate()).padStart(2, "0");
      const mm = String(today.getMonth() + 1).padStart(2, "0");
      const yy = String(today.getFullYear()).slice(-2);
      req.newNoteEntry = `[${this.workerInitials} ${dd}/${mm}/${yy}]: ${text}`;
    }
    const cur = this._codes();
    const snap = this._codesSnap || {};
    Object.keys(cur).forEach((k) => {
      if (cur[k] !== (snap[k] || "")) req[k] = cur[k];
    });
    if (Object.keys(req).length === 1) {
      this._showFeedback("Nothing to save.", false);
      return;
    }
    this.isSaving = true;
    try {
      const saved = JSON.parse(
        await saveWorkOrderNotes({
          token: this.sessionToken,
          reqJson: JSON.stringify(req)
        })
      );
      this.existingNotes = saved.supervisorNotes || "";
      this.causeCodes = saved.causeCodes || "";
      this.workDelayCodes = saved.workDelayCodes || "";
      this.damageCodes = saved.damageCodes || "";
      this._codesSnap = this._codes();
      this.newNoteText = "";
      this._showFeedback("Saved successfully.", false);
    } catch (e) {
      const msg = e.body?.message || "";
      if (msg.includes("SESSION_EXPIRED")) {
        this.dispatchEvent(
          new CustomEvent("sessionexpired", { bubbles: true, composed: true })
        );
        this._showFeedback("Session expired. Please sign in again.", true);
      } else if (msg.includes("NOT_ALLOWED")) {
        this._showFeedback(
          "This work order belongs to another territory.",
          true
        );
      } else {
        this._showFeedback("Save failed. Try again.", true);
      }
    } finally {
      this.isSaving = false;
    }
  }

  handleTogglePlan(evt) {
    const planId = evt.currentTarget.dataset.planId;
    this.expandedPlanIds = {
      ...this.expandedPlanIds,
      [planId]: !this.expandedPlanIds[planId]
    };
  }

  async handleStepClick(evt) {
    const stepId = evt.currentTarget.dataset.stepId;
    const actionDef = evt.currentTarget.dataset.actionDef;
    // Drop focus from the triggering button before the modal overlay applies
    // aria-hidden to the background. A focused element inside an aria-hidden
    // ancestor is blocked by the browser (WAI-ARIA aria-hidden rule) and logs
    // a console warning. Blurring first keeps focus out of the hidden subtree.
    if (evt.currentTarget && typeof evt.currentTarget.blur === "function") {
      evt.currentTarget.blur();
    }
    if (actionDef) {
      try {
        await updateWorkStepStatus({
          token: this.sessionToken,
          workStepId: stepId,
          status: "In Progress"
        });
        this._updateStepStatusLocally(stepId, "In Progress");
      } catch {
        /* continue regardless */
      }

      const result = await this._launchFlow(actionDef, stepId);

      if (result === "success") {
        try {
          await updateWorkStepStatus({
            token: this.sessionToken,
            workStepId: stepId,
            status: "Completed"
          });
          this._updateStepStatusLocally(stepId, "Completed");
        } catch {
          this._showFeedback("Step finished but status update failed.", true);
        }
      } else {
        // User cancelled — revert to New
        try {
          await updateWorkStepStatus({
            token: this.sessionToken,
            workStepId: stepId,
            status: "New"
          });
          this._updateStepStatusLocally(stepId, "New");
        } catch {
          /* ignore */
        }
      }
    } else {
      // No action — mark Completed immediately
      try {
        await updateWorkStepStatus({
          token: this.sessionToken,
          workStepId: stepId,
          status: "Completed"
        });
        this._updateStepStatusLocally(stepId, "Completed");
      } catch {
        this._showFeedback("Could not update step. Try again.", true);
      }
    }
  }

  _updateStepStatusLocally(stepId, status) {
    this.detail = {
      ...this.detail,
      workPlans: this.detail.workPlans.map((p) => ({
        ...p,
        steps: p.steps.map((s) => {
          if (s.id !== stepId) return s;
          // mirror the server: Recorded_By__c set on completion, cleared otherwise
          let recordedByName = null;
          if (status === "Completed")
            recordedByName =
              s.status === "Completed" ? s.recordedByName : this.workerName;
          return { ...s, status, recordedByName };
        })
      }))
    };
  }

  _showFeedback(msg, isError) {
    this.saveFeedback = msg;
    this.saveFeedbackIsError = !!isError;
    // eslint-disable-next-line @lwc/lwc/no-async-operation
    setTimeout(() => {
      this.saveFeedback = "";
      this.saveFeedbackIsError = false;
    }, 3000);
  }

  get workerInitials() {
    if (!this.workerName) return "XX";
    const parts = this.workerName.trim().split(" ");
    return parts.length >= 2
      ? (parts[0][0] + parts[parts.length - 1][0]).toUpperCase()
      : this.workerName.substring(0, 2).toUpperCase();
  }

  get hasExistingNotes() {
    return !!this.existingNotes;
  }

  get causeOptions() {
    return CAUSE_OPTIONS.map((o) => ({
      ...o,
      selected: o.value === this.causeCodes
    }));
  }
  get delayOptions() {
    return DELAY_OPTIONS.map((o) => ({
      ...o,
      selected: o.value === this.workDelayCodes
    }));
  }
  get damageOptions() {
    return DAMAGE_OPTIONS.map((o) => ({
      ...o,
      selected: o.value === this.damageCodes
    }));
  }

  get workPlansEnriched() {
    if (!this.detail?.workPlans) return [];
    return this.detail.workPlans.map((p) => {
      const steps = (p.steps || []).map((s) => ({
        ...s,
        stepClass:
          "step-row status-" +
          (s.status || "not-started").toLowerCase().replace(/ /g, "-") +
          (s.actionDefinition ? " has-action" : ""),
        hasAction: !!s.actionDefinition
      }));
      const isExpanded = !!this.expandedPlanIds[p.id];
      return {
        ...p,
        isExpanded,
        toggleClass: "plan-toggle" + (isExpanded ? " expanded" : ""),
        chevron: isExpanded ? "▾" : "›",
        steps,
        hasNoSteps: steps.length === 0
      };
    });
  }

  // True when there is more than one report (a toggle is only useful then).
  get saveBtnLabel() {
    return this.isSaving ? "Saving…" : "Save Notes & Codes";
  }
  get saveFeedbackClass() {
    return this.saveFeedbackIsError ? "save-feedback error" : "save-feedback";
  }

  get hasPlans() {
    return this.detail?.workPlans?.length > 0;
  }
  get hasFeedback() {
    return !!this.saveFeedback;
  }

  get backLabel() {
    return this.detail?.parentWorkOrderId
      ? this.detail.parentWoNumber || "Work Pack"
      : "Work Orders";
  }
  get isRailWorkpack() {
    return (this.detail?.workTypeName || "").includes("Workpack");
  }
  // Non-workpack WOs get a direct Work Execution button on the Execute tab.
  get showDirectExecute() {
    return !this.isRailWorkpack;
  }

  get hasLineItems() {
    return (this.detail?.lineItems?.length || 0) > 0;
  }
}
