import { defineConfig } from 'vite'
import react from '@vitejs/plugin-react'
import { copyFileSync, existsSync } from 'node:fs'
import { resolve } from 'node:path'

export default defineConfig({
  plugins: [
    react(),
    {
      name: 'spa-404',
      closeBundle() {
        const index = resolve(__dirname, 'dist/index.html')
        if (existsSync(index)) copyFileSync(index, resolve(__dirname, 'dist/404.html'))
      },
    },
  ],
  base: process.env.GITHUB_PAGES === '1' ? '/landfall/' : '/',
})
