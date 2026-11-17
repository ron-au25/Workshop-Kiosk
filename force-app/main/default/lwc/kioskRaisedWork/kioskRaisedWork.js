import { LightningElement, api } from "lwc";
import getRaisedDashboard from "@salesforce/apex/KioskDashboardController.getRaisedDashboard";
import { PRIORITY_OPTIONS } from "c/kioskTaskOptions";

const DAY = 86400000;
const PRIORITY_RANK = { Critical: 0, High: 1, Medium: 2, Low: 3 };
const AGE_BUCKETS = [
  { label: "0–2 days", min: 0, max: 2 },
  { label: "3–7 days", min: 3, max: 7 },
  { label: "8–14 days", min: 8, max: 14 },
  { label: "15+ days", min: 15, max: Infinity }
];
const STATE_FILTERS = [
  { value: "open", label: "Open" },
  { value: "closed", label: "Closed" },
  { value: "all", label: "All" }
];
const SORTS = [
  { value: "age", label: "Oldest first" },
  { value: "priority", label: "Priority" },
  { value: "newest", label: "Newest first" }
];

function ageDays(row, now) {
  return Math.max(0, Math.floor((now - Number(row.createdMs || now)) / DAY));
}
function localDayStart(iso) {
  // "yyyy-MM-dd" -> local midnight ms
  const [y, m, d] = String(iso || "")
    .split("-")
    .map(Number);
  return y ? new Date(y, m - 1, d).getTime() : null;
}
function priorityCls(p) {
  if (p === "Critical") return "chip bad";
  if (p === "High") return "chip warn";
  return "chip";
}
function statusCls(row) {
  if (row.isDone) return "chip ok";
  if (row.status === "In Progress" || row.status === "Partially Completed")
    return "chip info";
  return "chip";
}
function bars(entries, colorVar) {
  const max = Math.max(1, ...entries.map((e) => e.value));
  return entries.map((e, i) => ({
    key: `${e.label}-${i}`,
    label: e.label,
    value: e.value,
    style: `width:${Math.round((e.value / max) * 100)}%;background:var(${e.color || colorVar})`
  }));
}
export default class KioskRaisedWork extends LightningElement {
  @api sessionToken;
  /** {from, to} local "yyyy-MM-dd" from the dashboard period picker */
  @api range;

  rows = [];
  me;
  truncated = false;
  isLoading = true;
  hasError = false;
  errorMessage = "";

  stateFilter = "open";
  priorityFilter = "";
  mineOnly = false;
  search = "";
  sortBy = "age";

  /** row open in c-kiosk-task-editor, or null */
  editTask = null;
  _seq = 0;

  connectedCallback() {
    this.load();
  }

  /** Called by the dashboard (Refresh button + 60s timer). Skipped while editing. */
  @api
  refresh() {
    if (this.editTask) return;
    this.load(true);
  }

  async load(silent = false) {
    if (!this.sessionToken) return;
    const seq = ++this._seq;
    if (!silent) this.isLoading = !this.rows.length;
    this.hasError = false;
    try {
      const parsed = JSON.parse(
        await getRaisedDashboard({ token: this.sessionToken })
      );
      if (seq !== this._seq) return;
      this.rows = parsed.rows || [];
      this.me = parsed.me;
      this.truncated = !!parsed.truncated;
    } catch (e) {
      if (seq !== this._seq) return;
      if ((e.body?.message || "").includes("SESSION_EXPIRED")) {
        this.dispatchEvent(
          new CustomEvent("sessionexpired", { bubbles: true, composed: true })
        );
        return;
      }
      this.hasError = true;
      this.errorMessage = (e.body?.message || "").includes("SESSION_EXPIRED")
        ? "Your session has expired. Please sign in again."
        : "Failed to load raised work. Check your connection.";
    } finally {
      if (seq === this._seq) this.isLoading = false;
    }
  }

  // ── derived ────────────────────────────────────────────────────────────

  get openRows() {
    return this.rows.filter((r) => !r.isDone);
  }

  get kpis() {
    const now = Date.now();
    const from = localDayStart(this.range?.from);
    const to = localDayStart(this.range?.to);
    const inRange = (ms) =>
      from !== null &&
      to !== null &&
      Number(ms) >= from &&
      Number(ms) < to + DAY;
    const open = this.openRows;
    const urgent = open.filter(
      (r) => r.priority === "Critical" || r.priority === "High"
    ).length;
    const oldest = open.length
      ? Math.max(...open.map((r) => ageDays(r, now)))
      : 0;
    return [
      { key: "open", label: "Open", value: open.length, cls: "cnt-num c1" },
      {
        key: "new",
        label: "Raised this period",
        value: this.rows.filter((r) => inRange(r.createdMs)).length,
        cls: "cnt-num"
      },
      {
        key: "closed",
        label: "Closed this period",
        value: this.rows.filter((r) => r.isDone && inRange(r.lastModifiedMs))
          .length,
        cls: "cnt-num ok"
      },
      {
        key: "urgent",
        label: "Critical / High open",
        value: urgent,
        cls: urgent ? "cnt-num bad" : "cnt-num"
      },
      {
        key: "oldest",
        label: "Oldest open (days)",
        value: oldest,
        cls: oldest > 14 ? "cnt-num warn" : "cnt-num"
      }
    ];
  }

