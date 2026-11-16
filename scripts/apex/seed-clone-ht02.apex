// Clone HT-02 workpack tree (root + direct children + WOLIs) onto HT-07 and HT-10.
// DRY = true -> insert, count (incl. auto-created SAs), then roll back.
Boolean DRY = true;
Id srcRoot = '0WOIf000000LQgeOAG';
Map<String, String> targets = new Map<String, String>{ 'HT07' => 'HT-07', 'HT10' => 'HT-10' };

Savepoint sp = Database.setSavepoint();
List<Id> createdRoots = new List<Id>();
try {
    WorkOrder src = [SELECT Id FROM WorkOrder WHERE Id = :srcRoot];
    List<WorkOrder> kids = [SELECT Id FROM WorkOrder WHERE ParentWorkOrderId = :srcRoot ORDER BY WorkOrderNumber];
    Set<Id> kidIds = new Map<Id, WorkOrder>(kids).keySet();

    // full copies (all fields) via dynamic query
    String fl = String.join(new List<String>(Schema.SObjectType.WorkOrder.fields.getMap().keySet()), ',');
    List<WorkOrder> srcKids = (List<WorkOrder>) Database.query('SELECT ' + fl + ' FROM WorkOrder WHERE ParentWorkOrderId = :srcRoot ORDER BY WorkOrderNumber');
    WorkOrder srcR = (WorkOrder) Database.query('SELECT ' + fl + ' FROM WorkOrder WHERE Id = :srcRoot')[0];
    String lf = String.join(new List<String>(Schema.SObjectType.WorkOrderLineItem.fields.getMap().keySet()), ',');
    List<WorkOrderLineItem> srcLis = (List<WorkOrderLineItem>) Database.query('SELECT ' + lf + ' FROM WorkOrderLineItem WHERE WorkOrderId IN :kidIds');

    // asset names for mapping
    Set<Id> srcAssetIds = new Set<Id>();
    if (srcR.AssetId != null) srcAssetIds.add(srcR.AssetId);
    for (WorkOrder w : srcKids) if (w.AssetId != null) srcAssetIds.add(w.AssetId);
    for (WorkOrderLineItem l : srcLis) if (l.AssetId != null) srcAssetIds.add(l.AssetId);
    Map<Id, Asset> srcAssets = new Map<Id, Asset>([SELECT Id, Name FROM Asset WHERE Id IN :srcAssetIds]);

    for (String tag : targets.keySet()) {
        String dash = targets.get(tag); // HT-07
        // target assets by name
        Set<String> wantNames = new Set<String>();
        for (Asset a : srcAssets.values()) {
            wantNames.add(a.Name.replace('HT02', tag).replace('HT-02', dash));
        }
        Map<String, Id> byName = new Map<String, Id>();
        for (Asset a : [SELECT Id, Name FROM Asset WHERE Name IN :wantNames]) byName.put(a.Name, a.Id);

        WorkOrder root = srcR.clone(false, true, false, false);
        root.Status = 'New';
        root.Work_Start__c = null;
        root.External_ID__c = null;
        root.ParentWorkOrderId = null;
        root.AssetId = byName.get(srcAssets.get(srcR.AssetId).Name.replace('HT02', tag).replace('HT-02', dash));
        if (root.Subject != null) root.Subject = root.Subject.replace('HT-02', dash).replace('HT02', tag);
        insert root;
        createdRoots.add(root.Id);

        Map<Id, Id> woMap = new Map<Id, Id>();
        List<WorkOrder> newKids = new List<WorkOrder>();
        List<Id> order = new List<Id>();
        for (WorkOrder k : srcKids) {
            WorkOrder c = k.clone(false, true, false, false);
            c.Status = 'New';
            c.Work_Start__c = null;
            c.External_ID__c = null;
            c.ParentWorkOrderId = root.Id;
            c.AssetId = k.AssetId == null ? null : byName.get(srcAssets.get(k.AssetId).Name.replace('HT02', tag).replace('HT-02', dash));
            if (c.Subject != null) c.Subject = c.Subject.replace('HT-02', dash).replace('HT02', tag);
            newKids.add(c);
            order.add(k.Id);
        }
        insert newKids;
        for (Integer i = 0; i < newKids.size(); i++) woMap.put(order[i], newKids[i].Id);

        List<WorkOrderLineItem> newLis = new List<WorkOrderLineItem>();
        for (WorkOrderLineItem l : srcLis) {
            WorkOrderLineItem n = l.clone(false, true, false, false);
            n.WorkOrderId = woMap.get(l.WorkOrderId);
            n.Status = 'New';
            n.Product2Id = null;
            n.AssetId = l.AssetId == null ? null : byName.get(srcAssets.get(l.AssetId).Name.replace('HT02', tag).replace('HT-02', dash));
            newLis.add(n);
        }
        insert newLis;
        System.debug('CLONE ' + tag + ' root=' + root.Id + ' kids=' + newKids.size() + ' woli=' + newLis.size());
    }

    Integer woCnt = [SELECT COUNT() FROM WorkOrder WHERE Id IN :createdRoots OR ParentWorkOrderId IN :createdRoots OR RootWorkOrderId IN :createdRoots];
    Integer saCnt = [SELECT COUNT() FROM ServiceAppointment WHERE ParentRecordId IN (SELECT Id FROM WorkOrder WHERE Id IN :createdRoots OR RootWorkOrderId IN :createdRoots)];
    Integer woliCnt = [SELECT COUNT() FROM WorkOrderLineItem WHERE WorkOrder.RootWorkOrderId IN :createdRoots];
    System.debug('TOTALS roots=' + createdRoots + ' WOs=' + woCnt + ' WOLIs=' + woliCnt + ' autoSAs=' + saCnt);
} catch (Exception e) {
    System.debug('FAIL ' + e.getTypeName() + ': ' + e.getMessage() + ' @ ' + e.getStackTraceString());
    DRY = true;
}
if (DRY) {
    Database.rollback(sp);
    System.debug('ROLLED BACK (dry run)');
}
