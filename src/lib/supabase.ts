// The connection to our Supabase backend (database, login, storage).
// The two values come from the .env file, never from code, so no keys are in GitHub.
// Only the PUBLISHABLE key is allowed here. Real protection comes from the
// Row Level Security rules and staff tools inside the database.
import { createClient, type SupabaseClient } from '@supabase/supabase-js'

const url = import.meta.env.VITE_SUPABASE_URL
const publishableKey = import.meta.env.VITE_SUPABASE_PUBLISHABLE_KEY

export const isSupabaseConfigured = Boolean(url && publishableKey)

// When someone opens the link from an invite email or a "forgot password"
// email, Supabase puts "type=invite" or "type=recovery" in the page address.
// We read it BEFORE the Supabase client tidies the address away, so the app
// knows to ask that person to choose a (new) password.
function linkTypeFromAddress(): 'invite' | 'recovery' | null {
  const params = new URLSearchParams(window.location.hash.replace(/^#/, ''))
  const type = params.get('type')
  return type === 'invite' || type === 'recovery' ? type : null
}
export const arrivedFromEmailLink = linkTypeFromAddress()

// null until the .env file is filled in.
export const supabase: SupabaseClient | null = isSupabaseConfigured
  ? createClient(url!, publishableKey!)
  : null
