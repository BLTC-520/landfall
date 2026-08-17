/** @type {import('tailwindcss').Config} */
export default {
  content: ['./index.html', './src/**/*.{ts,tsx}'],
  theme: {
    extend: {
      colors: {
        paper: 'var(--paper)',
        water: 'var(--water)',
        ink: 'var(--ink)',
        depth: 'var(--depth)',
        buoy: 'var(--buoy)',
        clear: 'var(--clear)',
        rule: 'var(--rule)',
      },
      fontFamily: {
        sans: [
          'IBM Plex Sans',
          'PingFang TC',
          'Noto Sans TC',
          'Microsoft JhengHei',
          'system-ui',
          'sans-serif',
        ],
        cond: [
          'IBM Plex Sans Condensed',
          'PingFang TC',
          'Noto Sans TC',
          'sans-serif',
        ],
        mono: ['IBM Plex Mono', 'ui-monospace', 'SFMono-Regular', 'monospace'],
      },
      maxWidth: {
        page: '1120px',
        prose: '68ch',
      },
    },
  },
  plugins: [],
}
