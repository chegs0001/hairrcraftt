// Powers the admin can switch on or off for Managers and for Staff (role 'member').
// The keys must match the role_permissions rows seeded in supabase/migrations/0016_permissions.sql.
export type Perm =
  | 'dashboard' | 'reports' | 'flags' | 'attendance_all'
  | 'void_bill' | 'adjust_due' | 'reopen_day' | 'manage_expenses' | 'advance_others' | 'backdate'
  | 'edit_others_lines' | 'other_salon' | 'services' | 'staff'

export const PERM_GROUPS: { title: string; items: { key: Perm; label: string; detail: string }[] }[] = [
  {
    title: 'See',
    items: [
      { key: 'dashboard', label: 'Dashboard', detail: "Sales today and this month, for both salons" },
      { key: 'reports', label: 'Reports', detail: 'Sales, expenses, dues and other reports (not the audit log)' },
      { key: 'flags', label: 'Flags', detail: 'See warnings like below-price services and cash short, and mark them seen' },
      { key: 'attendance_all', label: "Everyone's attendance", detail: 'See all staff attendance and selfies, mark holidays and leave, and send corrections to the admin' },
    ],
  },
  {
    title: 'Money',
    items: [
      { key: 'void_bill', label: 'Void a bill', detail: 'Cancel a closed bill and refund it' },
      { key: 'adjust_due', label: 'Client dues and Prime', detail: "Write off or add to what a client owes, and add an existing Prime member by hand" },
      { key: 'reopen_day', label: 'Reopen a closed day', detail: 'Undo Close day so more can be added' },
      { key: 'manage_expenses', label: "Edit anyone's expenses", detail: "Change or remove other people's expenses, also after the day is closed" },
      { key: 'advance_others', label: 'Salary advance for others', detail: 'Record an advance for someone else and see everyone\'s advances' },
      { key: 'backdate', label: 'Enter past days', detail: 'Add expenses, advances and cash for an earlier date, not just today' },
    ],
  },
  {
    title: 'Work',
    items: [
      { key: 'edit_others_lines', label: "Change others' services", detail: 'Edit or remove services that another person added to a visit' },
      { key: 'other_salon', label: 'Both salons', detail: "Work in and see the other salon's visits, bills, expenses and Close day" },
    ],
  },
  {
    title: 'Setup',
    items: [
      { key: 'services', label: 'Services and prices', detail: 'Add and edit services, prices, minimum prices and products' },
      { key: 'staff', label: 'Staff', detail: 'Approve new staff and edit their details. Shift and weekly-off changes still need admin approval' },
    ],
  },
]

export const ALL_PERMS: Perm[] = PERM_GROUPS.flatMap((g) => g.items.map((i) => i.key))

export const EVERYONE = [
  'Check in and check out',
  'New visits, add services and products, bill clients',
  'Collect dues, add expenses, record their own salary advance',
  'Close day for their own salon',
  'Clients, their own attendance and payslips',
]

export const ADMIN_ONLY = [
  'Payroll, salaries and payslips',
  'Approvals (overtime, shift, weekly off, attendance fixes)',
  'Cash taken by owner and float',
  'Salons, settings and the audit log',
  'Making someone a manager, and this page',
]
