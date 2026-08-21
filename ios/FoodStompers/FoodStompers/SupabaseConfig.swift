// ios/FoodStompers/FoodStompers/SupabaseConfig.swift
import Foundation

enum SupabaseConfig {
    // Local Supabase dev stack (started via `supabase start`).
    // Safe to compile into the client — the anon key is a public,
    // RLS-constrained key, not a secret (the Nutritionix key never
    // appears in this app, per the Edge Function proxy).
    //
    // This is Supabase's standard, publicly-documented local-dev demo
    // anon key/URL pair, not a real project secret. Before shipping to
    // TestFlight/App Store, swap these for the real project's
    // Settings > API values (and prefer an xcconfig-based switch
    // between local/staging/prod rather than hardcoding here).
    static let projectURL = URL(string: "http://127.0.0.1:54321")!
    static let anonKey = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZS1kZW1vIiwicm9sZSI6ImFub24iLCJleHAiOjE5ODM4MTI5OTZ9.CRXP1A7WOeoJeXxjNni43kdQwgnWNReilDMblYTn_I0"
}

enum GoogleSignInConfig {
    // Get this from the Google Cloud Console's OAuth client for iOS.
    // NOT filled in: Google OAuth client IDs are per-developer-account
    // and require a Google Cloud Console project that doesn't exist in
    // this environment. Fill this in from your own Google Cloud Console
    // before Google sign-in will work end-to-end.
    static let clientID = "<your-google-oauth-client-id>.apps.googleusercontent.com"
}