  get byPriority() {
    const open = this.openRows;
    const colors = {
      Critical: "--bad",
      High: "--warn",
      Medium: "--c1",
      Low: "--dim"
    };
    return bars(
      PRIORITY_OPTIONS.slice()
        .reverse()
        .map((p) => ({
          label: p,
          value: open.filter((r) => r.priority === p).length,
          color: colors[p]
        })),
      "--c1"
    );
  }

  get byAge() {
    const now = Date.now();
    const open = this.openRows;
    return bars(
      AGE_BUCKETS.map((b) => ({
        label: b.label,
        value: open.filter((r) => {
          const a = ageDays(r, now);
          return a >= b.min && a <= b.max;
        }).length
      })),
      "--c3"
    );
  }

  _top(keyFn, n) {
    const counts = new Map();
    this.openRows.forEach((r) => {
      const k = keyFn(r) || "—";
      counts.set(k, (counts.get(k) || 0) + 1);
    });
    return [...counts.entries()]
      .sort((a, b) => b[1] - a[1] || String(a[0]).localeCompare(b[0]))
      .slice(0, n)
      .map(([label, value]) => ({ label, value }));
  }

  get byAsset() {
    return bars(
      this._top((r) => r.assetName, 5),
      "--c4"
    );
  }

  get byWorkType() {
    return bars(
      this._top((r) => r.workTypeName, 5),
      "--c2"
    );
  }

  get hasOpen() {
    return this.openRows.length > 0;
  }

  get filtered() {
    const now = Date.now();
    const q = this.search.trim().toLowerCase();
    let list = this.rows.filter((r) => {
      if (this.stateFilter === "open" && r.isDone) return false;
      if (this.stateFilter === "closed" && !r.isDone) return false;
      if (this.priorityFilter && r.priority !== this.priorityFilter)
        return false;
      if (this.mineOnly && (!this.me || r.recordedById !== this.me))
        return false;
      if (q) {
        const hay = [
          r.woNumber,
          r.subject,
          r.assetName,
          r.workTypeName,
          r.workpackNumber,
          r.recordedByName,
          r.component
        ]
          .join(" ")
          .toLowerCase();
        if (!hay.includes(q)) return false;
      }
      return true;
    });
    const byAge = (a, b) => Number(a.createdMs) - Number(b.createdMs);
    if (this.sortBy === "priority") {
      list.sort(
        (a, b) =>
          (PRIORITY_RANK[a.priority] ?? 9) - (PRIORITY_RANK[b.priority] ?? 9) ||
          byAge(a, b)
      );
    } else if (this.sortBy === "newest") {
      list.sort((a, b) => byAge(b, a));
    } else {
      list.sort(byAge);
    }
    return list.map((r) => {
      const age = ageDays(r, now);
      return {
        ...r,
        ageLabel: age === 0 ? "today" : `${age}d`,
        ageCls: !r.isDone && age > 14 ? "age warn" : "age",
        prioCls: priorityCls(r.priority),
        statusCls: statusCls(r),
        assetLabel: r.assetName || "No asset",
        recordedLabel: r.recordedByName || "—",
        wtLabel: r.workTypeName || ""
      };
    });
  }

  get hasRows() {
    return this.filtered.length > 0;
  }
  get countLabel() {
    const n = this.filtered.length;
    return `${n} ${n === 1 ? "task" : "tasks"}`;
  }
  get showBody() {
    return !this.isLoading && !this.hasError;
  }

  get stateFilters() {
    return STATE_FILTERS.map((f) => ({
      ...f,
      cls: "seg-btn" + (this.stateFilter === f.value ? " on" : "")
    }));
  }
  get priorityChips() {
    return ["", ...PRIORITY_OPTIONS].map((p) => ({
      value: p,
      label: p || "Any priority",
      cls: "fchip" + (this.priorityFilter === p ? " on" : "")
    }));
  }
  get mineCls() {
    return "fchip" + (this.mineOnly ? " on" : "");
  }
  get sortOptions() {
    return SORTS.map((s) => ({ ...s, selected: s.value === this.sortBy }));
  }

  // ── list handlers ──────────────────────────────────────────────────────

  handleInputKeydown(evt) {
    evt.stopPropagation();
  }
  handleState(evt) {
    this.stateFilter = evt.currentTarget.dataset.value;
  }
  handlePriorityFilter(evt) {
    this.priorityFilter = evt.currentTarget.dataset.value;
  }
  handleMine() {
    this.mineOnly = !this.mineOnly;
  }
  handleSearch(evt) {
    this.search = evt.target.value || "";
  }
  handleSort(evt) {
    this.sortBy = evt.target.value;
  }

  handleRowOpen(evt) {
    this.editTask =
      this.rows.find((r) => r.id === evt.currentTarget.dataset.id) || null;
  }
  handleTaskSaved(evt) {
    const fresh = evt.detail?.row;
    if (fresh)
      this.rows = this.rows.map((r) => (r.id === fresh.id ? fresh : r));
  }
  handleEditorClose() {
    this.editTask = null;
  }
}
