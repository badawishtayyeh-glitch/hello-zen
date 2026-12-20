// The connection to our Supabase backend (database, login, storage).
// The two values come from the .env file, never from code, so no keys are in GitHub.
// Only the PUBLISHABLE (anon) key is allowed here. Real protection comes from
// Row Level Security (RLS) rules in the database, which we will add later.
import { createClient, type SupabaseClient } from '@supabase/supabase-js'

const url = import.meta.env.VITE_SUPABASE_URL
const publishableKey = import.meta.env.VITE_SUPABASE_PUBLISHABLE_KEY

export const isSupabaseConfigured = Boolean(url && publishableKey)

// null until the .env file is filled in. Nothing calls Supabase yet.
export const supabase: SupabaseClient | null = isSupabaseConfigured
  ? createClient(url!, publishableKey!)
  : null
