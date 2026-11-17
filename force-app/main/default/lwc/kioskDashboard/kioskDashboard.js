import { LightningElement, api } from "lwc";
import getTerritoryDashboard from "@salesforce/apex/KioskDashboardController.getTerritoryDashboard";
import getMyDashboard from "@salesforce/apex/KioskDashboardController.getMyDashboard";

const AUTO_REFRESH_MS = 60000;

// Categorical (validated dark + light), status colours are reserved.
const C1 = "#3987e5";
const C2 = "#d55181";
const C3 = "#9085e9";
const C4 = "#199e70";
const OK = "#21c07a";
const WARN = "#f2b441";
const BAD = "#e84b4b";
const CATS = [C1, C2, C3, C4];
const OTHER = "#8a94a6";
const MAX_TYPES = 4; // largest work types get a colour; the rest fold into Other

const PERIODS = [
  { value: "today", label: "Today" },
  { value: "week", label: "This week" },
  { value: "month", label: "Month" }
];

const DOW = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];

function toIso(d) {
  // LOCAL date parts: toISOString() is UTC and rolls the date back in AU timezones.
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`;
}

function getRange(period) {
  const today = new Date();
  today.setHours(0, 0, 0, 0);
  if (period === "week") {
    const mon = new Date(today);
    mon.setDate(
      today.getDate() - today.getDay() + (today.getDay() === 0 ? -6 : 1)
    );
    const sun = new Date(mon);
    sun.setDate(mon.getDate() + 6);
    return { from: toIso(mon), to: toIso(sun) };
  }
  if (period === "month") {
    return {
      from: toIso(new Date(today.getFullYear(), today.getMonth(), 1)),
      to: toIso(new Date(today.getFullYear(), today.getMonth() + 1, 0))
    };
  }
  return { from: toIso(today), to: toIso(today) };
}

function parseDay(s) {
  const p = String(s).split("-");
  return new Date(Number(p[0]), Number(p[1]) - 1, Number(p[2]));
}

function num(v) {
  const n = Number(v);
  return Number.isFinite(n) ? n : 0;
}

function fix1(v) {
  return num(v).toFixed(1);
}

function asList(x) {
  if (Array.isArray(x)) return x;
  if (x && Array.isArray(x.rows)) return x.rows;
  return [];
}

function niceMax(v) {
  if (v <= 0) return 1;
  const p = Math.pow(10, Math.floor(Math.log10(v)));
  const n = v / p;
  return (n <= 1 ? 1 : n <= 2 ? 2 : n <= 5 ? 5 : 10) * p;
}

const PAD_L = 36;
const PAD_T = 18;
const PAD_B = 28;

/** Column chart geometry. items: [{key,label,value,title,fill?,showLabel?}] */
function columns(items, { W, H, color, max, unit = "", ref, refLabel }) {
  const plotW = W - PAD_L - 8;
  const plotH = H - PAD_T - PAD_B;
  const top = max || niceMax(Math.max(0, ...items.map((i) => num(i.value))));
  const y = (v) => PAD_T + plotH - (v / top) * plotH;
  const slot = plotW / Math.max(items.length, 1);
  const bw = Math.max(Math.min(slot - 8, 56), 4);
  const grid = [0, top / 2, top].map((v, i) => ({
    key: "g" + i,
    y: y(v),
    ty: y(v) + 4,
    label: (Number.isInteger(v) ? v : v.toFixed(1)) + unit
  }));
  const bars = items.map((it, i) => {
    const v = it.value == null ? 0 : num(it.value);
    const h = (v / top) * plotH;
    const x = PAD_L + i * slot + (slot - bw) / 2;
    return {
      key: it.key || "b" + i,
      x,
      y: PAD_T + plotH - h,
      w: bw,
      h: Math.max(h, 0),
      fill: it.fill || color,
      title: it.title,
      hasValue: it.value != null,
      vx: x + bw / 2,
      vy: PAD_T + plotH - h - 6,
      value: it.value == null ? "" : Number.isInteger(v) ? v : v.toFixed(1),
      lx: x + bw / 2,
      ly: H - 8,
      label: it.label,
      showLabel: it.showLabel !== false
    };
  });
  return {
    viewBox: `0 0 ${W} ${H}`,
    plotRight: W - 8,
    grid,
    bars,
    refY: ref == null ? null : y(ref),
    refLabel,
    hasRef: ref != null
  };
}

/** Line chart geometry. items: [{key,label,value|null,title}] */
function lineChart(items, { W, H, min, max, ref, refLabel, color, unit = "" }) {
  const plotW = W - PAD_L - 16;
  const plotH = H - PAD_T - PAD_B;
  const span = max - min || 1;
  const y = (v) => PAD_T + plotH - ((v - min) / span) * plotH;
  const x = (i) =>
    PAD_L + (items.length <= 1 ? plotW / 2 : (i / (items.length - 1)) * plotW);
  const grid = [min, (min + max) / 2, max].map((v, i) => ({
    key: "g" + i,
    y: y(v),
    ty: y(v) + 4,
    label: Math.round(v * 10) / 10 + unit
  }));
  let d = "";
  let pen = false;
  const dots = [];
  items.forEach((it, i) => {
    if (it.value == null) {
      pen = false;
      return;
    }
    const v = Math.min(Math.max(num(it.value), min), max);
    d += (pen ? "L" : "M") + x(i).toFixed(1) + " " + y(v).toFixed(1) + " ";
    pen = true;
    dots.push({
      key: it.key || "d" + i,
      cx: x(i),
      cy: y(v),
      title: it.title
    });
  });
  const labels = items
    .map((it, i) => ({
      key: "l" + i,
      x: x(i),
      y: H - 8,
      text: it.label,
      show:
        items.length <= 4 ||
        i % 2 === items.length % 2 ||
        i === items.length - 1
    }))
    .filter((l) => l.show);
  return {
    viewBox: `0 0 ${W} ${H}`,
    plotRight: PAD_L + plotW,
    grid,
    path: d.trim(),
    hasPath: dots.length > 1,
    dots,
    labels,
    color,
    hasRef: ref != null,
    refY: ref == null ? 0 : y(ref),
    refLabel
  };
}

function arcPoint(cx, cy, r, pct, min, max) {
  const a =
    Math.PI * (1 - (Math.min(Math.max(pct, min), max) - min) / (max - min));
  return [cx + r * Math.cos(a), cy - r * Math.sin(a)];
}

function arcPath(cx, cy, r, from, to, min, max) {
  const p1 = arcPoint(cx, cy, r, from, min, max);
  const p2 = arcPoint(cx, cy, r, to, min, max);
  return `M${p1[0].toFixed(1)} ${p1[1].toFixed(1)} A${r} ${r} 0 0 1 ${p2[0].toFixed(1)} ${p2[1].toFixed(1)}`;
}

export default class KioskDashboard extends LightningElement {
  @api sessionToken;
  @api isSupervisor = false;

  tab = "me"; // default: My view
  period = "week";

  me;
  terr;
  isLoading = true;
  refreshing = false;
  hasError = false;
  errorMessage = "";

  clockText = "00:00:00";

  _refreshTimer;
  _clockTimer;
  _seq = 0;

  connectedCallback() {
    this.load();
    // eslint-disable-next-line @lwc/lwc/no-async-operation
    this._refreshTimer = setInterval(() => this.load(true), AUTO_REFRESH_MS);
    // eslint-disable-next-line @lwc/lwc/no-async-operation
    this._clockTimer = setInterval(() => this.tickClock(), 1000);
  }

  disconnectedCallback() {
    clearInterval(this._refreshTimer);
    clearInterval(this._clockTimer);
  }

  // ── data ────────────────────────────────────────────────────────────────

  async load(silent = false) {
    if (!this.sessionToken) return;
    if (this.tab === "raised") {
      // c-kiosk-raised-work loads itself; drop any in-flight My/Territory load
      this._seq++;
      this.isLoading = false;
      this.refreshing = false;
      this.hasError = false;
      if (silent) this.template.querySelector("c-kiosk-raised-work")?.refresh();
      return;
    }
    const range = getRange(this.period);
    const tab = this.tab;
    const seq = ++this._seq;
    this.hasError = false;
    if (!silent && !(tab === "me" ? this.me : this.terr)) this.isLoading = true;
    this.refreshing = true;
    try {
      const call = tab === "me" ? getMyDashboard : getTerritoryDashboard;
      const raw = await call({
        token: this.sessionToken,
        dateFrom: range.from,
        dateTo: range.to
      });
      if (seq !== this._seq) return; // a newer request superseded this one
      const parsed = JSON.parse(raw);
      if (tab === "me") {
        this.me = parsed;
      } else {
        this.terr = parsed;
      }
      this.tickClock();
    } catch (e) {
      if (seq !== this._seq) return;
      if ((e.body?.message || "").includes("SESSION_EXPIRED")) {
        this.dispatchEvent(
          new CustomEvent("sessionexpired", { bubbles: true, composed: true })
        );
        return;
      }
      // A failed background refresh must not blank a dashboard already on screen.
      if (silent && (tab === "me" ? this.me : this.terr)) return;
      this.hasError = true;
      this.errorMessage = (e.body?.message || "").includes("SESSION_EXPIRED")
        ? "Your session has expired. Please sign in again."
        : "Failed to load dashboard. Check your connection.";
    } finally {
      if (seq === this._seq) {
        this.isLoading = false;
        this.refreshing = false;
      }
    }
  }

  tickClock() {
    const live = this.me?.liveClock;
    if (!live) return;
    const s = Math.max(0, Math.floor((Date.now() - num(live.startMs)) / 1000));
    const p = (n) => String(n).padStart(2, "0");
    this.clockText = `${p(Math.floor(s / 3600))}:${p(Math.floor((s % 3600) / 60))}:${p(s % 60)}`;
  }

  // ── handlers ────────────────────────────────────────────────────────────

  handleTab(evt) {
    const t = evt.currentTarget.dataset.tab;
    if (t === this.tab) return;
    this.tab = t;
    this.load();
  }

  handlePeriod(evt) {
    const p = evt.currentTarget.dataset.period;
    if (p === this.period) return;
    this.period = p;
    this.me = null;
    this.terr = null;
    this.load();
  }

  handleRefresh() {
    if (this.isRaised) {
      this.template.querySelector("c-kiosk-raised-work")?.refresh();
    } else {
      this.load();
    }
  }

  handleOpen(evt) {
    const id = evt.currentTarget.dataset.id;
    if (!id) return;
    this.dispatchEvent(
      new CustomEvent("opendetail", {
        detail: { workOrderId: id },
        bubbles: true,
        composed: true
      })
    );
  }

  // ── shell getters ───────────────────────────────────────────────────────

  get isMe() {
    return this.tab === "me";
  }
  get isTerr() {
    return this.tab === "terr";
  }
  get isRaised() {
    return this.tab === "raised";
  }
  get raisedRange() {
    return getRange(this.period);
  }
  get tabs() {
    return [
      { value: "me", label: "My view" },
      { value: "terr", label: "Territory" },
      { value: "raised", label: "Raised" }
    ].map((t) => ({
      ...t,
      cls: "seg-btn" + (this.tab === t.value ? " on tab-on" : "")
    }));
  }
  get periods() {
    return PERIODS.map((p) => ({
      ...p,
      cls: "seg-btn" + (this.period === p.value ? " on" : "")
    }));
  }
  get refreshLabel() {
    return this.refreshing ? "Refreshing…" : "↻ Refresh";
  }
  get showBody() {
    return !this.isLoading && !this.hasError;
  }
  get showMe() {
    return this.showBody && this.isMe && !!this.me;
  }
  get showTerr() {
    return this.showBody && this.isTerr && !!this.terr;
  }
  get rangeLabel() {
    if (this.isRaised) {
      const r = getRange(this.period);
      return r.from === r.to ? r.from : `${r.from} → ${r.to}`;
    }
    const d = this.isMe ? this.me : this.terr;
    if (!d) return "";
    return d.from === d.to ? d.from : `${d.from} → ${d.to}`;
  }

  // ── My view ─────────────────────────────────────────────────────────────

  get meCounts() {
    const c = this.me?.counts || {};
    return [
      {
        key: "assigned",
        value: num(c.assigned),
        label: "Assigned",
        cls: "cnt-num"
      },
      {
        key: "prog",
        value: num(c.inProgress),
        label: "In progress",
        cls: "cnt-num c1"
      },
      {
        key: "done",
        value: "✓ " + num(c.completed),
        label: "Completed",
        cls: "cnt-num ok"
      },
      {
        key: "late",
        value: "⏰ " + num(c.late),
        label: "Late",
        cls: "cnt-num" + (num(c.late) ? " bad" : "")
      },
      {
        key: "carried",
        value: "↪ " + num(c.carried),
        label: "Carried over",
        cls: "cnt-num" + (num(c.carried) ? " warn" : "")
      },
      {
        key: "queued",
        value: num(c.queued),
        label: `Queued · next ${num(c.queueDays) || 14} d`,
        cls: "cnt-num c3"
      }
    ];
  }

  get meKpis() {
    const W = 220;
    const H = 38;
    return (this.me?.kpis || []).map((k) => {
      const s = (k.spark || []).map(num);
      const max = Math.max(...s, 0);
      const min = Math.min(...s, 0);
      const pts = s.map((y, j) => [
        (j / Math.max(s.length - 1, 1)) * W,
        H - 4 - ((y - min) / (max - min || 1)) * (H - 10)
      ]);
      const line = pts
        .map((p, j) => `${j ? "L" : "M"}${p[0].toFixed(1)} ${p[1].toFixed(1)}`)
        .join(" ");
      const last = pts[pts.length - 1] || [0, H];
      const d = num(k.value) - num(k.prev);
      return {
        key: k.key,
        label: k.label,
        value: num(k.value),
        extra:
          k.key === "findings"
            ? `⚠ ${num(k.attention)} · ✕ ${num(k.scrap)}`
            : "",
        delta: `${d >= 0 ? "▲" : "▼"} ${Math.abs(d)} vs prev`,
        deltaCls: d >= 0 ? "delta up" : "delta dn",
        viewBox: `0 0 ${W} ${H}`,
        area: `${line} L${W} ${H} L0 ${H}Z`,
        line,
        cx: last[0] - 4,
        cy: last[1]
      };
    });
  }

  get liveClock() {
    return this.me?.liveClock || null;
  }
  get hasLive() {
    return !!this.me?.liveClock;
  }
  get liveSub() {
    const l = this.me?.liveClock;
    return l ? `${l.asset || "—"} · Workpack ${l.number || ""}` : "";
  }
  get liveRootId() {
    return this.me?.liveClock?.rootId;
  }
  get liveStarted() {
    const l = this.me?.liveClock;
    if (!l) return "";
    const d = new Date(num(l.startMs));
    return `Started ${String(d.getHours()).padStart(2, "0")}:${String(d.getMinutes()).padStart(2, "0")}`;
  }

  // My clocked hours per work type: top MAX_TYPES by hours, the rest folded into "Other".
  get timeByType() {
    const rows = asList(this.me?.timeByType)
      .map((t) => ({ name: t.name, hours: num(t.hours) }))
      .filter((t) => t.hours > 0)
      .sort((a, b) => b.hours - a.hours);
    const top = rows.slice(0, MAX_TYPES);
    const rest = rows.slice(MAX_TYPES);
    const out = top.map((t, i) => ({ ...t, color: CATS[i] }));
    if (rest.length) {
      out.push({
        name: `Other (${rest.length})`,
        hours: rest.reduce((n, t) => n + t.hours, 0),
        color: OTHER
      });
    }
    return out.map((t) => ({
      ...t,
      key: t.name,
      dotStyle: "background:" + t.color,
      hoursText: fix1(t.hours)
    }));
  }

  get util() {
    const u = this.me?.utilisation || {};
    const available = num(u.available);
    const clocked = num(u.clocked);
    const r = 76;
    const L = 2 * Math.PI * r;
    let off = 0;
    const segs = [];
    this.timeByType.forEach((t) => {
      if (!available) return;
      const len = (t.hours / available) * L;
      if (len <= 0) return;
      segs.push({
        key: t.key,
        dash: `${Math.max(len - 3, 0.1)} ${L}`,
        offset: -off,
        stroke: t.color,
        title: `${t.name} · ${fix1(t.hours)} h`
      });
      off += len;
    });
    return {
      hasAvail: available > 0,
      pctText: u.pct == null ? "—" : u.pct + "%",
      clocked: fix1(clocked),
      available: fix1(available),
      segs
    };
  }

  get gauge() {
    const e = this.me?.efficiency || {};
    const min = 50;
    const max = 150;
    const cx = 120;
    const cy = 120;
    const r = 92;
    const has = e.pct != null;
    const pct = has ? num(e.pct) : 0;
    const ahead = pct >= 100;
    const behind = pct < 85;
    return {
      has,
      text: has ? Math.round(pct) + "%" : "—",
      verdict: !has
        ? "no completed work yet"
        : ahead
          ? "✓ ahead of estimate"
          : behind
            ? "✕ behind estimate"
            : "⚠ close to estimate",
      verdictCls:
        "gauge-verdict " +
        (!has ? "dim" : ahead ? "ok" : behind ? "bad" : "warn"),
      bandBad: arcPath(cx, cy, r, 50, 84, min, max),
      bandWarn: arcPath(cx, cy, r, 85, 99, min, max),
      bandOk: arcPath(cx, cy, r, 100, 150, min, max),
      value: has ? arcPath(cx, cy, r, 50, Math.max(pct, 51), min, max) : "",
      valueStroke: ahead ? OK : behind ? BAD : WARN
    };
  }

  get weekChart() {
    const shift = num(this.me?.week?.[0]?.capacity);
    const days = asList(this.me?.week);
    const maxH = Math.max(
      ...days.map((d) => Math.max(num(d.hours), num(d.capacity))),
      1
    );
    const chart = columns(
      days.map((d) => ({
        key: d.date,
        label: DOW[parseDay(d.date).getDay()],
        value: num(d.hours),
        title: `${d.date} · ${fix1(d.hours)} h clocked of ${fix1(d.capacity)} h`,
        fill: num(d.hours) > num(d.capacity) && num(d.capacity) > 0 ? WARN : C1
      })),
      { W: 640, H: 250, color: C1, max: niceMax(maxH), unit: "h" }
    );
    // per-day capacity ticks
    const slotCount = Math.max(days.length, 1);
    const plotW = 640 - PAD_L - 8;
    const plotH = 250 - PAD_T - PAD_B;
    const top = niceMax(maxH);
    chart.ticks = days
      .map((d, i) => {
        const slot = plotW / slotCount;
        const cx = PAD_L + i * slot + slot / 2;
        const yy = PAD_T + plotH - (num(d.capacity) / top) * plotH;
        return {
          key: "t" + i,
          x1: cx - 34,
          x2: cx + 34,
          y: yy,
          show: num(d.capacity) > 0
        };
      })
      .filter((t) => t.show);
    chart.shift = shift;
    return chart;
  }

  get effChart() {
    const weeks = asList(this.me?.efficiency?.weeks);
    const vals = weeks.map((w) => {
      return w.efficiency == null ? null : num(w.efficiency);
    });
    const real = vals.filter((v) => v != null);
    const lo = Math.min(80, ...real);
    const hi = Math.max(120, ...real);
    const chart = lineChart(
      weeks.map((w) => ({
        key: w.week,
        label: String(w.week).slice(5),
        value: w.efficiency == null ? null : num(w.efficiency),
        title: `${w.week} · ${w.efficiency == null ? "no data" : w.efficiency + "%"}`
      })),
      {
        W: 420,
        H: 250,
        min: Math.floor(lo / 10) * 10,
        max: Math.ceil(hi / 10) * 10,
        ref: 100,
        refLabel: "on estimate",
        color: C3,
        unit: "%"
      }
    );
    chart.empty = real.length === 0;
    return chart;
  }

  get myWorkpacks() {
    return asList(this.me?.myWorkpacks).map((w, i) => {
      const est = num(w.estHours);
      const hrs = num(w.hours);
      const pct = est > 0 ? Math.min(100, (hrs / est) * 100) : 0;
      return {
        ...w,
        key: w.id,
        dotStyle: "background:" + CATS[i % CATS.length],
        hoursText: fix1(hrs),
        estText: est > 0 ? fix1(est) : "—",
        barStyle: `width:${pct}%;background:${hrs > est && est > 0 ? WARN : OK}`,
        hasEst: est > 0
      };
    });
  }
  get hasMyWorkpacks() {
    return this.myWorkpacks.length > 0;
  }

  get myOpenItems() {
    return asList(this.me?.openItems).map((o) => {
      const late = o.daysLate != null;
      const days = num(o.daysLate);
      return {
        ...o,
        key: o.id,
        chipText: late ? `⏰ ${days.toFixed(1)} d late` : "▶ In progress",
        chipCls: "chip " + (late ? (days >= 3 ? "bad" : "warn") : "ok")
      };
    });
  }
  get hasMyOpenItems() {
    return this.myOpenItems.length > 0;
  }

  // ── Territory ───────────────────────────────────────────────────────────

  get cfg() {
    return this.terr?.config || {};
  }

  get flowStages() {
    const f = this.terr?.flow || {};
    return [
      {
        key: "b",
        label: "Backlog · no slot",
        value: num(f.backlog),
        cls: "stage"
      },
      {
        key: "q",
        label: "Queued · booked",
        value: num(f.queued),
        cls: "stage"
      },
      {
        key: "f",
        label: "On the floor",
        value: num(f.onFloor),
        cls: "stage floor"
      },
      {
        key: "c",
        label: "Completed · window",
        value: num(f.completed),
        cls: "stage done"
      }
    ];
  }

  get floorCards() {
    const target = num(this.cfg.targetFloorDays) || 5;
    return asList(this.terr?.floor).map((w) => {
      const days = w.floorDays == null ? null : num(w.floorDays);
      const scale = Math.max(target * 1.6, (days || 0) * 1.05);
      const size = 84;
      const r = size / 2 - 8;
      const L = 2 * Math.PI * r;
      const pct = num(w.progressPct);
      const over = !!w.overTarget;
      const fillPct = days == null ? 0 : Math.min(100, (days / scale) * 100);
      const tgtPct = (target / scale) * 100;
      return {
        ...w,
        key: w.id,
        ringDash: `${(pct / 100) * L} ${L}`,
        ringR: r,
        ringC: size / 2,
        daysText: days == null ? "—" : days.toFixed(1),
        chipCls: "chip " + (over ? "bad" : "ok"),
        chipText: over
          ? `⚠ ${(days - target).toFixed(1)} d over target`
          : "✓ on track",
        fillStyle: `width:${fillPct}%;background:${over ? BAD : OK}`,
        tgtStyle: `left:${tgtPct}%`,
        crewText: (w.crew || []).join(", ") || "—",
        wosText: `${num(w.childrenDone)} / ${num(w.children)} WOs`,
        pctText: pct + "%"
      };
    });
  }
  get hasFloor() {
    return this.floorCards.length > 0;
  }

  get bay() {
    const b = this.terr?.bayBoard;
    const rows = asList(b);
    if (!rows.length) return { has: false, style: "", items: [] };
    const first = rows[0].cells || [];
    const todayIso = toIso(new Date());
    return {
      has: true,
      style: `grid-template-columns:120px repeat(${first.length},minmax(0,1fr))`,
      items: [
        { key: "corner", cls: "bay-h", text: "", title: "" },
        ...first.map((c) => {
          const d = parseDay(c.date);
          const isToday = c.date === todayIso;
          return {
            key: "h" + c.date,
            text: isToday
              ? "Today"
              : `${DOW[d.getDay()].slice(0, 2)} ${d.getDate()}`,
            cls: "bay-h" + (isToday ? " today" : ""),
            title: c.date
          };
        }),
        ...rows.flatMap((r) => [
          { key: "r" + r.id, cls: "bay-r", text: r.name, title: r.name },
          ...(r.cells || []).map((c) => {
            const its = asList(c.items);
            const lines = its.map(
              (i) =>
                `${i.asset || "No asset"} · WO ${i.number} · ${fix1(i.hours)} h`
            );
            const more = its.length > 1 ? ` +${its.length - 1}` : "";
            return {
              key: r.id + c.date,
              cls: "bay-c " + c.state,
              title: `${r.name} · ${c.date}\n${fix1(c.booked)} h booked of ${fix1(c.capacity)} h${
                c.state === "over" ? " · over capacity" : ""
              }${lines.length ? "\n" + lines.join("\n") : ""}`,
              hours: num(c.booked) > 0 ? fix1(c.booked) : "",
              label: its.length
                ? (its[0].asset || `WO ${its[0].number}`) + more
                : ""
            };
          })
        ])
      ]
    };
  }

  get queueChart() {
    const days = asList(this.terr?.queue?.days);
    const maxH = Math.max(
      ...days.map((d) => Math.max(num(d.booked), num(d.capacity))),
      1
    );
    const top = niceMax(maxH);
    const chart = columns(
      days.map((d, i) => {
        const dt = parseDay(d.date);
        return {
          key: d.date,
          label: i % 2 === 0 ? `${dt.getDate()}/${dt.getMonth() + 1}` : "",
          value: num(d.booked),
          title: `${d.date} · ${fix1(d.booked)} h booked of ${fix1(d.capacity)} h${
            num(d.booked) > num(d.capacity) ? " · over capacity" : ""
          }`,
          fill:
            num(d.booked) > num(d.capacity) && num(d.capacity) > 0 ? WARN : C1
        };
      }),
      { W: 640, H: 240, color: C1, max: top, unit: "h" }
    );
    const plotW = 640 - PAD_L - 8;
    const plotH = 240 - PAD_T - PAD_B;
    const slot = plotW / Math.max(days.length, 1);
    chart.bands = days.map((d, i) => {
      const h = (num(d.capacity) / top) * plotH;
      return {
        key: "c" + i,
        x: PAD_L + i * slot + 1,
        y: PAD_T + plotH - h,
        w: Math.max(slot - 2, 1),
        h
      };
    });
    return chart;
  }

  get nextQueued() {
    return asList(this.terr?.queue?.next)
      .slice(0, 5)
      .map((n) => ({
        ...n,
        key: n.id,
        when: new Date(num(n.start)).toLocaleDateString(undefined, {
          weekday: "short",
          day: "numeric",
          month: "short"
        }),
        est: n.estHours == null ? "" : fix1(n.estHours) + " h"
      }));
  }
  get hasNextQueued() {
    return this.nextQueued.length > 0;
  }

  get leftovers() {
    return asList(this.terr?.leftovers).map((l) => {
      const d = num(l.daysLate);
      const open = num(l.openChildren);
      return {
        ...l,
        key: l.id,
        chipCls: "chip " + (d >= 3 ? "bad" : "warn"),
        chipText: `⏰ ${d.toFixed(1)} d late`,
        assetName: l.asset || "No asset",
        detail: `WO ${l.number} · ${l.status}${open ? ` · ${open} open WO${open > 1 ? "s" : ""}` : ""}`,
        meterStyle: `width:${Math.min(d / 5, 1) * 100}%;background:${d >= 3 ? BAD : WARN}`
      };
    });
  }
  get hasLeftovers() {
    return this.leftovers.length > 0;
  }
  get leftoverPadText() {
    return `±${num(this.cfg.leftoverPadDays)} d around the selected period`;
  }

  get weeks() {
    return asList(this.terr?.weekly?.weeks);
  }

  get thruChart() {
    return columns(
      this.weeks.map((w) => ({
        key: w.week,
        label: String(w.week).slice(5),
        value: num(w.completed),
        title: `Week of ${w.week} · ${num(w.completed)} completed`
      })),
      { W: 360, H: 200, color: C4 }
    );
  }

  get dwellChart() {
    const target = num(this.cfg.targetFloorDays) || 5;
    const vals = this.weeks
      .filter((w) => w.medianFloorDays != null)
      .map((w) => num(w.medianFloorDays));
    const hi = Math.ceil(Math.max(target + 1, ...vals));
    const chart = lineChart(
      this.weeks.map((w) => ({
        key: w.week,
        label: String(w.week).slice(5),
        value: w.medianFloorDays == null ? null : num(w.medianFloorDays),
        title: `Week of ${w.week} · ${w.medianFloorDays == null ? "none completed" : num(w.medianFloorDays).toFixed(1) + " d median"}`
      })),
      {
        W: 360,
        H: 200,
        min: 0,
        max: hi,
        ref: target,
        refLabel: `target ${target} d`,
        color: C3,
        unit: " d"
      }
    );
    chart.empty = vals.length === 0;
    return chart;
  }

  get findChart() {
    return columns(
      this.weeks.map((w) => ({
        key: w.week,
        label: String(w.week).slice(5),
        value: w.findingsPct == null ? null : num(w.findingsPct),
        title: `Week of ${w.week} · ${w.findingsPct == null ? "no measures" : w.findingsPct + "% findings"}`,
        fill: WARN
      })),
      { W: 360, H: 200, color: WARN, max: 100, unit: "%" }
    );
  }

  get quality() {
    const q = this.terr?.quality || {};
    return {
      total: num(q.total),
      attention: num(q.attention),
      scrap: num(q.scrap),
      pct: num(q.findingsPct),
      top: asList(q.topComponents).map((t, i) => ({
        key: "tc" + i,
        label: t.label,
        count: num(t.count)
      })),
      hasTop: asList(q.topComponents).length > 0
    };
  }

  get pva() {
    const rows = asList(this.terr?.planVsActual);
    const X0 = 190;
    const W = 400;
    const max = niceMax(
      Math.max(1, ...rows.map((r) => Math.max(num(r.estimated), num(r.actual))))
    );
    const X = (v) => X0 + (v / max) * W;
    const H = Math.max(rows.length * 38 + 34, 120);
    return {
      has: rows.length > 0,
      viewBox: `0 0 640 ${H}`,
      ticks: [0, max / 4, max / 2, (3 * max) / 4, max].map((t, i) => ({
        key: "t" + i,
        x: X(t),
        y2: H - 24,
        ty: H - 6,
        label: Math.round(t * 10) / 10 + "h"
      })),
      rows: rows.map((r, i) => {
        const e = num(r.estimated);
        const a = num(r.actual);
        const over = a > e;
        const y = 24 + i * 38;
        const diff = e > 0 ? Math.round(((a - e) / e) * 100) : null;
        return {
          key: "r" + i,
          name: r.workType,
          y,
          ty: y + 4,
          ex: X(e),
          ax: X(a),
          lineStroke: over ? WARN : OK,
          lx: X(Math.max(e, a)) + 14,
          diffText: diff == null ? "" : (over ? "⚠ +" : "✓ ") + diff + "%",
          diffFill: over ? WARN : OK,
          eTitle: `${r.workType} · estimated ${fix1(e)} h`,
          aTitle: `${r.workType} · clocked ${fix1(a)} h`
        };
      })
    };
  }

  get delays() {
    const rows = asList(this.terr?.delays);
    const max = Math.max(1, ...rows.map((r) => num(r.count)));
    const total = rows.reduce((s, r) => s + num(r.count), 0) || 1;
    let cum = 0;
    return {
      has: rows.length > 0,
      viewBox: `0 0 420 ${Math.max(rows.length * 44 + 8, 60)}`,
      rows: rows.map((r, i) => {
        cum += num(r.count);
        const y = 6 + i * 44;
        const w = (num(r.count) / max) * 320;
        return {
          key: "d" + i,
          label: r.label,
          ly: y + 12,
          by: y + 18,
          w,
          vx: 8 + w + 8,
          vy: y + 30,
          cum: Math.round((cum / total) * 100) + "% cum.",
          count: num(r.count),
          title: `${r.label} · ${num(r.count)} work orders`
        };
      })
    };
  }

  get partsBlockers() {
    return asList(this.terr?.partsBlockers).map((p) => ({
      ...p,
      key: p.id,
      chipText: `${num(p.missingCount)} part${num(p.missingCount) === 1 ? "" : "s"}`,
      chipCls: "chip " + (num(p.missingCount) > 1 ? "bad" : "warn"),
      assetName: p.asset || "No asset",
      detail: `WO ${p.number} · ${(p.missing || []).join(", ")}`
    }));
  }
  get hasPartsBlockers() {
    return this.partsBlockers.length > 0;
  }

  get repeatVisits() {
    return asList(this.terr?.repeatVisits).map((r, i) => ({
      ...r,
      key: "rv" + i,
      gapText: num(r.gapDays).toFixed(1) + " d later"
    }));
  }
  get hasRepeatVisits() {
    return this.repeatVisits.length > 0;
  }
  get repeatCount() {
    return this.repeatVisits.length;
  }
}

// Chart view-models are pure functions of the loaded payload. Memoise them on
// the payload identity so the template's repeated property reads (viewBox,
// grid, bars…) don't rebuild the geometry each time.
const MEMO_SOURCES = {
  util: "me",
  gauge: "me",
  weekChart: "me",
  effChart: "me",
  bay: "terr",
  queueChart: "terr",
  thruChart: "terr",
  dwellChart: "terr",
  findChart: "terr",
  pva: "terr",
  delays: "terr"
};
Object.keys(MEMO_SOURCES).forEach((name) => {
  const getter = Object.getOwnPropertyDescriptor(
    KioskDashboard.prototype,
    name
  ).get;
  Object.defineProperty(KioskDashboard.prototype, name, {
    configurable: true,
    get() {
      const src = this[MEMO_SOURCES[name]];
      if (!this._memo) this._memo = {};
      const hit = this._memo[name];
      if (hit && hit.src === src) return hit.val;
      const val = getter.call(this);
      this._memo[name] = { src, val };
      return val;
    }
  });
});
