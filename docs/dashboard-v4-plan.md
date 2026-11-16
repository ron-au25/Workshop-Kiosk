# Kiosk Dashboard v4 — plan

Status: BUILT 2026-11-12 (Apex + kioskDashboard LWC + Kiosk Config "Dashboard" settings deployed to rsfieldnov25.demo; v4.0).

## Goal

Replace the minimal Workshop Dashboard (5 counters, work-type donut, critical jobs, jobs/day)
with two views:

- **Territory** — how is the workshop floor doing: what is on the floor, what is queued, what is left over, how long assets stay.
- **Me** — personal review for the signed-in technician: my time, my output, my open items.

Out of scope: anything the Time Tracking dashboard already does (per-employee hours table,
daily hours per employee chart, approval status New/Submitted/Approved/Rejected, SHORT/LONG/VARIANCE
flags, bulk approve). Dashboard links to Time Tracking instead of copying it.

## What the org data supports (verified 2026-11-12, rsfieldnov25.demo, territory Sydney 0HhIg000000L2amKAC)

| Source                                  | Fact                                                                                                                                          | Impact                                                                                                         |
| --------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------- |
| `Time_Report__c`                        | Person = `Resource_Name__c` (text, no lookup). Kiosk clock writes `workerName`; history has short names ("Aleen") next to full ("Aleen Reed") | "Me" view matches on the exact kiosk worker name; older free-text rows won't match                             |
| `Time_Report__c`                        | Clock is written on workpack root (`Work_Order__c`)                                                                                           | Floor time / hours per workpack available; per child WO not                                                    |
| `ServiceAppointment`                    | `ActualStartTime`/`ActualEndTime` = 0 rows filled org-wide                                                                                    | Can't use SA actuals; floor time must come from clock records + WO status                                      |
| Root WOs in Sydney                      | 156: 154 New, 1 In Progress, 1 Partially Completed. `Basic_Finish_Date__c` 0 filled, `Est_Labour_Hours__c` 44 filled                          | Due-date/overdue needs SA `SchedEndTime` (not the finish-date field); demo needs more in-flight/completed data |
| SAs in Sydney                           | 91 Scheduled, 5 In Progress, 5 Completed, 14 no status                                                                                        | Enough for queue; thin for throughput trends                                                                   |
| `Measure_Point__c.Measure_Type__c`      | OK 52, Attention 52, Scrap 2, Measure 462, blank 463                                                                                          | Findings rate works                                                                                            |
| `WorkOrder.Raised_Task__c`              | 0 rows true                                                                                                                                   | "Finds raised" KPI will show 0 until used                                                                      |
| `Work_Delay_Codes__c`, `Cause_Codes__c` | Exist (Notes & codes tab)                                                                                                                     | Delay reasons chart possible; fill rate not checked yet                                                        |

## Territory view

1. **On the floor now** (headline): one card per workpack In Progress or Partially Completed
   - asset name, bay (ServiceCrew, as in the capacity model), progress ring (reuse the existing workpack progress rollup)
   - **dwell time** = now − first clock-in on the workpack tree. Shown as an ageing bar, amber/red against a target (new Kiosk Config setting `targetFloorDays`)
2. **Queue & backlog**
   - **Queued** = workpack New with an SA scheduled in the future (the next N days, in order)
   - **Backlog** = workpack New with no scheduled SA
   - **Load**: sum of `Est_Labour_Hours__c` (falling back to `DurationInMinutes`) shown as days of work, divided by daily capacity (territory resources × operating hours)
3. **Leftovers / carry-over**
   - the SA's `SchedEndTime` is past and the WO is not Completed
   - plus child WOs still open inside a Partially Completed workpack
   - list with how many days late, oldest first
