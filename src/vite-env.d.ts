/// <reference types="vite/client" />

// Tells TypeScript which settings we expect to read from the .env file.
interface ImportMetaEnv {
  readonly VITE_SUPABASE_URL?: string
  readonly VITE_SUPABASE_PUBLISHABLE_KEY?: string
  readonly VITE_GUEST_URL?: string
}

interface ImportMeta {
  readonly env: ImportMetaEnv
}
