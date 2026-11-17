/**
 * Tests for KioskDashboardController. SeeAllData=true for the same reason as
 * KioskControllerTest: a broken org Flow blocks ServiceTerritoryMember inserts, so
 * the tests run against live territory data and assert response structure.
 */
@IsTest(SeeAllData=true)
private class KioskDashboardControllerTest {
  private static String territoryId() {
    List<ServiceTerritoryMember> stm = [
      SELECT ServiceTerritoryId
      FROM ServiceTerritoryMember
      WHERE
        ServiceResource.RelatedRecordId = :UserInfo.getUserId()
        AND ServiceResource.IsActive = TRUE
      LIMIT 1
    ];
    if (!stm.isEmpty())
      return String.valueOf(stm[0].ServiceTerritoryId);
    // Supervisor may have no membership (validateEmployee does not check it):
    // fall back to a territory that actually has work orders.
    List<WorkOrder> wos = [
      SELECT ServiceTerritoryId
      FROM WorkOrder
      WHERE ServiceTerritoryId != NULL AND ParentWorkOrderId = NULL
      LIMIT 1
    ];
    return wos.isEmpty() ? null : String.valueOf(wos[0].ServiceTerritoryId);
  }

  /** Issues a real session token for the supervisor's own ServiceResource. */
  private static String token(String territoryId) {
    List<ServiceResource> sr = [
      SELECT Id
      FROM ServiceResource
      WHERE RelatedRecordId = :UserInfo.getUserId() AND IsActive = TRUE
      LIMIT 1
    ];
    if (sr.isEmpty())
      return null;
    List<String> parts = KioskController.hashPin('4321').split('\\|\\|');
    ServiceResource worker = sr[0];
    worker.PIN_Salt__c = parts[0];
    worker.PIN_Hash__c = parts[1];
    worker.PIN_Failed_Count__c = 0;
    worker.PIN_Locked_Until__c = null;
    update worker;
    KioskController.EmployeeSession s = KioskController.validateEmployee(
      territoryId,
      worker.Id,
      '4321'
    );
    return s.success ? s.token : null;
  }

  @IsTest
  static void shouldReturnTerritorySections_WhenSessionValid() {
    String terr = territoryId();
    if (terr == null)
      return;
    String tok = token(terr);
    if (tok == null)
      return;
    String today = String.valueOf(Date.today());

    Test.startTest();
    String raw = KioskDashboardController.getTerritoryDashboard(
      tok,
      today,
      today
    );
    Test.stopTest();

    Map<String, Object> out = (Map<String, Object>) JSON.deserializeUntyped(
      raw
    );
    for (
      String key : new List<String>{
        'flow',
        'floor',
        'bayBoard',
        'queue',
        'leftovers',
        'weekly',
        'quality',
        'planVsActual',
        'delays',
        'partsBlockers',
        'repeatVisits'
      }
    ) {
      Assert.isTrue(
        out.containsKey(key),
        'Territory JSON should contain ' + key
      );
    }
    Map<String, Object> weekly = (Map<String, Object>) out.get('weekly');
    Assert.areEqual(
      8,
      ((List<Object>) weekly.get('weeks')).size(),
      '8 weekly points'
    );
    Map<String, Object> queue = (Map<String, Object>) out.get('queue');
    Assert.isFalse(
      ((List<Object>) queue.get('days')).isEmpty(),
      'Queue has day buckets'
    );
    Map<String, Object> bay = (Map<String, Object>) out.get('bayBoard');
    for (Object rowObj : (List<Object>) bay.get('rows')) {
      for (
        Object cellObj : (List<Object>) ((Map<String, Object>) rowObj)
          .get('cells')
      ) {
        Map<String, Object> cell = (Map<String, Object>) cellObj;
        Assert.isTrue(
          cell.containsKey('items'),
          'Bay cell carries booked WO/asset items'
        );
        if (Decimal.valueOf(String.valueOf(cell.get('booked'))) > 0) {
          Assert.isFalse(
            ((List<Object>) cell.get('items')).isEmpty(),
            'Booked cell lists its workpack + asset'
          );
        }
      }
    }
  }

