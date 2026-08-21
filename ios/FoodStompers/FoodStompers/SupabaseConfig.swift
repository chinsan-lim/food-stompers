// ios/FoodStompers/FoodStompers/SupabaseConfig.swift
import Foundation

enum SupabaseConfig {
    // The linked production project (zdcbvvfzfzmcynoidmnw). Safe to compile
    // into the client — the anon key is a public, RLS-constrained key, not
    // a secret (the FDC API key never appears in this app, per the Edge
    // Function proxy).
    static let projectURL = URL(string: "https://zdcbvvfzfzmcynoidmnw.supabase.co")!
    static let anonKey = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InpkY2J2dmZ6ZnptY3lub2lkbW53Iiwicm9sZSI6ImFub24iLCJpYXQiOjE3ODczMzQ5OTUsImV4cCI6MjEwMjkxMDk5NX0.3y8eUKaNKJwlLo_CuAkE6poIoBoAoGPvDzpHjCxIoTs"
}

enum GoogleSignInConfig {
    // The iOS OAuth client from Google Cloud Console (com.chinsanlim.foodstompers).
    static let clientID = "855199666942-07skb7rerfutfuhtnjhrrg9u7tk7d1ds.apps.googleusercontent.com"
}
