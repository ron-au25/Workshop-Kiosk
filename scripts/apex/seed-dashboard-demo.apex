// Dashboard v4 demo data (rsfieldnov25.demo, Sydney).
//  1. 6 WPC-HEAT2 roots + 1 HT-01 prior visit -> Completed, backdated Work_Start__c + time reports (completion = last report end)
//  2. HT-10 clone root -> In Progress, started ~2.5 days ago, time reports by Aleen/Emily (no open clock)
//  3. HT-07 clone root -> scheduled SA in the near future (queued)
// DRY = true -> run everything, print totals, roll back.
Boolean DRY = true;
Id terr = '0HhIg000000L2amKAC';
Id ht07 = '0WOdL000005hFFRWA2';
Id ht10 = '0WOdL000005hFFiWAM';
Id ht01Root = '0WOIf000000LQYtOAO';
List<Id> wpcRoots = new List<Id>{ '0WOdL000005CY39WAG', '0WOdL000005CY3BWAW', '0WOdL000005CY4LWAW', '0WOdL000005CY4oWAG', '0WOdL000005CY4sWAG', '0WOdL000005CY51WAG' };
List<Integer> daysAgo = new List<Integer>{ 3, 9, 16, 23, 31, 40, 14 }; // last = HT-01 prior visit
List<Integer> nReports = new List<Integer>{ 3, 5, 4, 7, 3, 6, 4 };
List<Decimal> estFactor = new List<Decimal>{ 1.10, 0.90, 1.25, 0.80, 1.00, 1.15, 0.95 };
// Aleen heavy, Robert excluded (ended 2026-03-31)
List<String> srIds = new List<String>{ '0HnIg000000wnsUKAQ', '0HnIg000000wnsVKAQ', '0HnIg000000wnsUKAQ', '0HnIg000000wnsWKAQ', '0HnIg000000wnsXKAQ' };
List<String> srNames = new List<String>{ 'Aleen Reed', 'Emily Davis', 'Aleen Reed', 'Jane Smith', 'John Doe' };

Savepoint sp = Database.setSavepoint();
try {
    DateTime nowDt = DateTime.now();
    Date today = Date.today();

    // ---- 1. completed roots
    String fl = String.join(new List<String>(Schema.SObjectType.WorkOrder.fields.getMap().keySet()), ',');
    WorkOrder ht01 = (WorkOrder) Database.query('SELECT ' + fl + ' FROM WorkOrder WHERE Id = :ht01Root')[0];
    WorkOrder prior = ht01.clone(false, true, false, false);
    prior.External_ID__c = null;
    prior.Work_Start__c = null;
    prior.Status = 'New';
    insert prior;

    List<Id> doneIds = new List<Id>();
    doneIds.addAll(wpcRoots);
    doneIds.add(prior.Id);

    List<Time_Report__c> trs = new List<Time_Report__c>();
    List<WorkOrder> upd = new List<WorkOrder>();
    for (Integer i = 0; i < doneIds.size(); i++) {
        DateTime completion = DateTime.newInstanceGmt(today.addDays(-daysAgo[i]), Time.newInstance(5, 0, 0, 0));
        Integer n = nReports[i];
        Decimal total = 0;
        DateTime firstStart;
        for (Integer k = 0; k < n; k++) {
            Integer back = n - 1 - k;
            Integer hrs = 3 + Math.mod(i + k, 4);
            DateTime e = completion.addDays(-back);
            DateTime s = e.addHours(-hrs);
            if (k == 0) firstStart = s;
            total += hrs;
            Integer who = Math.mod(i + k, srIds.size());
            trs.add(new Time_Report__c(
                Work_Order__c = doneIds[i],
                Related_To__c = String.valueOf(doneIds[i]),
                Service_Resource__c = srIds[who],
                Resource_Name__c = srNames[who],
                Start_Time__c = s,
                End_Time__c = e,
                Status__c = daysAgo[i] > 7 ? 'Approved' : 'Submitted'
            ));
        }
        upd.add(new WorkOrder(
            Id = doneIds[i],
            Status = 'Completed',
            Work_Start__c = firstStart,
            Est_Labour_Hours__c = (total * estFactor[i]).setScale(1)
        ));
    }

    // ---- 2. HT-10 in progress
    DateTime h10Start = nowDt.addHours(-60);
    upd.add(new WorkOrder(Id = ht10, Status = 'In Progress', Work_Start__c = h10Start, Est_Labour_Hours__c = 14));
    trs.add(new Time_Report__c(Work_Order__c = ht10, Related_To__c = String.valueOf(ht10), Service_Resource__c = srIds[0], Resource_Name__c = srNames[0],
        Start_Time__c = h10Start, End_Time__c = h10Start.addHours(4), Status__c = 'New'));
    trs.add(new Time_Report__c(Work_Order__c = ht10, Related_To__c = String.valueOf(ht10), Service_Resource__c = srIds[1], Resource_Name__c = srNames[1],
        Start_Time__c = nowDt.addHours(-34), End_Time__c = nowDt.addHours(-29), Status__c = 'New'));
    trs.add(new Time_Report__c(Work_Order__c = ht10, Related_To__c = String.valueOf(ht10), Service_Resource__c = srIds[0], Resource_Name__c = srNames[0],
        Start_Time__c = nowDt.addHours(-6), End_Time__c = nowDt.addHours(-2), Status__c = 'New'));

    // ---- 3. HT-07 queued SA
    DateTime saStart = DateTime.newInstanceGmt(today.addDays(2), Time.newInstance(21, 0, 0, 0));
    ServiceAppointment sa = new ServiceAppointment(
        ParentRecordId = ht07,
        ServiceTerritoryId = terr,
        Status = 'Scheduled',
        EarliestStartTime = nowDt,
        DueDate = nowDt.addDays(30),
        SchedStartTime = saStart,
        SchedEndTime = saStart.addHours(8),
        Duration = 480,
        DurationType = 'Minutes'
    );

    update upd;
    insert trs;
    insert sa;

    System.debug('TOTALS completedRoots=' + doneIds.size() + ' (priorHT01=' + prior.Id + ') timeReports=' + trs.size() + ' updatedWOs=' + upd.size() + ' sa=' + sa.Id);
} catch (Exception e) {
    System.debug('FAIL ' + e.getTypeName() + ': ' + e.getMessage() + ' @ ' + e.getStackTraceString());
    DRY = true;
}
if (DRY) {
    Database.rollback(sp);
    System.debug('ROLLED BACK (dry run)');
}
