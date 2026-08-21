// ios/FoodStompers/FoodStompers/Services/FoodSearchService.swift
import Foundation
import Supabase

struct FoodSearchResult: Identifiable, Equatable {
    var id: String { food_name }
    let food_name: String
    let calories: Double
}

enum FoodSearchServiceError: Error {
    case rateLimited
    case upstreamFailure
    case unexpected
}

final class FoodSearchService {
    private let supabase: SupabaseClient

    init(supabase: SupabaseClient) {
        self.supabase = supabase
    }

    func search(query: String) async throws -> [FoodSearchResult] {
        struct RequestBody: Encodable { let query: String }
        struct ResponseBody: Decodable { let results: [FoodSearchResult] }

        do {
            let response: ResponseBody = try await supabase.functions.invoke(
                "food-search-proxy",
                options: .init(body: RequestBody(query: query))
            )
            return response.results
        } catch let error as FunctionsError {
            switch error {
            case .httpError(let code, _) where code == 429:
                throw FoodSearchServiceError.rateLimited
            case .httpError(let code, _) where code == 502:
                throw FoodSearchServiceError.upstreamFailure
            default:
                throw FoodSearchServiceError.unexpected
            }
        }
    }
}

extension FoodSearchResult: Decodable {}
