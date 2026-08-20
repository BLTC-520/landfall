import { NavLink, Outlet } from 'react-router-dom'
import { useState } from 'react'

const LINKS = [
  { to: '/', label: '從頭講起', end: true },
  { to: '/flow', label: '流程' },
  { to: '/fire', label: '上鏈' },
  { to: '/math', label: '數學' },
  { to: '/code', label: '程式' },
  { to: '/next', label: '還差什麼' },
] as const

export function Shell() {
  const [open, setOpen] = useState(false)

  return (
    <div className="min-h-[100dvh] w-full max-w-[100vw] overflow-x-hidden bg-paper text-ink">
      <header className="sticky top-0 z-30 border-b hairline bg-paper/95 backdrop-blur-sm">
        <div className="mx-auto flex h-16 w-full max-w-page items-center justify-between gap-6 px-4">
          <NavLink to="/" className="font-cond text-[17px] font-bold tracking-[0.14em] uppercase">
            Landfall
          </NavLink>
          <nav className="hidden items-center gap-5 lg:gap-7 md:flex" aria-label="章節">
            {LINKS.map((l) => (
              <NavLink
                key={l.to}
                to={l.to}
                end={'end' in l ? l.end : false}
                className={({ isActive }) =>
                  `text-[15px] ${isActive ? 'text-ink font-medium' : 'text-depth hover:text-ink'}`
                }
              >
                {l.label}
              </NavLink>
            ))}
          </nav>
          <button
            type="button"
            className="md:hidden text-[15px] text-depth"
            aria-expanded={open}
            aria-controls="mobile-nav"
            onClick={() => setOpen((v) => !v)}
          >
            {open ? '關閉' : '目錄'}
          </button>
        </div>
        {open && (
          <nav id="mobile-nav" className="border-t hairline px-4 py-3 md:hidden" aria-label="手機目錄">
            <ul className="grid gap-1">
              {LINKS.map((l) => (
                <li key={l.to}>
                  <NavLink
                    to={l.to}
                    end={'end' in l ? l.end : false}
                    onClick={() => setOpen(false)}
                    className={({ isActive }) =>
                      `block py-2 text-[16px] ${isActive ? 'text-ink font-medium' : 'text-depth'}`
                    }
                  >
                    {l.label}
                  </NavLink>
                </li>
              ))}
            </ul>
          </nav>
        )}
      </header>
      <Outlet />
      <footer className="mt-24 border-t hairline">
        <div className="mx-auto flex max-w-page flex-col gap-2 px-4 py-8 text-[13px] text-depth sm:flex-row sm:items-center sm:justify-between">
          <p>UHI10 Fair Flow Frontier · Across Protocol sponsor</p>
          <p>現有合約與 demo 前端沒有被改過。這是一份給人看的說明。</p>
        </div>
      </footer>
    </div>
  )
}