4. **Turnaround trend**: workpacks completed per week (last 8 weeks) and median floor time per week
5. **Quality**: Attention + Scrap share of recorded measures, by work type and by asset type. Top 5 components with findings.
6. **Delay reasons**: Pareto of `Work_Delay_Codes__c` on open/late WOs (only if the data is filled)
7. **Plan vs actual by work type**: estimated hours vs clocked hours. This is a work-type view, not per person, so it doesn't duplicate Time Tracking.

## Me view

1. **My time** (period: today / week / month)
   - clocked hours vs available hours (operating hours), shown as a utilisation ring
   - split by workpack and by work type
   - live clock if one is running
2. **My output**
   - measures recorded and steps completed
   - WOs I completed
   - findings I raised (Attention/Scrap)
   - raised tasks
3. **My efficiency**: estimated hours of WOs I completed ÷ my clocked hours, with a 4-week sparkline
4. **My open items**: my assigned WOs that are late or left over, with one tap to resume

## Advice (extra)

- **Bay board**: bays × days strip (occupied / free / overrun). Built on the existing ServiceCrew capacity model.
- **Parts blockers**: WOs whose required parts are not consumed and whose next step is parts. This reuses the `ProductRequired` COALESCE already in the code.
- **Repeat visits**: the same asset back in the workshop within 30 days of completion (a rework signal).
- **Tap-through**: every tile opens the filtered work-order list or the Asset Review. There are no dead-end numbers.

## Technical approach

- **New Apex**, each returning a JSON string (the custom-DTO marshalling gotcha applies):
  - `getTerritoryDashboard(token, dateFrom, dateTo)`
  - `getMyDashboard(token, dateFrom, dateTo)`
  - Reads run in SYSTEM_MODE where needed (the WorkPlan Private OWD pattern) and are scoped to the token's territory and worker.
- **LWC**: rebuild `kioskDashboard` with Territory / Me tabs.
  - SVG charts in the current style, `c/kioskUi` buttons, both themes.
  - Not `cacheable=true`, for the imperative reads.
- **Kiosk Config**: `targetFloorDays`, queue horizon days, whether Territory is visible to technicians.
- **Demo data**: extend `WorkpackDemoGenerator` (or a seed script) to create:
  - in-flight and completed workpacks with clock records over the past 8 weeks
  - late SAs
  - delay codes
- **Tests**: Apex tests for both methods; Jest for tab switching and empty states.

## Build order

1. Apex `getTerritoryDashboard` (floor, queue, leftovers) plus tests
2. LWC Territory tab: floor cards, queue, leftovers
3. Apex `getMyDashboard` plus the Me tab
4. Trends, quality, delay reasons, plan vs actual
5. Demo seed data, screenshots, docs

## Decisions (2026-11-12)

- Mock approved: `docs/mockups/dashboard-v4.html`.
- Workpack = any root WO (`ParentWorkOrderId = null`). My view default; Territory visible to everyone.
- Floor start = first clock-in, stored once on root `WorkOrder.Work_Start__c` (StartDate stays planned). Backfilled from earliest Time_Report per tree.
- Time_Report links to the worker via new lookup `Service_Resource__c` (deployed). Clock code matches on it. Backfill: 120/140 linked; unmatched: Crew A, Alan, Ron, blank, Beta.
- Bay board rows = ServiceCrew when territory has crews, else technicians (Sydney has 0 crews; all 7 are in 7 Mile).
- Capacity = territory operating hours (Sydney 07–19 Mon–Fri, 09–16 Sat–Sun) x active members; Kiosk Config shift-hours override (e.g. 7.6) caps hours/day.
- Leftovers limited to the selected window: Today ±1 d, Week ±7 d, Month ±30 d.
- No drill-down yet. Don't duplicate Time Tracking.

## Sydney data gaps (verified 2026-11-12)

- 2 future SAs, 99 past-open SAs: move most forward.
- 0 completed root WOs: complete a few with backdated time reports (throughput, dwell, repeat).
- 0 delay codes: set on a few workpacks.
- Scrap: 2 set (a4FIf00000158rzMAA HT-01, a4FIf00000158toMAA HT02 Diesel Engine).
