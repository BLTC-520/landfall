import { Navigate, Route, Routes } from 'react-router-dom'
import { Shell } from './components/Shell'
import { HomePage } from './pages/Home'
import { FlowPage } from './pages/Flow'
import { FirePage } from './pages/Fire'
import { MathPage } from './pages/Math'
import { CodePage } from './pages/Code'
import { NextPage } from './pages/Next'

export default function App() {
  return (
    <Routes>
      <Route element={<Shell />}>
        <Route index element={<HomePage />} />
        <Route path="flow" element={<FlowPage />} />
        <Route path="fire" element={<FirePage />} />
        <Route path="math" element={<MathPage />} />
        <Route path="code" element={<CodePage />} />
        <Route path="next" element={<NextPage />} />
        <Route path="*" element={<Navigate to="/" replace />} />
      </Route>
    </Routes>
  )
}
