import type { ReactNode } from 'react'
import { Navigate, Route, Routes } from 'react-router-dom'
import { useAuth } from './lib/auth'
import { STOCK_ENABLED } from './lib/features'
import type { Perm } from './lib/permissions'
import Attendance from './pages/Attendance'
import MyAttendance from './pages/MyAttendance'
import Dashboard from './pages/Dashboard'
import Flags from './pages/Flags'
import Reports from './pages/Reports'
import Payroll from './pages/Payroll'
import Payslip from './pages/Payslip'
import Payslips from './pages/Payslips'
import Bills from './pages/Bills'
import Products from './pages/Products'
import Stock from './pages/Stock'
import Billing from './pages/Billing'
import Layout from './components/Layout'
import Advance from './pages/Advance'
import CloseDay from './pages/CloseDay'
import Expense from './pages/Expense'
import Client from './pages/Client'
import Clients from './pages/Clients'
import Home from './pages/Home'
import More from './pages/More'
import NewVisit from './pages/NewVisit'
import ServicesAdmin from './pages/ServicesAdmin'
import VisitDetail from './pages/VisitDetail'
import Visits from './pages/Visits'
import Login from './pages/Login'
import Pending from './pages/Pending'
import Privacy from './pages/Privacy'
import Salons from './pages/Salons'
import Settings from './pages/Settings'
import Permissions from './pages/Permissions'
import StaffPage from './pages/Staff'

function ManagerOnly({ children }: { children: ReactNode }) {
  const { isManager } = useAuth()
  return isManager ? children : <Navigate to="/" replace />
}

function Allowed({ perm, children }: { perm: Perm; children: ReactNode }) {
  const { can } = useAuth()
  return can(perm) ? children : <Navigate to="/" replace />
}

function AdminOnly({ children }: { children: ReactNode }) {
  const { isAdmin } = useAuth()
  return isAdmin ? children : <Navigate to="/" replace />
}

export default function App() {
  const { loading, session, staff } = useAuth()
  if (window.location.pathname === '/privacy') return <Privacy />
  if (loading) return <div className="p-6 text-center text-gray-500">Loading…</div>
  if (!session) return <Login />
  if (!staff || staff.status !== 'active') return <Pending />
  return (
    <Layout>
    <Routes>
      <Route path="/" element={<Home />} />
      <Route path="/visits" element={<Visits />} />
      <Route path="/visit/new" element={<NewVisit />} />
      <Route path="/visit/:id" element={<VisitDetail />} />
      <Route path="/visit/:id/bill" element={<Billing />} />
      <Route path="/client/:id" element={<Client />} />
      <Route path="/clients" element={<Clients />} />
      <Route path="/expense" element={<Expense />} />
      <Route path="/advance" element={<Advance />} />
      <Route path="/close-day" element={<CloseDay />} />
      <Route path="/attendance/me" element={<MyAttendance />} />
      <Route path="/attendance" element={<Allowed perm="attendance_all"><Attendance /></Allowed>} />
      <Route path="/dashboard" element={<Allowed perm="dashboard"><Dashboard /></Allowed>} />
      <Route path="/flags" element={<Allowed perm="flags"><Flags /></Allowed>} />
      <Route path="/reports" element={<Allowed perm="reports"><Reports /></Allowed>} />
      <Route path="/payroll" element={<AdminOnly><Payroll /></AdminOnly>} />
      <Route path="/payslips" element={<Payslips />} />
      <Route path="/payslip/:id" element={<Payslip />} />
      <Route path="/products" element={<Allowed perm="services"><Products /></Allowed>} />
      {STOCK_ENABLED && <Route path="/stock" element={<ManagerOnly><Stock /></ManagerOnly>} />}
      <Route path="/bills" element={<Allowed perm="void_bill"><Bills /></Allowed>} />
      <Route path="/more" element={<More />} />
      <Route path="/services" element={<Allowed perm="services"><ServicesAdmin /></Allowed>} />
      <Route path="/staff" element={<Allowed perm="staff"><StaffPage /></Allowed>} />
      <Route path="/salons" element={<AdminOnly><Salons /></AdminOnly>} />
      <Route path="/settings" element={<AdminOnly><Settings /></AdminOnly>} />
      <Route path="/permissions" element={<AdminOnly><Permissions /></AdminOnly>} />
      <Route path="*" element={<Navigate to="/" replace />} />
    </Routes>
    </Layout>
  )
}
