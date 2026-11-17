import { createElement } from "lwc";
import KioskDashboard from "c/kioskDashboard";
import getTerritoryDashboard from "@salesforce/apex/KioskDashboardController.getTerritoryDashboard";
import getMyDashboard from "@salesforce/apex/KioskDashboardController.getMyDashboard";

jest.mock(
  "@salesforce/apex/KioskDashboardController.getTerritoryDashboard",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/KioskDashboardController.getMyDashboard",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/WorkpackDemoGenerator.generateDemoWorkpack",
  () => ({ default: jest.fn() }),
  { virtual: true }
);

const ME = {
  from: "2026-11-09",
  to: "2026-11-15",
  counts: { workpacks: 2, completed: 1, openItems: 1, clockedHours: 12.5 },
  utilisation: { clocked: 12.5, available: 38, pct: 33 },
  liveClock: null,
  efficiency: { pct: null, weeks: [] },
  week: [{ date: "2026-11-09", hours: 4, capacity: 7.6 }],
  myWorkpacks: [],
  openItems: []
};
const TERR = {
  from: "2026-11-09",
  to: "2026-11-15",
  config: { targetFloorDays: 5, queueHorizonDays: 14, leftoverPadDays: 7 },
  flow: { backlog: 3, queued: 2, onFloor: 1, completed: 4 },
  floor: [],
  bayBoard: { rowKind: "technician", days: 0, rows: [] },
  queue: { days: [], next: [] },
  leftovers: [],
  weekly: { weeks: [] },
  quality: {
    total: 0,
    attention: 0,
    scrap: 0,
    findingsPct: 0,
    topComponents: []
  },
  planVsActual: { rows: [] },
  delays: [],
  partsBlockers: [],
  repeatVisits: []
};

async function flush() {
  // eslint-disable-next-line @lwc/lwc/no-async-operation
  await new Promise((r) => setTimeout(r, 0));
}

function mount() {
  const el = createElement("c-kiosk-dashboard", { is: KioskDashboard });
  el.sessionToken = "tok";
  document.body.appendChild(el);
  return el;
}

describe("c-kiosk-dashboard", () => {
  beforeEach(() => {
    getMyDashboard.mockResolvedValue(JSON.stringify(ME));
    getTerritoryDashboard.mockResolvedValue(JSON.stringify(TERR));
  });
  afterEach(() => {
    while (document.body.firstChild) {
      document.body.removeChild(document.body.firstChild);
    }
    jest.clearAllMocks();
  });

  it("opens on My view and loads only the Me payload", async () => {
    const el = mount();
    await flush();
    expect(getMyDashboard).toHaveBeenCalledTimes(1);
    expect(getTerritoryDashboard).not.toHaveBeenCalled();
    expect(el.shadowRoot.textContent).toContain("Not clocked in");
    expect(el.shadowRoot.textContent).toContain("Nothing open.");
  });

  it("loads the Territory payload when the tab is switched", async () => {
    const el = mount();
    await flush();
    const tab = [...el.shadowRoot.querySelectorAll("button")].find(
      (b) => b.dataset.tab === "terr"
    );
    tab.click();
    await flush();
    expect(getTerritoryDashboard).toHaveBeenCalledTimes(1);
    const text = el.shadowRoot.textContent;
    expect(text).toContain("Workshop flow");
    expect(text).toContain("Nothing on the floor right now.");
    expect(text).toContain("No leftovers in this window.");
  });

  it("reloads with a new range when the period changes", async () => {
    const el = mount();
    await flush();
    const month = [...el.shadowRoot.querySelectorAll("button")].find(
      (b) => b.dataset.period === "month"
    );
    month.click();
    await flush();
    expect(getMyDashboard).toHaveBeenCalledTimes(2);
    const args = getMyDashboard.mock.calls[1][0];
    expect(args.dateFrom.endsWith("-01")).toBe(true);
  });

  it("fires sessionexpired (portal returns to login) when the token has expired", async () => {
    getMyDashboard.mockRejectedValue({ body: { message: "SESSION_EXPIRED" } });
    const handler = jest.fn();
    document.body.addEventListener("sessionexpired", handler);
    mount();
    await flush();
    document.body.removeEventListener("sessionexpired", handler);
    expect(handler).toHaveBeenCalledTimes(1);
  });

  it("fires opendetail when Resume is pressed on an open item", async () => {
    getMyDashboard.mockResolvedValue(
      JSON.stringify({
        ...ME,
        openItems: [
          {
            id: "0WO1",
            number: "0001",
            asset: "HT-02",
            status: "In Progress",
            reason: "In progress",
            daysLate: null
          }
        ]
      })
    );
    const el = mount();
    const handler = jest.fn();
    el.addEventListener("opendetail", handler);
    await flush();
    const resume = [...el.shadowRoot.querySelectorAll("button")].find(
      (b) => b.dataset.id === "0WO1"
    );
    resume.click();
    expect(handler).toHaveBeenCalledTimes(1);
    expect(handler.mock.calls[0][0].detail.workOrderId).toBe("0WO1");
  });
});