  @IsTest
  static void shouldReturnMonthWindow_WhenRangeSpansMonth() {
    String terr = territoryId();
    if (terr == null)
      return;
    String tok = token(terr);
    if (tok == null)
      return;

    Test.startTest();
    String raw = KioskDashboardController.getTerritoryDashboard(
      tok,
      String.valueOf(Date.today().addDays(-29)),
      String.valueOf(Date.today())
    );
    Test.stopTest();

    Map<String, Object> out = (Map<String, Object>) JSON.deserializeUntyped(
      raw
    );
    Map<String, Object> cfg = (Map<String, Object>) out.get('config');
    Assert.areEqual(
      30,
      Integer.valueOf(cfg.get('leftoverPadDays')),
      'Month pads leftovers by 30 days'
    );
  }

  @IsTest
  static void shouldReturnMeSections_WhenSessionValid() {
    String terr = territoryId();
    if (terr == null)
      return;
    String tok = token(terr);
    if (tok == null)
      return;
    String today = String.valueOf(Date.today());

    Test.startTest();
    String raw = KioskDashboardController.getMyDashboard(tok, today, today);
    Test.stopTest();

    Map<String, Object> out = (Map<String, Object>) JSON.deserializeUntyped(
      raw
    );
    for (
      String key : new List<String>{
        'counts',
        'utilisation',
        'efficiency',
        'week',
        'myWorkpacks',
        'openItems'
      }
    ) {
      Assert.isTrue(out.containsKey(key), 'Me JSON should contain ' + key);
    }
    Assert.areEqual(
      7,
      ((List<Object>) out.get('week')).size(),
      'Week strip has 7 days'
    );
  }

  @IsTest
  static void shouldKeepOriginalIssueTime_WhenRefreshingSession() {
    String terr = territoryId();
    if (terr == null)
      return;
    String tok = token(terr);
    if (tok == null)
      return;

    Test.startTest();
    KioskController.EmployeeSession r = KioskController.refreshSession(tok);
    Test.stopTest();

    Assert.isTrue(r.success, 'Valid token refreshes');
    Assert.isTrue(
      KioskController.isValidSession(r.token),
      'Refreshed token validates'
    );
    // payload = workerId|territoryId|expiryMs|issuedAtMs|sig; issuedAtMs must not move
    List<String> before = EncodingUtil.base64Decode(tok)
      .toString()
      .split('\\|');
    List<String> after = EncodingUtil.base64Decode(r.token)
      .toString()
      .split('\\|');
    Assert.areEqual(
      before[3],
      after[3],
      'Original issue time kept so the 8h cap holds'
    );
    Assert.isFalse(
      KioskController.refreshSession('badtoken').success,
      'Bad token not refreshed'
    );
  }

  @IsTest
  static void shouldThrowSessionExpired_WhenTokenInvalidForTerritory() {
    try {
      KioskDashboardController.getTerritoryDashboard('badtoken', null, null);
      Assert.fail('Expected AuraHandledException');
    } catch (AuraHandledException e) {
      Assert.isNotNull(e, 'Bad token rejected');
    }
  }

  @IsTest
  static void shouldThrowSessionExpired_WhenTokenInvalidForMe() {
    try {
      KioskDashboardController.getMyDashboard('badtoken', null, null);
      Assert.fail('Expected AuraHandledException');
    } catch (AuraHandledException e) {
      Assert.isNotNull(e, 'Bad token rejected');
    }
  }

