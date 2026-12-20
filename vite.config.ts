import tailwindcss from '@tailwindcss/vite'
import react from '@vitejs/plugin-react'
import { defineConfig } from 'vite'

// Vite is the tool that runs the app on your computer and builds it for hosting.
// https://vite.dev/config/
export default defineConfig({
  plugins: [react(), tailwindcss()],
})
