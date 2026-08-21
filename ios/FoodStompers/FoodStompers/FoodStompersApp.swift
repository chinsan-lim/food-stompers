// ios/FoodStompers/FoodStompers/FoodStompersApp.swift
import SwiftUI
import GoogleSignIn

@main
struct FoodStompersApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                .onOpenURL { url in
                    GIDSignIn.sharedInstance.handle(url)
                }
        }
    }
}