  /** An existing raised task (WO inserts are blocked in SeeAllData tests by an org flow). */
  private static WorkOrder raisedTask() {
    List<WorkOrder> rows = [
      SELECT
        Id,
        ServiceTerritoryId,
        Subject,
        Description,
        Priority,
        LastModifiedDate
      FROM WorkOrder
      WHERE Raised_Task__c = TRUE AND ServiceTerritoryId != NULL
      LIMIT 1
    ];
    return rows.isEmpty() ? null : rows[0];
  }

  @IsTest
  static void shouldReturnRaisedRows_WhenSessionValid() {
    WorkOrder t = raisedTask();
    if (t == null)
      return;
    String tok = token(String.valueOf(t.ServiceTerritoryId));
    if (tok == null)
      return;

    Test.startTest();
    String raw = KioskDashboardController.getRaisedDashboard(tok);
    Test.stopTest();

    Map<String, Object> out = (Map<String, Object>) JSON.deserializeUntyped(
      raw
    );
    Boolean found = false;
    for (Object o : (List<Object>) out.get('rows')) {
      Map<String, Object> r = (Map<String, Object>) o;
      Assert.isTrue(
        r.containsKey('workpackId'),
        'Row carries workpack context'
      );
      if (r.get('id') == String.valueOf(t.Id))
        found = true;
    }
    Assert.isTrue(found, 'Raised task in the territory is listed');
  }

  @IsTest
  static void shouldFindRaisedTaskFromAnyAncestor_WithFixedQueries() {
    List<WorkOrder> ts = [
      SELECT Id, ServiceTerritoryId, AssetId, Asset.ParentId, Asset.RootAssetId
      FROM WorkOrder
      WHERE
        Raised_Task__c = TRUE
        AND ServiceTerritoryId != NULL
        AND Asset.ParentId != NULL
      LIMIT 1
    ];
    if (ts.isEmpty())
      return;
    WorkOrder t = ts[0];
    String tok = token(String.valueOf(t.ServiceTerritoryId));
    if (tok == null)
      return;
    Id rootId = t.Asset.RootAssetId;
    Set<Id> wholeTree = new Map<Id, Asset>(
        [SELECT Id FROM Asset WHERE RootAssetId = :rootId]
      )
      .keySet();

    Test.startTest();
    Integer q0 = Limits.getQueries();
    Set<Id> fromRoot = KioskController.assetSubtree(rootId);
    Integer rootQueries = Limits.getQueries() - q0;
    Set<Id> fromParent = KioskController.assetSubtree(t.Asset.ParentId);
    Set<Id> fromLeaf = KioskController.assetSubtree(t.AssetId);
    List<KioskController.TaskWoDTO> rows = KioskController.getRaisedTasks(
      tok,
      String.valueOf(t.AssetId)
    );
    Test.stopTest();

    Assert.areEqual(2, rootQueries, 'Subtree costs 2 SOQL at any depth');
    Assert.areEqual(wholeTree, fromRoot, 'Root subtree = whole tree');
    Assert.isTrue(fromParent.contains(t.AssetId), 'Parent subtree has child');
    Assert.isTrue(fromLeaf.contains(t.AssetId), 'Subtree includes itself');
    if (t.Asset.ParentId != rootId)
      Assert.isFalse(fromParent.contains(rootId), 'Subtree excludes ancestors');
    Boolean found = false;
    for (KioskController.TaskWoDTO r : rows)
      if (r.id == String.valueOf(t.Id))
        found = true;
    Assert.isTrue(found, 'Raised task listed on its own asset');
  }

  @IsTest
  static void shouldReturnTaskRowWithStamps_WhenGetTaskRow() {
    WorkOrder t = raisedTask();
    if (t == null)
      return;
    String tok = token(String.valueOf(t.ServiceTerritoryId));
    if (tok == null)
      return;

    Test.startTest();
    Map<String, Object> row = (Map<String, Object>) JSON.deserializeUntyped(
      KioskController.getTaskRow(tok, t.Id)
    );
    Test.stopTest();

    Assert.areEqual(
      String.valueOf(t.Id),
      row.get('id'),
      'Row for the requested task'
    );
    Assert.areEqual(
      t.LastModifiedDate.getTime(),
      (Long) row.get('lastModifiedMs'),
      'Concurrency stamp matches the record'
    );
    try {
      KioskController.getTaskRow(tok, null);
      Assert.fail('Blank id rejected');
    } catch (AuraHandledException e) {
      Assert.isNotNull(e, 'MISSING_ID');
    }
  }

