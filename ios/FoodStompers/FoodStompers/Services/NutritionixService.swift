// ios/FoodStompers/FoodStompers/Services/NutritionixService.swift
import Foundation
import Supabase

struct FoodSearchResult: Identifiable, Equatable {
    var id: String { food_name }
    let food_name: String
    let calories: Double
}

enum NutritionixServiceError: Error {
    case rateLimited
    case upstreamFailure
    case unexpected
}

final class NutritionixService {
    private let supabase: SupabaseClient

    init(supabase: SupabaseClient) {
        self.supabase = supabase
    }

    func search(query: String) async throws -> [FoodSearchResult] {
        struct RequestBody: Encodable { let query: String }
        struct ResponseBody: Decodable { let results: [FoodSearchResult] }

        do {
            let response: ResponseBody = try await supabase.functions.invoke(
                "nutritionix-proxy",
                options: .init(body: RequestBody(query: query))
            )
            return response.results
        } catch let error as FunctionsError {
            switch error {
            case .httpError(let code, _) where code == 429:
                throw NutritionixServiceError.rateLimited
            case .httpError(let code, _) where code == 502:
                throw NutritionixServiceError.upstreamFailure
            default:
                throw NutritionixServiceError.unexpected
            }
        }
    }
}

extension FoodSearchResult: Decodable {}
