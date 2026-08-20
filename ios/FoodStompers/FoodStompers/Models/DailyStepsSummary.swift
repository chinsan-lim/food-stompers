// ios/FoodStompers/FoodStompers/Models/DailyStepsSummary.swift
import Foundation

struct DailyStepsSummary: Identifiable, Decodable {
    var id: String { date }
    let date: String
    let real_steps: Int?
    let even_mark_at: String?
}
