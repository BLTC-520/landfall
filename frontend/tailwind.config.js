/** @type {import('tailwindcss').Config} */
export default {
  content: ['./index.html', './src/**/*.{ts,tsx}'],
  theme: {
    extend: {
      colors: {
        // Frontend PRD 3.2 - nautical chart. Tokens are CSS custom properties so the
        // palette has exactly one definition, in index.css.
        'chart-shoal': 'var(--chart-shoal)',
        'chart-water': 'var(--chart-water)',
        'chart-ink': 'var(--chart-ink)',
        'chart-depth': 'var(--chart-depth)',
        'signal-buoy': 'var(--signal-buoy)',
        'signal-clear': 'var(--signal-clear)',
      },
      fontFamily: {
        display: ['Fraunces', 'Georgia', 'serif'],
        body: ['Inter', 'system-ui', 'sans-serif'],
        mono: ['"JetBrains Mono"', 'ui-monospace', 'SFMono-Regular', 'monospace'],
      },
      fontSize: {
        // 1.25 ratio, per frontend PRD 3.3
        'eyebrow': ['0.75rem', { lineHeight: '1rem', letterSpacing: '0.08em' }],
        'caption': ['0.8125rem', { lineHeight: '1.15rem' }],
        'body': ['1rem', { lineHeight: '1.5rem' }],
        'h3': ['1.25rem', { lineHeight: '1.6rem' }],
        'h2': ['1.5625rem', { lineHeight: '1.9rem' }],
        'h1': ['1.953rem', { lineHeight: '2.3rem' }],
        'display': ['2.441rem', { lineHeight: '2.7rem' }],
        'hero': ['3.052rem', { lineHeight: '3.2rem' }],
      },
    },
  },
  plugins: [],
}