  @IsTest
  static void shouldWriteOnlyChangedFields_WhenSavingTaskChanges() {
    WorkOrder t = raisedTask();
    if (t == null)
      return;
    String tok = token(String.valueOf(t.ServiceTerritoryId));
    if (tok == null)
      return;
    String newPriority = t.Priority == 'High' ? 'Low' : 'High';

    Test.startTest();
    String raw = KioskController.saveTaskChanges(
      tok,
      t.Id,
      JSON.serialize(
        new Map<String, Object>{
          'priority' => newPriority,
          'unknownKey' => 'x'
        }
      ),
      t.LastModifiedDate.getTime()
    );
    Test.stopTest();

    WorkOrder after = [
      SELECT Subject, Description, Priority
      FROM WorkOrder
      WHERE Id = :t.Id
    ];
    Assert.areEqual(newPriority, after.Priority, 'Changed field written');
    Assert.areEqual(t.Subject, after.Subject, 'Untouched subject kept');
    Assert.areEqual(
      t.Description,
      after.Description,
      'Untouched description kept'
    );
    Map<String, Object> row = (Map<String, Object>) JSON.deserializeUntyped(
      raw
    );
    Assert.areEqual(newPriority, row.get('priority'), 'Response row is fresh');
  }

  @IsTest
  static void shouldPrependToCurrentNotesAndKeepCodes_WhenSavingNotes() {
    WorkOrder t = raisedTask();
    if (t == null)
      return;
    String tok = token(String.valueOf(t.ServiceTerritoryId));
    if (tok == null)
      return;
    // another kiosk saved a note + cause code after this kiosk loaded the page
    update new WorkOrder(
      Id = t.Id,
      Supervisor_Notes__c = '[XX 01/01/26]: other kiosk',
      Cause_Codes__c = null
    );

    Test.startTest();
    String raw = KioskController.saveWorkOrderNotes(
      tok,
      JSON.serialize(
        new Map<String, Object>{
          'workOrderId' => t.Id,
          'newNoteEntry' => '[AB 16/11/26]: mine'
        }
      )
    );
    Test.stopTest();

    WorkOrder after = [
      SELECT Supervisor_Notes__c, Cause_Codes__c
      FROM WorkOrder
      WHERE Id = :t.Id
    ];
    Assert.areEqual(
      '[AB 16/11/26]: mine\n[XX 01/01/26]: other kiosk',
      after.Supervisor_Notes__c,
      'New note prepended to the DB value, other note kept'
    );
    Assert.isNull(after.Cause_Codes__c, 'Codes not sent = not written');
    Map<String, Object> res = (Map<String, Object>) JSON.deserializeUntyped(
      raw
    );
    Assert.areEqual(
      after.Supervisor_Notes__c,
      res.get('supervisorNotes'),
      'Response carries the saved notes'
    );
  }

  private static Id myWorkerId() {
    return [
      SELECT Id
      FROM ServiceResource
      WHERE RelatedRecordId = :UserInfo.getUserId() AND IsActive = TRUE
      LIMIT 1
    ]
    .Id;
  }

