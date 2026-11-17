/**
 * Dashboard v4 data for the Workshop Kiosk (Territory and Me views).
 * Both methods validate the kiosk session token, scope every read to the token's
 * territory (and worker for Me) and return a JSON string (custom DTOs marshal badly
 * through LWC, see lwc-apex-dto-marshalling).
 *
 * Reads use SYSTEM_MODE on purpose: the kiosk worker is not a Salesforce user, the
 * supervisor permission set does not cover TimeSlot / ServiceTerritoryMember /
 * AssignedResource, and WorkPlan-style OWDs are Private. Scoping is done by the
 * token's territory / worker id, never by caller input.
 *
 * Metric definitions:
 *  - Workpack = root WorkOrder (ParentWorkOrderId = null)
 *  - Floor start = WorkOrder.Work_Start__c; completion = last Time_Report End_Time__c
 *  - Queued = root New with a future booked appointment; Backlog = root New without
 *  - Leftover = booked appointment ended before now (inside the window pad) and the
 *    workpack is not Completed / Closed
 *  - Repeat visit = same asset starts again within 30 days of a completion
 */
public with sharing class KioskDashboardController {
  private static final Set<String> DONE_STATUS = new Set<String>{
    'Completed',
    'Closed'
  };
  private static final List<String> DEAD_SA_STATUS = new List<String>{
    'Canceled',
    'Completed',
    'Cannot Complete'
  };
  private static final List<String> DAY_NAMES = new List<String>{
    'Sunday',
    'Monday',
    'Tuesday',
    'Wednesday',
    'Thursday',
    'Friday',
    'Saturday'
  };
  private static final Integer HISTORY_DAYS = 90;
  private static final Integer WEEKS = 8;
  private static final Integer REPEAT_DAYS = 30;
  private static final Long MS_HOUR = 3600000L;
  private static final Long MS_DAY = 86400000L;

  // ── Entry points ───────────────────────────────────────────────────────────

  /**
   * Territory view.
   * @param token kiosk session token
   * @param dateFrom window start (yyyy-MM-dd), blank = today
   * @param dateTo window end (yyyy-MM-dd), blank = dateFrom
   * @return JSON string
   */
  @AuraEnabled(cacheable=false)
  public static String getTerritoryDashboard(
    String token,
    String dateFrom,
    String dateTo
  ) {
    Map<String, String> session = requireSession(token);
    Id terr = parseId(session.get('territoryId'));
    Ctx c = new Ctx(token, dateFrom, dateTo);
    c.terr = terr;
    loadCapacity(c);
    loadRoots(c);
    loadTime(c, null);
    loadAppointments(c);

    Map<String, Object> out = new Map<String, Object>();
    out.put('generatedAt', Datetime.now().getTime());
    out.put('from', String.valueOf(c.fromDate));
    out.put('to', String.valueOf(c.toDate));
    out.put('config', c.configOut());
    out.put('flow', buildFlow(c));
    out.put('floor', buildFloor(c));
    out.put('bayBoard', buildBayBoard(c));
    out.put('queue', buildQueue(c));
    out.put('leftovers', buildLeftovers(c));
    out.put('weekly', buildWeekly(c));
    out.put('quality', buildQuality(c));
    out.put('planVsActual', buildPlanVsActual(c));
    out.put('delays', buildDelays(c));
    out.put('partsBlockers', buildPartsBlockers(c));
    out.put('repeatVisits', buildRepeatVisits(c));
    return JSON.serialize(out);
  }

  /**
   * Me view for the signed-in technician.
   * Measures recorded / steps completed are not included: neither record carries a
   * worker reference, so they cannot be attributed to a person.
   * @param token kiosk session token
   * @param dateFrom window start (yyyy-MM-dd), blank = today
   * @param dateTo window end (yyyy-MM-dd), blank = dateFrom
   * @return JSON string
   */
  @AuraEnabled(cacheable=false)
  public static String getMyDashboard(
    String token,
    String dateFrom,
    String dateTo
  ) {
    Map<String, String> session = requireSession(token);
    Ctx c = new Ctx(token, dateFrom, dateTo);
    c.terr = parseId(session.get('territoryId'));
    c.me = parseId(session.get('workerId'));
    loadCapacity(c);
    loadRoots(c);
    loadTime(c, c.me);
    loadAppointments(c);

    Map<String, Object> out = new Map<String, Object>();
    out.put('generatedAt', Datetime.now().getTime());
    out.put('from', String.valueOf(c.fromDate));
    out.put('to', String.valueOf(c.toDate));
    out.putAll(buildMe(c));
    return JSON.serialize(out);
  }

  /**
   * Raised tab: every kiosk-raised task (WorkOrder.Raised_Task__c) in the token's
   * territory that is still open, plus done ones changed in the last 90 days.
   * One SOQL; returns rows only - the LWC derives KPIs, filters and sorting so a
   * drawer save (KioskController.saveTaskChanges) never needs a reload.
   * @return JSON {generatedAt, rows:[taskRow], truncated}
   */
  @AuraEnabled(cacheable=false)
  public static String getRaisedDashboard(String token) {
    Map<String, String> session = requireSession(token);
    Id terr = parseId(session.get('territoryId'));
    Datetime since = Datetime.now().addDays(-HISTORY_DAYS);
    List<String> done = new List<String>(DONE_STATUS);
    List<WorkOrder> rows = (List<WorkOrder>) Database.query(
      'SELECT ' +
        KioskController.TASK_ROW_FIELDS +
        ' FROM WorkOrder WHERE Raised_Task__c = true AND ServiceTerritoryId = :terr' +
        ' AND (Status NOT IN :done OR LastModifiedDate >= :since)' +
        ' ORDER BY CreatedDate DESC LIMIT ' +
        (RAISED_LIMIT + 1),
      AccessLevel.SYSTEM_MODE
    );
    List<Object> out = new List<Object>();
    for (Integer i = 0; i < Math.min(rows.size(), RAISED_LIMIT); i++)
      out.add(KioskController.taskRow(rows[i]));
    return JSON.serialize(
      new Map<String, Object>{
        'generatedAt' => Datetime.now().getTime(),
        'me' => session.get('workerId'),
        'rows' => out,
        'truncated' => rows.size() > RAISED_LIMIT
      }
    );
  }

  private static final Integer RAISED_LIMIT = 500;

  // ── Context ────────────────────────────────────────────────────────────────

  private class Ctx {
    String token;
    Id terr;
    Id me;
    Date fromDate;
    Date toDate;
    Date today = Date.today();
    Datetime nowDt = Datetime.now();
    Integer pad;
    Decimal targetFloorDays = 5;
    Integer queueHorizon = 14;
    Decimal shiftHours = 0;
    // capacity
    Map<Integer, Decimal> hoursByDow = new Map<Integer, Decimal>();
    Map<Id, String> techNames = new Map<Id, String>();
    // data
    List<WorkOrder> roots = new List<WorkOrder>();
    Map<Id, WorkOrder> rootById = new Map<Id, WorkOrder>();
    Map<Id, Id> rootOfChild = new Map<Id, Id>();
    Map<Id, List<WorkOrder>> kidsByRoot = new Map<Id, List<WorkOrder>>();
    List<Time_Report__c> reports = new List<Time_Report__c>();
    Map<Id, Datetime> completionByRoot = new Map<Id, Datetime>();
    Map<Id, Decimal> hoursByRoot = new Map<Id, Decimal>();
    List<ServiceAppointment> sas = new List<ServiceAppointment>();
    Map<Id, List<Id>> resourcesBySa = new Map<Id, List<Id>>();

    Ctx(String token, String dateFrom, String dateTo) {
      this.token = token;
      this.fromDate = parseDate(dateFrom, today);
      this.toDate = parseDate(dateTo, this.fromDate);
      if (this.toDate < this.fromDate)
        this.toDate = this.fromDate;
      Integer span = this.fromDate.daysBetween(this.toDate);
      this.pad = span <= 1 ? 1 : (span <= 7 ? 7 : 30);
      try {
        Object parsed = JSON.deserializeUntyped(
          KioskController.getKioskConfig(token)
        );
        if (parsed instanceof Map<String, Object>) {
          Map<String, Object> cfg = (Map<String, Object>) parsed;
          targetFloorDays = num(cfg.get('targetFloorDays'), 5);
          queueHorizon = num(cfg.get('queueHorizonDays'), 14).intValue();
          shiftHours = num(cfg.get('shiftHours'), 0);
        }
      } catch (Exception e) {
        // config is optional - defaults stand
      }
      if (queueHorizon < 1)
        queueHorizon = 14;
    }

    Map<String, Object> configOut() {
      return new Map<String, Object>{
        'targetFloorDays' => targetFloorDays,
        'queueHorizonDays' => queueHorizon,
        'shiftHours' => shiftHours,
        'leftoverPadDays' => pad
      };
    }

    Datetime windowStart() {
      return Datetime.newInstance(fromDate, Time.newInstance(0, 0, 0, 0));
    }

    Datetime windowEnd() {
      return Datetime.newInstance(
        toDate.addDays(1),
        Time.newInstance(0, 0, 0, 0)
      );
    }

    Decimal capacityHours(Date d) {
      Decimal h = hoursByDow.get(dow(d));
      if (h == null || h <= 0)
        return 0;
      return (shiftHours > 0 && shiftHours < h) ? shiftHours : h;
    }

    Id rootFor(Id woId) {
      if (woId == null)
        return null;
      if (rootById.containsKey(woId))
        return woId;
      return rootOfChild.get(woId);
    }

    Boolean isDone(WorkOrder w) {
      return w != null && DONE_STATUS.contains(w.Status);
    }

    Datetime completionOf(Id rootId) {
      return completionByRoot.get(rootId);
    }
  }

  // ── Loaders ────────────────────────────────────────────────────────────────

  private static void loadCapacity(Ctx c) {
    Id terr = c.terr;
    Datetime nowDt = c.nowDt;
    for (
      TimeSlot ts : (List<TimeSlot>) Database.query(
        'SELECT DayOfWeek, StartTime, EndTime FROM TimeSlot WHERE OperatingHoursId IN ' +
        '(SELECT OperatingHoursId FROM ServiceTerritory WHERE Id = :terr)',
        AccessLevel.SYSTEM_MODE
      )
    ) {
      Integer idx = DAY_NAMES.indexOf(ts.DayOfWeek);
      if (idx < 0 || ts.StartTime == null || ts.EndTime == null)
        continue;
      Decimal hrs =
        Decimal.valueOf(
          ts.EndTime.hour() * 60 +
            ts.EndTime.minute() -
            ts.StartTime.hour() * 60 -
            ts.StartTime.minute()
        ) / 60;
      Decimal prev = c.hoursByDow.get(idx);
      c.hoursByDow.put(idx, (prev == null ? 0 : prev) + hrs);
    }
    for (
      ServiceTerritoryMember m : (List<ServiceTerritoryMember>) Database.query(
        'SELECT ServiceResourceId, ServiceResource.Name FROM ServiceTerritoryMember ' +
          'WHERE ServiceTerritoryId = :terr AND ServiceResource.IsActive = true ' +
          'AND EffectiveStartDate <= :nowDt AND (EffectiveEndDate = null OR EffectiveEndDate >= :nowDt)',
        AccessLevel.SYSTEM_MODE
      )
    ) {
      c.techNames.put(m.ServiceResourceId, m.ServiceResource.Name);
    }
  }

  private static void loadRoots(Ctx c) {
    Id terr = c.terr;
    c.roots = [
      SELECT
        Id,
        WorkOrderNumber,
        Status,
        AssetId,
        Asset.Name,
        WorkTypeId,
        WorkType.Name,
        Work_Start__c,
        Est_Labour_Hours__c,
        Work_Delay_Codes__c,
        CreatedDate
      FROM WorkOrder
      WHERE ServiceTerritoryId = :terr AND ParentWorkOrderId = NULL
      WITH SYSTEM_MODE
      ORDER BY CreatedDate DESC
      LIMIT 2000
    ];
    Set<Id> openIds = new Set<Id>();
    for (WorkOrder w : c.roots) {
      c.rootById.put(w.Id, w);
      if (!c.isDone(w))
        openIds.add(w.Id);
    }
    if (openIds.isEmpty())
      return;
    for (WorkOrder k : [
      SELECT
        Id,
        RootWorkOrderId,
        Status,
        WorkTypeId,
        Work_Delay_Codes__c,
        WorkOrderNumber
      FROM WorkOrder
      WHERE RootWorkOrderId IN :openIds AND ParentWorkOrderId != NULL
      WITH SYSTEM_MODE
      LIMIT 10000
    ]) {
      c.rootOfChild.put(k.Id, k.RootWorkOrderId);
      List<WorkOrder> l = c.kidsByRoot.get(k.RootWorkOrderId);
      if (l == null) {
        l = new List<WorkOrder>();
        c.kidsByRoot.put(k.RootWorkOrderId, l);
      }
      l.add(k);
    }
  }

  /** Time reports for the territory (or one worker) over the history window. */
  private static void loadTime(Ctx c, Id onlyWorker) {
    Id terr = c.terr;
    Datetime since = Datetime.newInstance(
      c.today.addDays(-HISTORY_DAYS),
      Time.newInstance(0, 0, 0, 0)
    );
    if (onlyWorker == null) {
      c.reports = [
        SELECT
          Id,
          Work_Order__c,
          Work_Order__r.RootWorkOrderId,
          Work_Order__r.WorkType.Name,
          Service_Resource__c,
          Resource_Name__c,
          Start_Time__c,
          End_Time__c
        FROM Time_Report__c
        WHERE
          Work_Order__r.ServiceTerritoryId = :terr
          AND Start_Time__c >= :since
        WITH SYSTEM_MODE
        LIMIT 10000
      ];
    } else {
      c.reports = [
        SELECT
          Id,
          Work_Order__c,
          Work_Order__r.RootWorkOrderId,
          Work_Order__r.WorkType.Name,
          Service_Resource__c,
          Resource_Name__c,
          Start_Time__c,
          End_Time__c
        FROM Time_Report__c
        WHERE
          Work_Order__r.ServiceTerritoryId = :terr
          AND Start_Time__c >= :since
          AND Service_Resource__c = :onlyWorker
        WITH SYSTEM_MODE
        LIMIT 10000
      ];
    }
    for (Time_Report__c t : c.reports) {
      Id rootId = rootIdOf(c, t);
      if (rootId == null)
        continue;
      Datetime e = t.End_Time__c;
      if (e != null) {
        Datetime cur = c.completionByRoot.get(rootId);
        if (cur == null || e > cur)
          c.completionByRoot.put(rootId, e);
        Decimal h = hours(t.Start_Time__c, e);
        Decimal prev = c.hoursByRoot.get(rootId);
        c.hoursByRoot.put(rootId, (prev == null ? 0 : prev) + h);
      }
    }
  }

  private static Id rootIdOf(Ctx c, Time_Report__c t) {
    if (t.Work_Order__c == null)
      return null;
    if (c.rootById.containsKey(t.Work_Order__c))
      return t.Work_Order__c;
    if (t.Work_Order__r != null && t.Work_Order__r.RootWorkOrderId != null)
      return t.Work_Order__r.RootWorkOrderId;
    return c.rootOfChild.get(t.Work_Order__c);
  }

  private static void loadAppointments(Ctx c) {
    Id terr = c.terr;
    Datetime low = c.windowStart().addDays(-c.pad);
    Datetime hiWindow = c.windowEnd();
    Datetime hiQueue = Datetime.newInstance(
      c.today.addDays(c.queueHorizon + 1),
      Time.newInstance(0, 0, 0, 0)
    );
    Datetime high = hiWindow > hiQueue ? hiWindow : hiQueue;
    List<String> dead = DEAD_SA_STATUS;
    for (ServiceAppointment sa : [
      SELECT
        Id,
        ParentRecordId,
        Status,
        SchedStartTime,
        SchedEndTime,
        Duration,
        DurationType
      FROM ServiceAppointment
      WHERE
        ServiceTerritoryId = :terr
        AND ParentRecordType = 'WorkOrder'
        AND SchedStartTime != NULL
        AND SchedEndTime >= :low
        AND SchedStartTime <= :high
        AND (Status = NULL
        OR Status NOT IN :dead)
      WITH SYSTEM_MODE
      ORDER BY SchedStartTime
      LIMIT 5000
    ]) {
      if (c.rootFor(sa.ParentRecordId) != null)
        c.sas.add(sa);
    }
    if (c.sas.isEmpty())
      return;
    Set<Id> saIds = new Map<Id, ServiceAppointment>(c.sas).keySet();
    for (
      AssignedResource ar : (List<AssignedResource>) Database.query(
        'SELECT ServiceAppointmentId, ServiceResourceId FROM AssignedResource WHERE ServiceAppointmentId IN :saIds',
        AccessLevel.SYSTEM_MODE
      )
    ) {
      List<Id> l = c.resourcesBySa.get(ar.ServiceAppointmentId);
      if (l == null) {
        l = new List<Id>();
        c.resourcesBySa.put(ar.ServiceAppointmentId, l);
      }
      l.add(ar.ServiceResourceId);
    }
  }

  // ── Territory sections ─────────────────────────────────────────────────────

  private static Map<String, Object> buildFlow(Ctx c) {
    Integer backlog = 0;
    Integer queued = 0;
    Integer onFloor = 0;
    Integer done = 0;
    Map<Id, Datetime> nextSa = nextFutureSa(c);
    for (WorkOrder w : c.roots) {
      if (w.Status == 'New') {
        if (nextSa.containsKey(w.Id))
          queued++;
        else
          backlog++;
      } else if (
        w.Status == 'In Progress' ||
        w.Status == 'Partially Completed'
      ) {
        onFloor++;
      } else if (c.isDone(w)) {
        Datetime comp = c.completionOf(w.Id);
        if (comp != null && inWindow(c, comp.date()))
          done++;
      }
    }
    return new Map<String, Object>{
      'backlog' => backlog,
      'queued' => queued,
      'onFloor' => onFloor,
      'completed' => done
    };
  }

  private static List<Object> buildFloor(Ctx c) {
    List<Map<String, Object>> cards = new List<Map<String, Object>>();
    Datetime recent = c.nowDt.addDays(-2);
    Map<Id, Set<String>> crew = new Map<Id, Set<String>>();
    for (Time_Report__c t : c.reports) {
      if (
        t.Start_Time__c < recent &&
        t.End_Time__c != null &&
        t.End_Time__c < recent
      )
        continue;
      Id rid = rootIdOf(c, t);
      if (rid == null || String.isBlank(t.Resource_Name__c))
        continue;
      if (!crew.containsKey(rid))
        crew.put(rid, new Set<String>());
      crew.get(rid).add(t.Resource_Name__c);
    }
    for (WorkOrder w : c.roots) {
      if (w.Status != 'In Progress' && w.Status != 'Partially Completed')
        continue;
      List<WorkOrder> kids = c.kidsByRoot.get(w.Id);
      Integer total = kids == null ? 0 : kids.size();
      Integer finished = 0;
      if (kids != null)
        for (WorkOrder k : kids)
          if (DONE_STATUS.contains(k.Status))
            finished++;
      Decimal floorDays = w.Work_Start__c == null
        ? null
        : Decimal.valueOf(c.nowDt.getTime() - w.Work_Start__c.getTime()) /
          MS_DAY;
      Map<String, Object> card = new Map<String, Object>{
        'id' => w.Id,
        'number' => w.WorkOrderNumber,
        'asset' => w.Asset?.Name,
        'status' => w.Status,
        'floorDays' => floorDays == null ? null : floorDays.setScale(1),
        'overTarget' => floorDays != null &&
        floorDays > c.targetFloorDays,
        'children' => total,
        'childrenDone' => finished,
        'progressPct' => total == 0 ? 0 : Math.round(100.0 * finished / total),
        'crew' => crew.containsKey(w.Id)
          ? new List<String>(crew.get(w.Id))
          : new List<String>()
      };
      cards.add(card);
    }
    cards.sort(new FloorDaysSorter());
    return cards;
  }

  /** Technicians (rows) x days in the window, booked hours vs capacity. */
  private static Map<String, Object> buildBayBoard(Ctx c) {
    List<Date> days = new List<Date>();
    Integer span = Math.min(c.fromDate.daysBetween(c.toDate), 30);
    for (Integer i = 0; i <= span; i++)
      days.add(c.fromDate.addDays(i));
    Map<String, Decimal> booked = new Map<String, Decimal>();
    // Per technician-day: workpack (root WO) + asset the booked hours belong to.
    Map<String, Map<Id, Map<String, Object>>> itemsByKey = new Map<String, Map<Id, Map<String, Object>>>();
    for (ServiceAppointment sa : c.sas) {
      Date d = sa.SchedStartTime.date();
      List<Id> res = c.resourcesBySa.get(sa.Id);
      if (res == null)
        continue;
      Decimal h = saHours(sa);
      Id rootId = c.rootFor(sa.ParentRecordId);
      WorkOrder rootWo = rootId == null ? null : c.rootById.get(rootId);
      for (Id r : res) {
        String key = r + '|' + d;
        Decimal prev = booked.get(key);
        booked.put(key, (prev == null ? 0 : prev) + h);
        if (rootWo == null)
          continue;
        Map<Id, Map<String, Object>> perRoot = itemsByKey.get(key);
        if (perRoot == null) {
          perRoot = new Map<Id, Map<String, Object>>();
          itemsByKey.put(key, perRoot);
        }
        Map<String, Object> item = perRoot.get(rootWo.Id);
        if (item == null) {
          item = new Map<String, Object>{
            'id' => rootWo.Id,
            'number' => rootWo.WorkOrderNumber,
            'asset' => rootWo.Asset?.Name,
            'hours' => 0.0
          };
          perRoot.put(rootWo.Id, item);
        }
        item.put('hours', ((Decimal) item.get('hours')) + h);
      }
    }
    List<Object> rows = new List<Object>();
    for (Id r : c.techNames.keySet()) {
      List<Object> cells = new List<Object>();
      for (Date d : days) {
        Decimal cap = c.capacityHours(d);
        Decimal b = booked.get(r + '|' + d);
        b = b == null ? 0 : b;
        String state = b == 0 ? 'free' : (cap > 0 && b > cap ? 'over' : 'busy');
        Map<Id, Map<String, Object>> perRoot = itemsByKey.get(r + '|' + d);
        List<Object> items = new List<Object>();
        if (perRoot != null)
          for (Map<String, Object> it : perRoot.values())
            items.add(it);
        cells.add(
          new Map<String, Object>{
            'date' => String.valueOf(d),
            'booked' => b.setScale(1),
            'capacity' => cap.setScale(1),
            'state' => state,
            'items' => items
          }
        );
      }
      rows.add(
        new Map<String, Object>{
          'id' => r,
          'name' => c.techNames.get(r),
          'cells' => cells
        }
      );
    }
    return new Map<String, Object>{
      'rowKind' => 'technician',
      'days' => days.size(),
      'rows' => rows
    };
  }

  private static Map<String, Object> buildQueue(Ctx c) {
    Map<Id, Datetime> nextSa = nextFutureSa(c);
    Map<Date, Decimal> bookedByDay = new Map<Date, Decimal>();
    for (ServiceAppointment sa : c.sas) {
      if (sa.SchedStartTime < c.nowDt)
        continue;
      WorkOrder root = c.rootById.get(c.rootFor(sa.ParentRecordId));
      if (root == null || c.isDone(root))
        continue;
      Date d = sa.SchedStartTime.date();
      Decimal prev = bookedByDay.get(d);
      bookedByDay.put(d, (prev == null ? 0 : prev) + saHours(sa));
    }
    Integer techCount = c.techNames.size();
    List<Object> perDay = new List<Object>();
    for (Integer i = 0; i < c.queueHorizon; i++) {
      Date d = c.today.addDays(i);
      Decimal b = bookedByDay.get(d);
      perDay.add(
        new Map<String, Object>{
          'date' => String.valueOf(d),
          'booked' => (b == null ? 0 : b).setScale(1),
          'capacity' => (c.capacityHours(d) * techCount).setScale(1)
        }
      );
    }
    List<Object> next = new List<Object>();
    List<Map<String, Object>> queued = new List<Map<String, Object>>();
    for (WorkOrder w : c.roots) {
      if (w.Status == 'New' && nextSa.containsKey(w.Id)) {
        queued.add(
          new Map<String, Object>{
            'id' => w.Id,
            'number' => w.WorkOrderNumber,
            'asset' => w.Asset?.Name,
            'start' => nextSa.get(w.Id).getTime(),
            'estHours' => w.Est_Labour_Hours__c
          }
        );
      }
    }
    queued.sort(new StartSorter());
    for (Integer i = 0; i < Math.min(queued.size(), 10); i++)
      next.add(queued[i]);
    return new Map<String, Object>{ 'days' => perDay, 'next' => next };
  }

  private static List<Object> buildLeftovers(Ctx c) {
    Datetime low = c.windowStart().addDays(-c.pad);
    Datetime high = c.windowEnd().addDays(c.pad);
    Map<Id, Datetime> oldestEnd = new Map<Id, Datetime>();
    for (ServiceAppointment sa : c.sas) {
      if (
        sa.SchedEndTime >= c.nowDt ||
        sa.SchedEndTime < low ||
        sa.SchedEndTime > high
      )
        continue;
      Id rid = c.rootFor(sa.ParentRecordId);
      WorkOrder root = c.rootById.get(rid);
      if (root == null || c.isDone(root))
        continue;
      Datetime cur = oldestEnd.get(rid);
      if (cur == null || sa.SchedEndTime < cur)
        oldestEnd.put(rid, sa.SchedEndTime);
    }
    List<Map<String, Object>> rows = new List<Map<String, Object>>();
    for (Id rid : oldestEnd.keySet()) {
      WorkOrder w = c.rootById.get(rid);
      List<WorkOrder> kids = c.kidsByRoot.get(rid);
      Integer open = 0;
      if (kids != null)
        for (WorkOrder k : kids)
          if (!DONE_STATUS.contains(k.Status))
            open++;
      rows.add(
        new Map<String, Object>{
          'id' => rid,
          'number' => w.WorkOrderNumber,
          'asset' => w.Asset?.Name,
          'status' => w.Status,
          'ended' => oldestEnd.get(rid).getTime(),
          'daysLate' => (Decimal.valueOf(
              c.nowDt.getTime() - oldestEnd.get(rid).getTime()
            ) / MS_DAY)
            .setScale(1),
          'openChildren' => open
        }
      );
    }
    rows.sort(new EndedSorter());
    List<Object> out = new List<Object>();
    for (Integer i = 0; i < Math.min(rows.size(), 50); i++)
      out.add(rows[i]);
    return out;
  }

  private static Map<String, Object> buildWeekly(Ctx c) {
    Date firstWeek = c.today.toStartOfWeek().addDays(-7 * (WEEKS - 1));
    Map<Date, Integer> count = new Map<Date, Integer>();
    Map<Date, List<Decimal>> floor = new Map<Date, List<Decimal>>();
    for (WorkOrder w : c.roots) {
      if (!c.isDone(w))
        continue;
      Datetime comp = c.completionOf(w.Id);
      if (comp == null)
        continue;
      Date wk = comp.date().toStartOfWeek();
      if (wk < firstWeek)
        continue;
      count.put(wk, (count.containsKey(wk) ? count.get(wk) : 0) + 1);
      if (w.Work_Start__c != null) {
        if (!floor.containsKey(wk))
          floor.put(wk, new List<Decimal>());
        floor.get(wk)
          .add(
            Decimal.valueOf(comp.getTime() - w.Work_Start__c.getTime()) / MS_DAY
          );
      }
    }
    Map<Date, Integer> findings = new Map<Date, Integer>();
    Map<Date, Integer> measured = new Map<Date, Integer>();
    for (Measure_Point__c m : measures(c)) {
      Date wk = m.CreatedDate.date().toStartOfWeek();
      if (wk < firstWeek)
        continue;
      measured.put(wk, (measured.containsKey(wk) ? measured.get(wk) : 0) + 1);
      if (isFinding(m.Measure_Type__c))
        findings.put(wk, (findings.containsKey(wk) ? findings.get(wk) : 0) + 1);
    }
    List<Object> series = new List<Object>();
    for (Integer i = 0; i < WEEKS; i++) {
      Date wk = firstWeek.addDays(7 * i);
      Integer total = measured.containsKey(wk) ? measured.get(wk) : 0;
      Integer fnd = findings.containsKey(wk) ? findings.get(wk) : 0;
      Decimal med = floor.containsKey(wk) ? median(floor.get(wk)) : null;
      series.add(
        new Map<String, Object>{
          'week' => String.valueOf(wk),
          'completed' => count.containsKey(wk) ? count.get(wk) : 0,
          'medianFloorDays' => med == null ? null : med.setScale(1),
          'findingsPct' => total == 0 ? null : Math.round(100.0 * fnd / total)
        }
      );
    }
    return new Map<String, Object>{ 'weeks' => series };
  }

  private static Map<String, Object> buildQuality(Ctx c) {
    Integer total = 0;
    Integer attention = 0;
    Integer scrap = 0;
    Map<String, Integer> byComponent = new Map<String, Integer>();
    for (Measure_Point__c m : measures(c)) {
      total++;
      if (m.Measure_Type__c == 'Attention Required')
        attention++;
      if (m.Measure_Type__c == 'Scrap')
        scrap++;
      if (
        isFinding(m.Measure_Type__c) && !String.isBlank(m.Component_Name__c)
      ) {
        byComponent.put(
          m.Component_Name__c,
          (byComponent.containsKey(m.Component_Name__c)
            ? byComponent.get(m.Component_Name__c)
            : 0) + 1
        );
      }
    }
    return new Map<String, Object>{
      'total' => total,
      'attention' => attention,
      'scrap' => scrap,
      'findingsPct' => total == 0
        ? 0
        : Math.round(100.0 * (attention + scrap) / total),
      'topComponents' => topN(byComponent, 5)
    };
  }

  private static Map<String, Object> buildPlanVsActual(Ctx c) {
    Date firstWeek = c.today.toStartOfWeek().addDays(-7 * (WEEKS - 1));
    Map<String, Decimal> est = new Map<String, Decimal>();
    Map<String, Decimal> act = new Map<String, Decimal>();
    for (WorkOrder w : c.roots) {
      if (!c.isDone(w))
        continue;
      Datetime comp = c.completionOf(w.Id);
      if (comp == null || comp.date() < firstWeek)
        continue;
      String wt = w.WorkType?.Name ?? 'Unspecified';
      Decimal e = est.get(wt);
      est.put(wt, (e == null ? 0 : e) + (w.Est_Labour_Hours__c ?? 0));
      Decimal a = act.get(wt);
      Decimal h = c.hoursByRoot.get(w.Id);
      act.put(wt, (a == null ? 0 : a) + (h == null ? 0 : h));
    }
    List<Object> rows = new List<Object>();
    for (String wt : est.keySet()) {
      rows.add(
        new Map<String, Object>{
          'workType' => wt,
          'estimated' => est.get(wt).setScale(1),
          'actual' => act.get(wt).setScale(1)
        }
      );
    }
    return new Map<String, Object>{ 'rows' => rows };
  }

  private static List<Object> buildDelays(Ctx c) {
    Map<String, Integer> counts = new Map<String, Integer>();
    for (WorkOrder w : c.roots) {
      if (!c.isDone(w))
        addDelay(counts, w.Work_Delay_Codes__c);
    }
    for (List<WorkOrder> kids : c.kidsByRoot.values())
      for (WorkOrder k : kids)
        if (!DONE_STATUS.contains(k.Status))
          addDelay(counts, k.Work_Delay_Codes__c);
    return topN(counts, 8);
  }

  private static List<Object> buildPartsBlockers(Ctx c) {
    Map<Id, Id> rootOfWo = new Map<Id, Id>();
    Map<Id, WorkOrder> woById = new Map<Id, WorkOrder>();
    Set<Id> wanted = new Set<Id>();
    Map<Id, Datetime> nextSa = nextFutureSa(c);
    for (WorkOrder w : c.roots) {
      Boolean active =
        w.Status == 'In Progress' ||
        w.Status == 'Partially Completed' ||
        (w.Status == 'New' && nextSa.containsKey(w.Id));
      if (!active || wanted.size() >= 40)
        continue;
      wanted.add(w.Id);
      rootOfWo.put(w.Id, w.Id);
      woById.put(w.Id, w);
      List<WorkOrder> kids = c.kidsByRoot.get(w.Id);
      if (kids != null)
        for (WorkOrder k : kids) {
          rootOfWo.put(k.Id, w.Id);
          woById.put(k.Id, k);
        }
    }
    if (rootOfWo.isEmpty())
      return new List<Object>();
    Set<Id> woIds = rootOfWo.keySet();
    Set<Id> lookupIds = new Set<Id>(woIds);
    for (WorkOrder w : woById.values())
      if (w.WorkTypeId != null)
        lookupIds.add(w.WorkTypeId);
    Map<Id, List<ProductRequired>> reqByParent = new Map<Id, List<ProductRequired>>();
    for (
      ProductRequired pr : (List<ProductRequired>) Database.query(
        'SELECT ParentRecordId, Product2Id, Product2.Name, QuantityRequired FROM ProductRequired WHERE ParentRecordId IN :lookupIds',
        AccessLevel.SYSTEM_MODE
      )
    ) {
      if (!reqByParent.containsKey(pr.ParentRecordId))
        reqByParent.put(pr.ParentRecordId, new List<ProductRequired>());
      reqByParent.get(pr.ParentRecordId).add(pr);
    }
    // required qty per root per product (WO parts win, else WorkType parts)
    Map<Id, Map<Id, Decimal>> reqQty = new Map<Id, Map<Id, Decimal>>();
    Map<Id, String> productName = new Map<Id, String>();
    for (Id woId : woById.keySet()) {
      WorkOrder w = woById.get(woId);
      List<ProductRequired> src = reqByParent.get(woId);
      if (src == null && w.WorkTypeId != null)
        src = reqByParent.get(w.WorkTypeId);
      if (src == null)
        continue;
      Id rid = rootOfWo.get(woId);
      if (!reqQty.containsKey(rid))
        reqQty.put(rid, new Map<Id, Decimal>());
      for (ProductRequired pr : src) {
        if (pr.Product2Id == null)
          continue;
        productName.put(pr.Product2Id, pr.Product2?.Name);
        Decimal prev = reqQty.get(rid).get(pr.Product2Id);
        reqQty.get(rid)
          .put(
            pr.Product2Id,
            (prev == null ? 0 : prev) + (pr.QuantityRequired ?? 0)
          );
      }
    }
    Map<Id, Map<Id, Decimal>> usedQty = new Map<Id, Map<Id, Decimal>>();
    for (
      ProductConsumed pc : (List<ProductConsumed>) Database.query(
        'SELECT WorkOrderId, Product2Id, QuantityConsumed FROM ProductConsumed WHERE WorkOrderId IN :woIds',
        AccessLevel.SYSTEM_MODE
      )
    ) {
      Id rid = rootOfWo.get(pc.WorkOrderId);
      if (rid == null || pc.Product2Id == null)
        continue;
      if (!usedQty.containsKey(rid))
        usedQty.put(rid, new Map<Id, Decimal>());
      Decimal prev = usedQty.get(rid).get(pc.Product2Id);
      usedQty.get(rid)
        .put(
          pc.Product2Id,
          (prev == null ? 0 : prev) + (pc.QuantityConsumed ?? 0)
        );
    }
    List<Map<String, Object>> rows = new List<Map<String, Object>>();
    for (Id rid : reqQty.keySet()) {
      List<String> missing = new List<String>();
      for (Id pid : reqQty.get(rid).keySet()) {
        Decimal used = usedQty.containsKey(rid)
          ? usedQty.get(rid).get(pid)
          : null;
        if ((used == null ? 0 : used) < reqQty.get(rid).get(pid))
          missing.add(productName.get(pid));
      }
      if (missing.isEmpty())
        continue;
      WorkOrder w = c.rootById.get(rid);
      rows.add(
        new Map<String, Object>{
          'id' => rid,
          'number' => w.WorkOrderNumber,
          'asset' => w.Asset?.Name,
          'status' => w.Status,
          'missingCount' => missing.size(),
          'missing' => firstN(missing, 3)
        }
      );
    }
    rows.sort(new MissingSorter());
    List<Object> out = new List<Object>();
    for (Integer i = 0; i < Math.min(rows.size(), 8); i++)
      out.add(rows[i]);
    return out;
  }

  private static List<Object> buildRepeatVisits(Ctx c) {
    Map<Id, Datetime> nextSa = nextFutureSa(c);
    Map<Id, List<WorkOrder>> byAsset = new Map<Id, List<WorkOrder>>();
    for (WorkOrder w : c.roots) {
      if (w.AssetId == null)
        continue;
      if (!byAsset.containsKey(w.AssetId))
        byAsset.put(w.AssetId, new List<WorkOrder>());
      byAsset.get(w.AssetId).add(w);
    }
    Date firstWeek = c.today.toStartOfWeek().addDays(-7 * (WEEKS - 1));
    List<Object> out = new List<Object>();
    for (List<WorkOrder> assetRoots : byAsset.values()) {
      if (assetRoots.size() < 2)
        continue;
      for (WorkOrder a : assetRoots) {
        Datetime comp = c.isDone(a) ? c.completionOf(a.Id) : null;
        if (comp == null || comp.date() < firstWeek)
          continue;
        for (WorkOrder b : assetRoots) {
          if (b.Id == a.Id)
            continue;
          Datetime start = b.Work_Start__c != null
            ? b.Work_Start__c
            : nextSa.get(b.Id);
          if (start == null || start <= comp)
            continue;
          Decimal gap =
            Decimal.valueOf(start.getTime() - comp.getTime()) / MS_DAY;
          if (gap <= REPEAT_DAYS) {
            out.add(
              new Map<String, Object>{
                'asset' => a.Asset?.Name,
                'completed' => a.WorkOrderNumber,
                'returned' => b.WorkOrderNumber,
                'gapDays' => gap.setScale(1)
              }
            );
          }
        }
      }
    }
    return out;
  }

  // ── Me ─────────────────────────────────────────────────────────────────────

  private static Map<String, Object> buildMe(Ctx c) {
    Datetime ws = c.windowStart();
    Datetime we = c.windowEnd();
    Decimal clocked = 0;
    Map<Id, Decimal> inWindowByRoot = new Map<Id, Decimal>();
    Map<String, Decimal> inWindowByType = new Map<String, Decimal>();
    Map<Id, Decimal> myByRoot = new Map<Id, Decimal>();
    Map<Date, Decimal> byDay = new Map<Date, Decimal>();
    Map<Date, Decimal> myByWeekEst = new Map<Date, Decimal>();
    Map<Date, Decimal> myByWeekHrs = new Map<Date, Decimal>();
    Map<String, Object> live = null;
    Date weekStart = c.today.toStartOfWeek();
    Set<Id> touched30 = new Set<Id>();
    Datetime since30 = c.nowDt.addDays(-30);
    for (Time_Report__c t : c.reports) {
      Id rid = rootIdOf(c, t);
      if (rid == null)
        continue;
      if (t.End_Time__c == null) {
        WorkOrder lw = c.rootById.get(rid);
        live = new Map<String, Object>{
          'rootId' => rid,
          'number' => lw?.WorkOrderNumber,
          'asset' => lw?.Asset?.Name,
          'startMs' => t.Start_Time__c.getTime()
        };
        touched30.add(rid);
        continue;
      }
      Decimal h = hours(t.Start_Time__c, t.End_Time__c);
      myByRoot.put(
        rid,
        (myByRoot.containsKey(rid) ? myByRoot.get(rid) : 0) + h
      );
      if (t.Start_Time__c >= since30)
        touched30.add(rid);
      Date d = t.Start_Time__c.date();
      if (d >= weekStart && d < weekStart.addDays(7))
        byDay.put(d, (byDay.containsKey(d) ? byDay.get(d) : 0) + h);
      if (t.Start_Time__c >= ws && t.Start_Time__c < we) {
        clocked += h;
        String typeName = t.Work_Order__r?.WorkType?.Name;
        if (String.isBlank(typeName))
          typeName = 'No work type';
        inWindowByType.put(
          typeName,
          (inWindowByType.containsKey(typeName)
            ? inWindowByType.get(typeName)
            : 0) + h
        );
        inWindowByRoot.put(
          rid,
          (inWindowByRoot.containsKey(rid) ? inWindowByRoot.get(rid) : 0) + h
        );
      }
    }
    // efficiency: my share of estimated hours of completed workpacks / my clocked hours on them
    Date firstWeek = c.today.toStartOfWeek().addDays(-7 * (WEEKS - 1));
    Decimal effEst = 0;
    Decimal effAct = 0;
    Integer completedInWindow = 0;
    for (Id rid : myByRoot.keySet()) {
      WorkOrder w = c.rootById.get(rid);
      if (w == null || !c.isDone(w))
        continue;
      Datetime comp = c.completionOf(rid);
      if (comp == null)
        continue;
      Decimal total = c.hoursByRoot.get(rid);
      Decimal mine = myByRoot.get(rid);
      Decimal share = (total == null || total == 0) ? 1 : mine / total;
      Decimal est = (w.Est_Labour_Hours__c ?? 0) * share;
      Date wk = comp.date().toStartOfWeek();
      if (wk >= firstWeek) {
        myByWeekEst.put(
          wk,
          (myByWeekEst.containsKey(wk) ? myByWeekEst.get(wk) : 0) + est
        );
        myByWeekHrs.put(
          wk,
          (myByWeekHrs.containsKey(wk) ? myByWeekHrs.get(wk) : 0) + mine
        );
      }
      if (inWindow(c, comp.date())) {
        completedInWindow++;
        effEst += est;
        effAct += mine;
      }
    }
    List<Object> spark = new List<Object>();
    for (Integer i = 0; i < WEEKS; i++) {
      Date wk = firstWeek.addDays(7 * i);
      Decimal e = myByWeekEst.get(wk);
      Decimal a = myByWeekHrs.get(wk);
      spark.add(
        new Map<String, Object>{
          'week' => String.valueOf(wk),
          'efficiency' => (a == null ||
            a == 0)
            ? null
            : (100 * (e == null ? 0 : e) / a).setScale(0)
        }
      );
    }
    // available hours: operating hours for the window days up to today, one person
    Decimal available = 0;
    Integer span = c.fromDate.daysBetween(c.toDate);
    for (Integer i = 0; i <= span; i++) {
      Date d = c.fromDate.addDays(i);
      if (d <= c.today)
        available += c.capacityHours(d);
    }
    List<Object> week = new List<Object>();
    for (Integer i = 0; i < 7; i++) {
      Date d = weekStart.addDays(i);
      Decimal h = byDay.get(d);
      week.add(
        new Map<String, Object>{
          'date' => String.valueOf(d),
          'hours' => (h == null ? 0 : h).setScale(1),
          'capacity' => c.capacityHours(d).setScale(1)
        }
      );
    }
    // my workpacks (clocked in the window) + open items
    List<Object> mine = new List<Object>();
    for (Id rid : inWindowByRoot.keySet()) {
      WorkOrder w = c.rootById.get(rid);
      if (w == null)
        continue;
      mine.add(
        new Map<String, Object>{
          'id' => rid,
          'number' => w.WorkOrderNumber,
          'asset' => w.Asset?.Name,
          'workType' => w.WorkType?.Name,
          'status' => w.Status,
          'hours' => inWindowByRoot.get(rid).setScale(1),
          'estHours' => w.Est_Labour_Hours__c
        }
      );
    }
    // my clocked hours by the work type of the work order the time was booked on
    List<Object> byType = new List<Object>();
    for (String tn : inWindowByType.keySet())
      byType.add(
        new Map<String, Object>{
          'name' => tn,
          'hours' => inWindowByType.get(tn).setScale(1)
        }
      );
    Map<Id, Datetime> lateEnd = new Map<Id, Datetime>();
    for (ServiceAppointment sa : c.sas) {
      if (sa.SchedEndTime >= c.nowDt)
        continue;
      Id rid = c.rootFor(sa.ParentRecordId);
      if (rid == null)
        continue;
      Datetime cur = lateEnd.get(rid);
      if (cur == null || sa.SchedEndTime < cur)
        lateEnd.put(rid, sa.SchedEndTime);
    }
    List<Object> open = new List<Object>();
    for (Id rid : touched30) {
      WorkOrder w = c.rootById.get(rid);
      if (w == null || c.isDone(w))
        continue;
      Boolean active =
        w.Status == 'In Progress' ||
        w.Status == 'Partially Completed';
      Boolean late = lateEnd.containsKey(rid);
      if (!active && !late)
        continue;
      open.add(
        new Map<String, Object>{
          'id' => rid,
          'number' => w.WorkOrderNumber,
          'asset' => w.Asset?.Name,
          'status' => w.Status,
          'reason' => late ? 'Left over' : 'In progress',
          'daysLate' => late
            ? (Decimal.valueOf(c.nowDt.getTime() - lateEnd.get(rid).getTime()) /
                MS_DAY)
                .setScale(1)
            : null
        }
      );
    }
    Map<String, Object> counts = buildMyCounts(c, touched30, open, ws);
    counts.put('workpacks', inWindowByRoot.size());
    counts.put('completed', completedInWindow);
    counts.put('openItems', open.size());
    counts.put('clockedHours', clocked.setScale(1));
    return new Map<String, Object>{
      'counts' => counts,
      'kpis' => buildMyKpis(c),
      'utilisation' => new Map<String, Object>{
        'clocked' => clocked.setScale(1),
        'available' => available.setScale(1),
        'pct' => available == 0 ? null : Math.round(100 * clocked / available)
      },
      'liveClock' => live,
      'efficiency' => new Map<String, Object>{
        'pct' => effAct == 0 ? null : (100 * effEst / effAct).setScale(0),
        'weeks' => spark
      },
      'week' => week,
      'myWorkpacks' => mine,
      'timeByType' => byType,
      'openItems' => open
    };
  }

  /**
   * My-view count strip. All roots are my own: assigned = open roots with a
   * booked appointment assigned to me; in progress = assigned or clocked-by-me
   * (last 30 d) roots in In Progress / Partially Completed; late = such roots
   * whose appointment ended before now; carried over = roots I clocked on before
   * the window start that are still In Progress / Partially Completed; queued =
   * assigned New roots whose appointment starts within the queue horizon.
   */
  private static Map<String, Object> buildMyCounts(
    Ctx c,
    Set<Id> touched30,
    List<Object> open,
    Datetime ws
  ) {
    Set<Id> assigned = new Set<Id>();
    Set<Id> late = new Set<Id>();
    Set<Id> queued = new Set<Id>();
    Datetime horizon = c.nowDt.addDays(c.queueHorizon);
    for (ServiceAppointment sa : c.sas) {
      List<Id> rs = c.resourcesBySa.get(sa.Id);
      if (rs == null || !rs.contains(c.me))
        continue;
      Id rid = c.rootFor(sa.ParentRecordId);
      WorkOrder w = rid == null ? null : c.rootById.get(rid);
      if (w == null || c.isDone(w))
        continue;
      assigned.add(rid);
      if (sa.SchedEndTime < c.nowDt)
        late.add(rid);
      if (
        w.Status == 'New' &&
        sa.SchedStartTime >= c.nowDt &&
        sa.SchedStartTime < horizon
      )
        queued.add(rid);
    }
    for (Object o : open) {
      Map<String, Object> m = (Map<String, Object>) o;
      if (m.get('daysLate') != null)
        late.add((Id) m.get('id'));
    }
    Set<Id> inProg = new Set<Id>();
    Set<Id> carried = new Set<Id>();
    Set<Id> pool = new Set<Id>(assigned);
    pool.addAll(touched30);
    for (Id rid : pool) {
      WorkOrder w = c.rootById.get(rid);
      if (w == null || c.isDone(w))
        continue;
      if (w.Status == 'In Progress' || w.Status == 'Partially Completed')
        inProg.add(rid);
    }
    for (Time_Report__c t : c.reports) {
      Id rid = rootIdOf(c, t);
      if (rid != null && inProg.contains(rid) && t.Start_Time__c < ws)
        carried.add(rid);
    }
    return new Map<String, Object>{
      'assigned' => assigned.size(),
      'inProgress' => inProg.size(),
      'late' => late.size(),
      'carried' => carried.size(),
      'queued' => queued.size(),
      'queueDays' => c.queueHorizon
    };
  }

  private class Tally {
    Integer cur = 0;
    Integer prev = 0;
    Integer attention = 0;
    Integer scrap = 0;
    List<Integer> spark = new List<Integer>{ 0, 0, 0, 0, 0, 0, 0 };
  }

  private static void tally(Ctx c, Tally t, Datetime ts, String measureType) {
    Datetime ws = c.windowStart();
    Datetime we = c.windowEnd();
    Datetime pws = Datetime.newInstance(
      ws.getTime() - (we.getTime() - ws.getTime())
    );
    if (ts >= ws && ts < we) {
      t.cur++;
      if (measureType == 'Attention Required')
        t.attention++;
      if (measureType == 'Scrap')
        t.scrap++;
    } else if (ts >= pws && ts < ws) {
      t.prev++;
    }
    Integer d = ts.date().daysBetween(c.today);
    if (d >= 0 && d <= 6)
      t.spark[6 - d]++;
  }

  /**
   * My output KPIs, exact match on Recorded_By__c (stamped from the session worker):
   * measures I last saved (time = Update_Date__c, else CreatedDate) and steps I
   * completed (time = LastModifiedDate). Work orders completed still use the
   * workpacks I clocked into. Findings = Measure_Type__c Attention Required or Scrap.
   * delta = this window minus the previous window of equal length.
   */
  private static List<Object> buildMyKpis(Ctx c) {
    Map<Id, List<Time_Report__c>> byRoot = new Map<Id, List<Time_Report__c>>();
    for (Time_Report__c t : c.reports) {
      Id rid = rootIdOf(c, t);
      if (rid == null)
        continue;
      if (!byRoot.containsKey(rid))
        byRoot.put(rid, new List<Time_Report__c>());
      byRoot.get(rid).add(t);
    }
    Tally meas = new Tally();
    Tally find = new Tally();
    Tally steps = new Tally();
    Tally wos = new Tally();
    Datetime ws = c.windowStart();
    Datetime we = c.windowEnd();
    Datetime since = Datetime.newInstance(
      ws.getTime() - (we.getTime() - ws.getTime())
    );
    Datetime week = c.nowDt.addDays(-7);
    if (week < since)
      since = week;
    for (Measure_Point__c m : measures(c)) {
      // PDF extraction creates the points; the kiosk worker records the outcome later.
      // Update_Date__c is stamped on every kiosk save, so it is the "recorded" time.
      if (c.me == null || m.Recorded_By__c != c.me)
        continue;
      Datetime rec = m.Update_Date__c != null
        ? m.Update_Date__c
        : m.CreatedDate;
      tally(c, meas, rec, m.Measure_Type__c);
      if (isFinding(m.Measure_Type__c))
        tally(c, find, rec, m.Measure_Type__c);
    }
    Set<Id> myRoots = byRoot.keySet();
    Id me = c.me;
    if (me != null) {
      for (
        WorkStep s : (List<WorkStep>) Database.query(
          'SELECT LastModifiedDate FROM WorkStep WHERE Status = \'Completed\' ' +
          'AND Recorded_By__c = :me AND LastModifiedDate >= :since LIMIT 10000',
          AccessLevel.SYSTEM_MODE
        )
      ) {
        tally(c, steps, s.LastModifiedDate, null);
      }
    }
    for (Id rid : myRoots) {
      WorkOrder w = c.rootById.get(rid);
      Datetime comp = c.completionOf(rid);
      if (w != null && c.isDone(w) && comp != null)
        tally(c, wos, comp, null);
    }
    return new List<Object>{
      kpi('measures', 'Measures recorded', meas, null),
      kpi('steps', 'Steps completed', steps, null),
      kpi('wos', 'Work orders completed', wos, null),
      kpi(
        'findings',
        'Findings raised',
        find,
        new Map<String, Object>{
          'attention' => find.attention,
          'scrap' => find.scrap
        }
      )
    };
  }

  private static Map<String, Object> kpi(
    String key,
    String label,
    Tally t,
    Map<String, Object> extra
  ) {
    Map<String, Object> m = new Map<String, Object>{
      'key' => key,
      'label' => label,
      'value' => t.cur,
      'prev' => t.prev,
      'spark' => t.spark
    };
    if (extra != null)
      m.putAll(extra);
    return m;
  }

  // ── Helpers ────────────────────────────────────────────────────────────────

  private static Map<String, String> requireSession(String token) {
    Map<String, String> s = KioskController.sessionInfo(token);
    if (s == null)
      throw new AuraHandledException('SESSION_EXPIRED');
    return s;
  }

  private static Id parseId(String raw) {
    if (String.isBlank(raw))
      return null;
    try {
      return Id.valueOf(raw);
    } catch (Exception e) {
      return null;
    }
  }

  private static Date parseDate(String raw, Date fallback) {
    if (String.isBlank(raw))
      return fallback;
    try {
      return Date.valueOf(raw.left(10));
    } catch (Exception e) {
      return fallback;
    }
  }

  private static Decimal num(Object o, Decimal fallback) {
    if (o == null)
      return fallback;
    try {
      return Decimal.valueOf(String.valueOf(o));
    } catch (Exception e) {
      return fallback;
    }
  }

  /** 0 = Sunday */
  private static Integer dow(Date d) {
    return Math.mod(Date.newInstance(1900, 1, 7).daysBetween(d), 7);
  }

  private static Decimal hours(Datetime a, Datetime b) {
    if (a == null || b == null || b <= a)
      return 0;
    return Decimal.valueOf(b.getTime() - a.getTime()) / MS_HOUR;
  }

  private static Decimal saHours(ServiceAppointment sa) {
    if (sa.SchedStartTime != null && sa.SchedEndTime != null)
      return hours(sa.SchedStartTime, sa.SchedEndTime);
    Decimal d = sa.Duration ?? 0;
    return sa.DurationType == 'Hours' ? d : d / 60;
  }

  private static Boolean inWindow(Ctx c, Date d) {
    return d >= c.fromDate && d <= c.toDate;
  }

  private static Boolean isFinding(String measureType) {
    return measureType == 'Attention Required' || measureType == 'Scrap';
  }

  private static Map<Id, Datetime> nextFutureSa(Ctx c) {
    Map<Id, Datetime> out = new Map<Id, Datetime>();
    for (ServiceAppointment sa : c.sas) {
      if (sa.SchedStartTime < c.nowDt)
        continue;
      Id rid = c.rootFor(sa.ParentRecordId);
      Datetime cur = out.get(rid);
      if (cur == null || sa.SchedStartTime < cur)
        out.put(rid, sa.SchedStartTime);
    }
    return out;
  }

  private static List<Measure_Point__c> measuresCache;

  private static List<Measure_Point__c> measures(Ctx c) {
    if (measuresCache == null) {
      Id terr = c.terr;
      measuresCache = [
        SELECT
          Measure_Type__c,
          Component_Name__c,
          CreatedDate,
          Update_Date__c,
          Recorded_By__c,
          Work_Order__c
        FROM Measure_Point__c
        WHERE Work_Order__r.ServiceTerritoryId = :terr
        WITH SYSTEM_MODE
        LIMIT 10000
      ];
    }
    return measuresCache;
  }

  private static void addDelay(Map<String, Integer> counts, String code) {
    if (String.isBlank(code))
      return;
    counts.put(code, (counts.containsKey(code) ? counts.get(code) : 0) + 1);
  }

  private static List<Object> topN(Map<String, Integer> counts, Integer n) {
    List<Map<String, Object>> rows = new List<Map<String, Object>>();
    for (String k : counts.keySet())
      rows.add(
        new Map<String, Object>{ 'label' => k, 'count' => counts.get(k) }
      );
    rows.sort(new CountSorter());
    List<Object> out = new List<Object>();
    for (Integer i = 0; i < Math.min(rows.size(), n); i++)
      out.add(rows[i]);
    return out;
  }

  private static List<String> firstN(List<String> src, Integer n) {
    List<String> out = new List<String>();
    for (Integer i = 0; i < Math.min(src.size(), n); i++)
      out.add(src[i]);
    return out;
  }

  private static Decimal median(List<Decimal> values) {
    values.sort();
    Integer n = values.size();
    if (n == 0)
      return null;
    return Math.mod(n, 2) == 1
      ? values[n / 2]
      : (values[n / 2 - 1] + values[n / 2]) / 2;
  }

  // ── Sorters (Apex cannot sort List<Map> without Comparator) ────────────────

  private static Integer cmp(Decimal a, Decimal b) {
    if (a == b)
      return 0;
    if (a == null)
      return 1;
    if (b == null)
      return -1;
    return a < b ? -1 : 1;
  }

  private static Decimal d(Object o) {
    return o == null ? null : Decimal.valueOf(String.valueOf(o));
  }

  private class FloorDaysSorter implements System.Comparator<Map<String, Object>> {
    public Integer compare(Map<String, Object> a, Map<String, Object> b) {
      return -cmp(d(a.get('floorDays')), d(b.get('floorDays')));
    }
  }

  private class StartSorter implements System.Comparator<Map<String, Object>> {
    public Integer compare(Map<String, Object> a, Map<String, Object> b) {
      return cmp(d(a.get('start')), d(b.get('start')));
    }
  }

  private class EndedSorter implements System.Comparator<Map<String, Object>> {
    public Integer compare(Map<String, Object> a, Map<String, Object> b) {
      return cmp(d(a.get('ended')), d(b.get('ended')));
    }
  }

  private class CountSorter implements System.Comparator<Map<String, Object>> {
    public Integer compare(Map<String, Object> a, Map<String, Object> b) {
      return -cmp(d(a.get('count')), d(b.get('count')));
    }
  }

  private class MissingSorter implements System.Comparator<Map<String, Object>> {
    public Integer compare(Map<String, Object> a, Map<String, Object> b) {
      return -cmp(d(a.get('missingCount')), d(b.get('missingCount')));
    }
  }
}
