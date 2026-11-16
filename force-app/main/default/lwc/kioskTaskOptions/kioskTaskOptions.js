// Task picklists shared by assetReview and the dashboard Raised tab.
// Values match the org WorkOrder picklists (checked 2026-11-16). Delay code
// "15, RSCH Do not use after Aug 2018" is active in the org but left out on purpose.
export const CAUSE_OPTIONS = [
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
export const DELAY_OPTIONS = [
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
export const PRIORITY_OPTIONS = ["Low", "Medium", "High", "Critical"];
export const TASK_STATUS_OPTIONS = [
  "New",
  "Assigned",
  "In Progress",
  "Partially Completed",
  "Completed",
  "Closed"
];

export const DONE_STATUSES = ["Completed", "Closed"];