  @IsTest
  static void shouldStampRecordedBy_WhenSavingMeasure() {
    List<Measure_Point__c> mps = [
      SELECT Id, Comments__c, Work_Order__r.ServiceTerritoryId
      FROM Measure_Point__c
      WHERE Work_Order__r.ServiceTerritoryId != NULL
      LIMIT 1
    ];
    if (mps.isEmpty())
      return;
    String tok = token(String.valueOf(mps[0].Work_Order__r.ServiceTerritoryId));
    if (tok == null)
      return;

    Test.startTest();
    KioskController.saveMeasurePoint(
      tok,
      JSON.serialize(
        new Map<String, Object>{ 'id' => mps[0].Id, 'comments' => 'stamp test' }
      )
    );
    Test.stopTest();

    Measure_Point__c after = [
      SELECT Recorded_By__c, Comments__c
      FROM Measure_Point__c
      WHERE Id = :mps[0].Id
    ];
    Assert.areEqual(myWorkerId(), after.Recorded_By__c, 'Saver stamped');
    Assert.areEqual('stamp test', after.Comments__c, 'Change written');
  }

  @IsTest
  static void shouldStampThenClearRecordedBy_WhenStepCompletedAndReopened() {
    List<WorkStep> steps = (List<WorkStep>) Database.query(
      'SELECT Id, Status, WorkOrder.ServiceTerritoryId FROM WorkStep ' +
      'WHERE Status != \'Completed\' AND WorkOrder.ServiceTerritoryId != NULL LIMIT 1',
      AccessLevel.SYSTEM_MODE
    );
    if (steps.isEmpty())
      return;
    WorkStep st = steps[0];
    String tok = token(String.valueOf(st.WorkOrder.ServiceTerritoryId));
    if (tok == null)
      return;

    Test.startTest();
    KioskController.markWorkStepCompleted(tok, st.Id);
    WorkStep done = (WorkStep) Database.query(
      'SELECT Status, Recorded_By__c FROM WorkStep WHERE Id = \'' +
        st.Id +
        '\'',
      AccessLevel.SYSTEM_MODE
    )[0];
    KioskController.updateWorkStepStatus(tok, st.Id, st.Status);
    Test.stopTest();

    Assert.areEqual('Completed', done.Status, 'Step completed');
    Assert.areEqual(myWorkerId(), done.Recorded_By__c, 'Completer stamped');
    WorkStep reopened = (WorkStep) Database.query(
      'SELECT Status, Recorded_By__c FROM WorkStep WHERE Id = \'' +
        st.Id +
        '\'',
      AccessLevel.SYSTEM_MODE
    )[0];
    Assert.areEqual(st.Status, reopened.Status, 'Status restored');
    Assert.isNull(reopened.Recorded_By__c, 'Stamp cleared when reopened');
  }

  @IsTest
  static void shouldRejectBadValuesAndStaleEdits_WhenSavingTaskChanges() {
    WorkOrder t = raisedTask();
    if (t == null)
      return;
    String tok = token(String.valueOf(t.ServiceTerritoryId));
    if (tok == null)
      return;
    Map<String, String> cases = new Map<String, String>{
      'bad' => JSON.serialize(new Map<String, Object>{ 'status' => 'Nope' }),
      'subject' => JSON.serialize(new Map<String, Object>{ 'subject' => '  ' }),
      'conflict' => JSON.serialize(new Map<String, Object>{ 'comments' => 'x' })
    };
    Test.startTest();
    for (String k : cases.keySet()) {
      try {
        KioskController.saveTaskChanges(
          tok,
          t.Id,
          cases.get(k),
          k == 'conflict' ? 1L : null
        );
        Assert.fail('Expected rejection for ' + k);
      } catch (AuraHandledException e) {
        Assert.isNotNull(e, 'Rejected: ' + k);
      }
    }
    // empty diff: no DML, row still returned
    String raw = KioskController.saveTaskChanges(tok, t.Id, '{}', null);
    Test.stopTest();
    Assert.isNotNull(raw, 'Empty diff returns the row');
    WorkOrder after = [SELECT LastModifiedDate FROM WorkOrder WHERE Id = :t.Id];
    Assert.areEqual(
      t.LastModifiedDate,
      after.LastModifiedDate,
      'Empty diff does no DML'
    );
  }
}
